import AppKit
import BlaaaCompanionLink
import Combine
import Network

@MainActor final class CompanionReceiver: ObservableObject {
    private let allowsInsertion: () -> Bool
    private let expectedPID: pid_t?
    private var listener: NWListener?
    private var candidates: [UUID: CompanionChannel] = [:]
    private var peer: CompanionChannel?
    private var gate = ReleaseGate()
    private var target: InsertionTarget?
    private var expiration: Task<Void, Never>?
    private var writeCheck: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []

    @Published private(set) var status = "Off"
    private(set) var pairingCode: PairingCode?
    var enabled: Bool { listener != nil }

    init(expectedPID: pid_t? = nil, allowsInsertion: @escaping () -> Bool) {
        self.expectedPID = expectedPID
        self.allowsInsertion = allowsInsertion
    }

    func start(code: PairingCode, advertise: Bool = true) throws {
        guard !enabled else { return }
        let parameters = code.parameters()
        if !advertise { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        let listener = try NWListener(using: parameters)
        self.listener = listener
        pairingCode = code
        status = "Starting…"
        if advertise {
            listener.service = NWListener.Service(name: code.serviceName, type: CompanionProtocol.serviceType, domain: "local.")
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.status = "Ready to pair"
                case .failed, .cancelled:
                    self.stop()
                    self.status = "Unavailable · check Local Network access"
                case .waiting:
                    self.status = "Waiting · check Local Network access"
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { connection.cancel(); return }
                self.accept(connection)
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.invalidateCaret() }
            },
            center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            },
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        ]
        listener.start(queue: .main)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        pairingCode = nil
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers.removeAll()
        let channels = Array(candidates.values)
        for channel in channels { channel.close() }
        invalidateCaret()
        status = "Off"
    }

    var port: NWEndpoint.Port? { listener?.port }

    private func accept(_ connection: NWConnection) {
        guard peer == nil, candidates.count < 4 else { connection.cancel(); return }
        let id = UUID()
        let channel = CompanionChannel(connection)
        candidates[id] = channel
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel, self.peer == nil else { channel?.close(); return }
            self.peer = channel
            self.gate = ReleaseGate()
            self.status = "iPhone connected"
            for candidate in Array(self.candidates.values) where candidate !== channel { candidate.close() }
            channel.send(.ready)
        }
        channel.onClose = { [weak self, weak channel] in
            guard let self, let channel else { return }
            self.candidates.removeValue(forKey: id)
            guard self.peer === channel else { return }
            self.peer = nil
            self.invalidateCaret()
            self.writeCheck?.cancel()
            self.writeCheck = nil
            self.status = self.enabled ? "Ready to pair" : "Off"
        }
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, self.peer === channel else { return }
            self.receive(message, from: channel)
        }
        channel.start()
    }

    private func receive(_ message: CompanionMessage, from channel: CompanionChannel) {
        switch message {
        case .stop(let id):
            guard gate.stop(id) else { return }
            invalidateCaret()
            if allowsInsertion(), writeCheck == nil {
                target = try? InsertionTarget(expectedPID: expectedPID, requireCaretObservation: true)
            }
            channel.send(.released(id, target != nil))
            expiration = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled { self?.invalidateCaret() }
            }
        case .cancel(let id):
            if gate.consume(id) { invalidateCaret() }
        case .final(let id, let text):
            guard gate.consume(id) else { return }
            expiration?.cancel()
            expiration = nil
            let destination = target
            target = nil
            defer { destination?.stopObserving() }
            guard allowsInsertion(), CompanionProtocol.canInsert(text),
                  let verify = destination?.writeCompanionText(text) else {
                channel.send(.receipt(id, .unsafe))
                return
            }
            if verify() {
                channel.send(.receipt(id, .inserted))
                return
            }
            writeCheck = Task { [weak self, weak channel] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                self?.writeCheck = nil
                channel?.send(.receipt(id, verify() ? .inserted : .unconfirmed))
            }
        case .ready, .receipt, .released:
            channel.close()
        }
    }

    func invalidateCaret() {
        expiration?.cancel()
        expiration = nil
        target?.stopObserving()
        target = nil
    }
}
