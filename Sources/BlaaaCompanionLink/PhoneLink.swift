import Foundation
import Network

@MainActor public final class PhoneLink {
    public enum Status: Equatable {
        case off, searching, authenticating, remembering, connected, unavailable, forgetting
    }

    typealias Browse = @MainActor (String, @escaping @MainActor (NWEndpoint?) -> Void) -> (() -> Void)

    private let store: any RememberedDeviceStore
    private let browse: Browse
    private let attemptLimit: Duration
    private var cancelBrowser: (() -> Void)?
    private var channel: CompanionChannel?
    private var attempt: UUID?
    private var timeout: Task<Void, Never>?
    private var foreground = false
    private var disconnectedInSession = false
    private var revokingID: UUID?
    private var nextRelease: UInt64 = 0
    private enum ReleasePhase { case awaiting, offered, sent }
    private var release: (id: UInt64, phase: ReleasePhase)?

    public private(set) var status = Status.off {
        didSet { onStatus?(status) }
    }
    public private(set) var remembered: RememberedDevice?
    public private(set) var storageUnavailable = false
    public var onStatus: ((Status) -> Void)?
    public var onMessage: ((CompanionMessage) -> Void)?
    public var onRememberedChange: (() -> Void)?
    public var onNotice: ((String) -> Void)?

    public convenience init() {
        self.init(store: KeychainRememberedDeviceStore(), browse: Self.browseLAN)
    }

    init(store: any RememberedDeviceStore, attemptLimit: Duration = .seconds(18), browse: @escaping Browse) {
        self.store = store
        self.browse = browse
        self.attemptLimit = attemptLimit
    }

    public func setForeground(_ active: Bool, enteringBackground: Bool) {
        if enteringBackground { disconnectedInSession = false }
        guard active != foreground else { return }
        foreground = active
        guard active else {
            clearConnection()
            return
        }
        do {
            remembered = try store.load()
            storageUnavailable = false
        } catch {
            remembered = nil
            storageUnavailable = true
            onNotice?("The remembered device couldn’t be read from Keychain.")
        }
        onRememberedChange?()
        if !disconnectedInSession { reconnect() }
    }

    public func connect(using code: PairingCode, remember: Bool) {
        guard foreground, remembered == nil, canConnect else { return }
        start(serviceName: code.serviceName, parameters: code.parameters(), remember: remember && !storageUnavailable)
    }

    public func reconnect() {
        guard foreground, let remembered, canConnect else { return }
        start(serviceName: remembered.serviceName, parameters: remembered.parameters(), remember: false)
    }

    public func disconnect() {
        disconnectedInSession = true
        clearConnection()
    }

    public func forget() {
        guard foreground, status != .forgetting, remembered != nil || storageUnavailable else { return }
        let id = remembered?.id
        let connected = status == .connected
        disconnectedInSession = true
        let removed = eraseLocal()
        if removed {
            onNotice?(id == nil ? "Device forgotten on iPhone." :
                        "Device forgotten on iPhone. Use Forget Device on the Mac if it still remembers this iPhone.")
        }
        guard connected, let id, let channel else {
            clearConnection()
            return
        }
        revokingID = id
        status = .forgetting
        if channel.send(.revoke(id)) {
            channel.close(after: .seconds(3))
        } else {
            clearConnection()
        }
    }

    public func markRelease() -> UInt64? {
        guard foreground, status == .connected, let channel else { return nil }
        nextRelease += 1
        release = nil
        guard channel.send(.stop(nextRelease, compatibilityPaste: true)) else { return nil }
        release = (nextRelease, .awaiting)
        return nextRelease
    }

    @discardableResult public func send(_ message: CompanionMessage) -> Bool {
        guard foreground, status == .connected, let channel, let release else { return false }
        switch message {
        case .final(let id, let text) where id == release.id && release.phase == .offered:
            guard CompanionProtocol.canInsert(text), channel.send(message) else { return false }
            self.release = (id, .sent)
            return true
        case .cancel(let id) where id == release.id && release.phase != .sent:
            self.release = nil
            return channel.send(message)
        default:
            return false
        }
    }

    private var canConnect: Bool { status == .off || status == .unavailable }

    private func start(serviceName: String, parameters: NWParameters, remember: Bool) {
        let id = UUID()
        attempt = id
        status = .searching
        timeout = Task { [weak self, attemptLimit] in
            try? await Task.sleep(for: attemptLimit)
            guard !Task.isCancelled, let self, self.attempt == id else { return }
            self.clearConnection(as: .unavailable)
        }
        let cancel = browse(serviceName) { [weak self] endpoint in
            guard let self, self.foreground, self.attempt == id, self.channel == nil else { return }
            guard let endpoint else { self.clearConnection(as: .unavailable); return }
            self.attach(to: endpoint, parameters: parameters, remember: remember)
        }
        if attempt == id { cancelBrowser = cancel } else { cancel() }
    }

