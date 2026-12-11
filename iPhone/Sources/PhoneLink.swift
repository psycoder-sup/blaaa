import Foundation
import Network

@MainActor final class PhoneLink {
    enum Status: Equatable { case off, searching, authenticating, connected, unavailable }

    private var browser: NWBrowser?
    private var channel: CompanionChannel?
    private var timeout: Task<Void, Never>?
    private var nextRelease: UInt64 = 0
    private(set) var status = Status.off {
        didSet { onStatus?(status) }
    }
    var onStatus: ((Status) -> Void)?
    var onMessage: ((CompanionMessage) -> Void)?

    func connect(using code: PairingCode) {
        disconnect()
        status = .searching
        let browser = NWBrowser(for: .bonjour(type: CompanionProtocol.serviceType, domain: "local."), using: .tcp)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                if case .failed = state { self.disconnect(as: .unavailable) }
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser, self.channel == nil else { return }
                for result in results {
                    guard case .service(let name, _, _, _) = result.endpoint, name == code.serviceName else { continue }
                    self.attach(to: result.endpoint, using: code)
                    break
                }
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(18))
            if !Task.isCancelled { self?.disconnect(as: .unavailable) }
        }
        browser.start(queue: .main)
    }

    func disconnect(as newStatus: Status = .off) {
        timeout?.cancel()
        timeout = nil
        browser?.cancel()
        browser = nil
        let previous = channel
        channel = nil
        previous?.close()
        status = newStatus
    }

    func markRelease() -> UInt64? {
        guard status == .connected, let channel else { return nil }
        nextRelease += 1
        return channel.send(.stop(nextRelease)) ? nextRelease : nil
    }

    @discardableResult func send(_ message: CompanionMessage) -> Bool {
        status == .connected && channel?.send(message) == true
    }

    private func attach(to endpoint: NWEndpoint, using code: PairingCode) {
        status = .authenticating
        let channel = CompanionChannel(NWConnection(to: endpoint, using: code.parameters()))
        self.channel = channel
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, self.channel === channel else { return }
            switch message {
            case .ready where self.status == .authenticating:
                self.timeout?.cancel()
                self.browser?.cancel()
                self.browser = nil
                self.status = .connected
            case .released where self.status == .connected,
                 .receipt where self.status == .connected:
                self.onMessage?(message)
            default:
                self.disconnect(as: .unavailable)
            }
        }
        channel.onClose = { [weak self, weak channel] in
            guard let self, let channel, self.channel === channel else { return }
            self.disconnect(as: .unavailable)
        }
        channel.start()
    }
}
