import AppKit
import Carbon
import BlaaaCompanionLink
import Combine
import Network

@MainActor final class CompanionReceiver: ObservableObject {
    private let allowsInsertion: @MainActor () -> Bool
    private let captureCaret: @MainActor () -> CompanionTestEditor.Caret?
    private let captureCompatibilityCaret: @MainActor () -> InsertionTarget?
    private let permitsClipboardFallback: @MainActor () -> Bool
    private let clipboard: @MainActor () -> NSPasteboard
    private let secureInputEnabled: @MainActor () -> Bool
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
    private enum Target {
        case editor(CompanionTestEditor.Caret)
        case compatibility(InsertionTarget)
    }
    private var target: Target?
    private var clipboardChange: Int?
    private var releaseDeadline: ContinuousClock.Instant?
    private var releaseGeneration: UInt64 = 0
    private var targetGeneration: UInt64 = 0
    private var pasteTask: Task<Void, Never>?
    private var deliveringID: UInt64?
    private var expiration: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []

    @Published private(set) var status = L10n.text("companion.off")
    @Published private(set) var canForget = false
    @Published private(set) var rememberStatus = ""
    private(set) var pairingCode: PairingCode?
    var enabled: Bool { listener != nil }
    var hasPendingInsertion: Bool {
        pasteTask != nil || releaseDeadline.map { ContinuousClock.now < $0 } == true
    }
    var hasRememberedPhone: Bool { remembered != nil }

