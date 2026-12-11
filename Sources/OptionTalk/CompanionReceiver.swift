import AppKit
import BlaaaCompanionLink
import Combine
import Network

@MainActor final class CompanionReceiver: ObservableObject {
    private let allowsInsertion: @MainActor () -> Bool
    private let captureCaret: @MainActor () -> CompanionTestEditor.Caret?
    private let store: any RememberedDeviceStore
    private var listener: NWListener?
    private var rememberedListener: NWListener?
    private var remembered: RememberedDevice?
    private var advertise = true
    private var peerCredentialID: UUID?
    private var canEnrollPeer = false
    private var awaitingRevocation: UUID?
    private var candidates: [UUID: CompanionChannel] = [:]
    private var peer: CompanionChannel?
    private var gate = ReleaseGate()
    private var target: CompanionTestEditor.Caret?
    private var expiration: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []

    @Published private(set) var status = "Off"
    @Published private(set) var canForget = false
    @Published private(set) var rememberStatus = ""
    private(set) var pairingCode: PairingCode?
    var enabled: Bool { listener != nil }
    var hasRememberedPhone: Bool { remembered != nil }

    init(captureCaret: @escaping @MainActor () -> CompanionTestEditor.Caret? = { nil },
         store: (any RememberedDeviceStore)? = nil,
         allowsInsertion: @escaping @MainActor () -> Bool) {
        self.store = store ?? KeychainRememberedDeviceStore()
        self.captureCaret = captureCaret
        self.allowsInsertion = allowsInsertion
        reloadRemembered()
    }

    func start(code: PairingCode, advertise: Bool = true) throws {
        guard !enabled else { return }
        self.advertise = advertise
        reloadRemembered()
        let listener = try makeListener(parameters: code.parameters(), name: code.serviceName)
        self.listener = listener
        pairingCode = code
        status = "Starting…"
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    if self.peer == nil { self.status = "Ready to pair" }
                case .failed, .cancelled:
                    self.stop()
                    self.status = "Unavailable · check Local Network access"
                case .waiting:
                    if self.peer == nil { self.status = "Waiting · check Local Network access" }
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { connection.cancel(); return }
                self.accept(connection, credentialID: nil)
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
        startRememberedListener()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        rememberedListener?.cancel()
        rememberedListener = nil
        pairingCode = nil
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers.removeAll()
        let channels = Array(candidates.values)
        for channel in channels { channel.close() }
        invalidateCaret()
        status = "Off"
    }

    var port: NWEndpoint.Port? { boundPort(of: listener) }
    var rememberedPort: NWEndpoint.Port? { boundPort(of: rememberedListener) }

    private func boundPort(of listener: NWListener?) -> NWEndpoint.Port? {
        guard let port = listener?.port, port != .any else { return nil }
        return port
    }

    private func makeListener(parameters: NWParameters, name: String) throws -> NWListener {
        if !advertise { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        let listener = try NWListener(using: parameters)
        if advertise {
            listener.service = NWListener.Service(name: name, type: CompanionProtocol.serviceType, domain: "local.")
        }
        return listener
    }

    private func reloadRemembered() {
        do {
            remembered = try store.load()
            canForget = remembered != nil
            rememberStatus = canForget ? "iPhone remembered" : ""
        } catch {
            remembered = nil
            canForget = true
            rememberStatus = "Couldn’t read remembered iPhone from Keychain"
        }
    }

    private func startRememberedListener() {
        guard enabled, let remembered else { return }
        do {
            let listener = try makeListener(parameters: remembered.parameters(), name: remembered.serviceName)
            rememberedListener = listener
            let id = remembered.id
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.rememberedListener === listener else { return }
                    switch state {
                    case .failed, .cancelled:
                        self.rememberedListener = nil
                        self.rememberStatus = "Remembered iPhone unavailable · restart the receiver"
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.rememberedListener === listener,
                          self.remembered?.id == id else { connection.cancel(); return }
                    self.accept(connection, credentialID: id)
                }
            }
            listener.start(queue: .main)
        } catch {
            rememberStatus = "Remembered iPhone unavailable · restart the receiver"
        }
    }