    private func clearConnection(as newStatus: Status = .off) {
        finishAttempt()
        revokingID = nil
        release = nil
        let previous = channel
        channel = nil
        previous?.close()
        status = newStatus
    }

    private func finishAttempt() {
        attempt = nil
        timeout?.cancel()
        timeout = nil
        cancelBrowser?()
        cancelBrowser = nil
    }

    private func attach(to endpoint: NWEndpoint, parameters: NWParameters, remember: Bool) {
        status = .authenticating
        let channel = CompanionChannel(NWConnection(to: endpoint, using: parameters))
        self.channel = channel
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, self.foreground, self.channel === channel else { return }
            self.receive(message, from: channel, remember: remember)
        }
        channel.onClose = { [weak self, weak channel] in
            guard let self, let channel, self.channel === channel else { return }
            self.clearConnection(as: self.status == .forgetting ? .off : .unavailable)
        }
        channel.start()
    }

    private func receive(_ message: CompanionMessage, from channel: CompanionChannel, remember: Bool) {
        switch message {
        case .ready where status == .authenticating:
            if remember {
                status = .remembering
                if !channel.send(.rememberMac) { clearConnection(as: .unavailable) }
            } else {
                connected()
            }
        case .remembered(let device) where status == .remembering && device.isValid:
            do {
                try store.save(device)
                remembered = device
                onNotice?("")
                onRememberedChange?()
                connected()
            } catch {
                // The Mac already saved this generation. Request its removal over the same authenticated channel.
                onNotice?("The iPhone couldn’t save the Mac in Keychain.")
                finishAttempt()
                revokingID = device.id
                status = .forgetting
                if channel.send(.revoke(device.id)) { channel.close(after: .seconds(3)) }
                else { clearConnection() }
            }
        case .rememberUnavailable where status == .remembering:
            onNotice?("The Mac couldn’t save this iPhone. This connection is temporary.")
            connected()
        case .released(let id, let accepted) where status == .connected:
            guard release?.id == id, release?.phase == .awaiting else { return }
            release = accepted ? (id, .offered) : nil
            onMessage?(message)
        case .receipt(let id, _) where status == .connected:
            guard release?.id == id, release?.phase == .sent else { return }
            release = nil
            onMessage?(message)
        case .revoke(let id) where status == .forgetting && revokingID == id && !storageUnavailable:
            acknowledgeRevocation(id, over: channel)
        case .revoke(let id) where status == .connected && remembered?.id == id:
            let removed = eraseLocal()
            disconnectedInSession = true
            status = .forgetting
            if removed {
                onNotice?("The Mac forgot this iPhone.")
                acknowledgeRevocation(id, over: channel)
            } else {
                clearConnection()
            }
        case .revoked(let id) where status == .forgetting && revokingID == id:
            if !storageUnavailable && disconnectedInSession {
                onNotice?("Device forgotten on iPhone and Mac.")
            }
            clearConnection()
        default:
            clearConnection(as: status == .forgetting ? .off : .unavailable)
        }
    }

    private func acknowledgeRevocation(_ id: UUID, over channel: CompanionChannel) {
        if channel.send(.revoked(id), thenClose: true) {
            channel.close(after: .seconds(3))
        } else {
            clearConnection()
        }
    }

    private func connected() {
        finishAttempt()
        status = .connected
    }

    private func eraseLocal() -> Bool {
        remembered = nil
        do {
            try store.remove()
            storageUnavailable = false
        } catch {
            storageUnavailable = true
            onNotice?("The iPhone couldn’t remove the Keychain item. Tap Forget Device to retry.")
        }
        onRememberedChange?()
        return !storageUnavailable
    }

    private static func browseLAN(name: String, update: @escaping @MainActor (NWEndpoint?) -> Void) -> () -> Void {
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        let browser = NWBrowser(for: .bonjour(type: CompanionProtocol.serviceType, domain: "local."), using: parameters)
        browser.stateUpdateHandler = { state in
            MainActor.assumeIsolated {
                if case .failed = state { update(nil) }
            }
        }
        browser.browseResultsChangedHandler = { results, _ in
            MainActor.assumeIsolated {
                for result in results {
                    guard case .service(let candidate, _, _, _) = result.endpoint, candidate == name else { continue }
                    update(result.endpoint)
                    break
                }
            }
        }
        browser.start(queue: .main)
        return {
            browser.stateUpdateHandler = nil
            browser.browseResultsChangedHandler = nil
            browser.cancel()
        }
    }
}