    init(captureCaret: @escaping @MainActor () -> CompanionTestEditor.Caret? = { nil },
         captureCompatibilityCaret: @escaping @MainActor () -> InsertionTarget? = { nil },
         permitsClipboardFallback: @escaping @MainActor () -> Bool = { false },
         clipboard: @escaping @MainActor () -> NSPasteboard = { .general },
         secureInputEnabled: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() },
         store: (any RememberedDeviceStore)? = nil,
         allowsInsertion: @escaping @MainActor () -> Bool) {
        self.store = store ?? KeychainRememberedDeviceStore()
        self.captureCaret = captureCaret
        self.captureCompatibilityCaret = captureCompatibilityCaret
        self.permitsClipboardFallback = permitsClipboardFallback
        self.clipboard = clipboard
        self.secureInputEnabled = secureInputEnabled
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
        status = L10n.text("companion.starting")
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    if self.peer == nil { self.status = L10n.text("companion.ready") }
                case .failed, .cancelled:
                    self.stop()
                    self.status = L10n.text("companion.unavailable")
                case .waiting:
                    if self.peer == nil { self.status = L10n.text("companion.waiting") }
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
                MainActor.assumeIsolated { self?.invalidateTarget() }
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
        status = L10n.text("companion.off")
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
            rememberStatus = canForget ? L10n.text("companion.remembered") : ""
        } catch {
            remembered = nil
            canForget = true
            rememberStatus = L10n.text("companion.keychainRead")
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
                        self.rememberStatus = L10n.text("companion.rememberedUnavailable")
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
            rememberStatus = L10n.text("companion.rememberedUnavailable")
        }
    }

    func forgetDevice() {
        guard canForget else { return }
        let id = remembered?.id
        let connectedPeer = peerCredentialID == id && id != nil ? peer : nil
        if eraseRemembered() {
            rememberStatus = L10n.text("companion.forgotMac")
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
            rememberStatus = L10n.text("companion.keychainRemove")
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
            self.status = L10n.text("companion.connected")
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
            self.status = self.enabled ? L10n.text("companion.ready") : L10n.text("companion.off")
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
                if !canForget { rememberStatus = L10n.text("companion.forgotBoth") }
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
                rememberStatus = L10n.text("companion.remembered")
                peerCredentialID = device.id
                startRememberedListener()
                channel.send(.remembered(device))
            } catch {
                rememberStatus = L10n.text("companion.keychainSave")
                channel.send(.rememberUnavailable)
            }
        case .revoke(let id) where id == peerCredentialID && id == remembered?.id:
            invalidateCaret()
            let removed = eraseRemembered()
            awaitingRevocation = id
            if removed {
                rememberStatus = L10n.text("companion.forgotMac")
                if channel.send(.revoked(id), thenClose: true) {
                    channel.close(after: .seconds(3))
                    return
                }
            }
            channel.close()
        case .stop(let id, let compatibilityPaste):
            guard gate.stop(id) else { return }
            invalidateCaret()
            guard enabled, allowsInsertion(), !secureInputEnabled() else {
                channel.send(.released(id, false))
                return
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            if let editor = captureCaret() {
                target = .editor(editor)
            } else if compatibilityPaste == true, let external = captureCompatibilityCaret() {
                target = .compatibility(external)
            }
            if compatibilityPaste == true && permitsClipboardFallback() {
                clipboardChange = clipboard().changeCount
            }
            let accepted = target != nil || clipboardChange != nil
            guard channel.send(.released(id, accepted)), accepted else {
                invalidateCaret()
                return
            }
            releaseDeadline = deadline
            expiration = Task { [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                if !Task.isCancelled { self?.invalidateCaret() }
            }
        case .cancel(let id):
            if gate.consume(id) || deliveringID == id { invalidateCaret() }
        case .final(let id, let text):
            guard gate.consume(id) else { return }
            deliver(text, id: id, from: channel)
        default:
            channel.close()
        }
    }

    func invalidateCaret() {
        releaseGeneration &+= 1
        pasteTask?.cancel()
        pasteTask = nil
        deliveringID = nil
        expiration?.cancel()
        expiration = nil
        releaseDeadline = nil
        clipboardChange = nil
        invalidateTarget()
    }

    private func invalidateTarget() {
        targetGeneration &+= 1
        if case .compatibility(let candidate) = target { candidate.stopObserving() }
        target = nil
    }

    private func deliver(_ text: String, id: UInt64, from channel: CompanionChannel) {
        guard enabled, allowsInsertion(), !secureInputEnabled(), CompanionProtocol.canInsert(text),
              let deadline = releaseDeadline, ContinuousClock.now < deadline else {
            invalidateCaret()
            channel.send(.receipt(id, .unsafe))
            return
        }
        let destination = target
        let change = clipboardChange
        target = nil
        clipboardChange = nil
        releaseDeadline = nil
        expiration?.cancel()
        expiration = nil
        let release = releaseGeneration
        let capturedTarget = targetGeneration
        if case .editor(let editor) = destination, editor.insert(text) {
            channel.send(.receipt(id, .inserted))
            return
        }
        deliveringID = id
        pasteTask = Task { [weak self, weak channel] in
            defer {
                if case .compatibility(let candidate) = destination { candidate.stopObserving() }
                if self?.releaseGeneration == release {
                    self?.pasteTask = nil
                    self?.deliveringID = nil
                }
            }
            guard let self, let channel else { return }
            let isLive = {
                !Task.isCancelled && self.enabled && self.peer === channel && channel.ready &&
                    self.releaseGeneration == release && self.allowsInsertion() &&
                    !self.secureInputEnabled() && ContinuousClock.now < deadline
            }
            guard isLive() else { return }
            let fallback = change.map { change in
                ClipboardPaste.Fallback(changeAtRelease: change) { isLive() && self.permitsClipboardFallback() }
            }
            let result: Delivery
            if case .compatibility(let candidate) = destination,
               let delivery = try? await candidate.pasteCompanionText(text, isCurrent: {
                   isLive() && self.targetGeneration == capturedTarget
               }, fallback: fallback) {
                result = delivery
            } else if let fallback, ClipboardPaste.copy(text, on: self.clipboard(), fallback: fallback) {
                result = .copiedToMacClipboard
            } else {
                result = .unsafe
            }
            if self.peer === channel, self.releaseGeneration == release, !Task.isCancelled {
                channel.send(.receipt(id, result))
            }
        }
    }
}