    func forgetDevice() {
        guard canForget else { return }
        let id = remembered?.id
        let connectedPeer = peerCredentialID == id && id != nil ? peer : nil
        if eraseRemembered() {
            rememberStatus = "Device forgotten on Mac"
        }
        guard let id, let connectedPeer else { return }
        awaitRevocation(of: id, from: connectedPeer)
    }

    private func eraseRemembered() -> Bool {
        rememberedListener?.cancel()
        rememberedListener = nil
        remembered = nil
        for candidate in Array(candidates.values) where candidate !== peer { candidate.close() }
        do {
            try store.remove()
            canForget = false
            return true
        } catch {
            canForget = true
            rememberStatus = "Couldn’t remove Keychain item · retry Forget Device"
            return false
        }
    }

    private func awaitRevocation(of id: UUID, from channel: CompanionChannel) {
        invalidateCaret()
        canEnrollPeer = false
        awaitingRevocation = id
        if channel.send(.revoke(id)) { channel.close(after: .seconds(3)) }
        else { channel.close() }
    }

    private func accept(_ connection: NWConnection, credentialID: UUID?) {
        guard peer == nil, candidates.count < 4 else { connection.cancel(); return }
        let id = UUID()
        let channel = CompanionChannel(connection)
        candidates[id] = channel
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel, self.peer == nil else { channel?.close(); return }
            guard credentialID == nil || credentialID == self.remembered?.id else { channel.close(); return }
            self.peer = channel
            self.peerCredentialID = credentialID
            self.canEnrollPeer = credentialID == nil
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
            self.peerCredentialID = nil
            self.canEnrollPeer = false
            self.awaitingRevocation = nil
            self.invalidateCaret()
            self.status = self.enabled ? "Ready to pair" : "Off"
        }
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, self.peer === channel else { return }
            self.receive(message, from: channel)
        }
        channel.start()
    }

    private func receive(_ message: CompanionMessage, from channel: CompanionChannel) {
        if let id = awaitingRevocation {
            switch message {
            case .revoked(id):
                if !canForget { rememberStatus = "Device forgotten on Mac and iPhone" }
                channel.close()
            case .revoke(id) where !canForget:
                if channel.send(.revoked(id), thenClose: true) { channel.close(after: .seconds(3)) }
                else { channel.close() }
            default:
                break
            }
            return
        }
        switch message {
        case .rememberMac where canEnrollPeer:
            canEnrollPeer = false
            do {
                let device = try RememberedDevice.generate(macName: Host.current().localizedName ?? "Mac")
                try store.save(device)
                rememberedListener?.cancel()
                rememberedListener = nil
                remembered = device
                canForget = true
                rememberStatus = "iPhone remembered"
                peerCredentialID = device.id
                startRememberedListener()
                channel.send(.remembered(device))
            } catch {
                rememberStatus = "Couldn’t save iPhone in Keychain"
                channel.send(.rememberUnavailable)
            }
        case .revoke(let id) where id == peerCredentialID && id == remembered?.id:
            invalidateCaret()
            let removed = eraseRemembered()
            awaitingRevocation = id
            if removed {
                rememberStatus = "Device forgotten on Mac"
                if channel.send(.revoked(id), thenClose: true) {
                    channel.close(after: .seconds(3))
                    return
                }
            }
            channel.close()
        case .stop(let id):
            guard gate.stop(id) else { return }
            invalidateCaret()
            if allowsInsertion() { target = captureCaret() }
            channel.send(.released(id, target != nil))
            guard target != nil else { return }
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
            let inserted = allowsInsertion() && destination?.insert(text) == true
            channel.send(.receipt(id, inserted ? .inserted : .unsafe))
        default:
            channel.close()
        }
    }

    func invalidateCaret() {
        expiration?.cancel()
        expiration = nil
        target = nil
    }
}
