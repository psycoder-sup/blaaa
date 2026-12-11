import Foundation
import Network

/// A bounded length-prefixed stream over an authenticated TLS-PSK connection.
@MainActor public final class CompanionChannel {
    private let connection: NWConnection
    private var closed = false
    private var timeout: Task<Void, Never>?
    public private(set) var ready = false
    public var onReady: (() -> Void)?
    public var onMessage: ((CompanionMessage) -> Void)?
    public var onClose: (() -> Void)?

    public init(_ connection: NWConnection) {
        self.connection = connection
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                switch state {
                case .ready:
                    guard PairingCode.isAuthenticated(self.connection) else { self.close(); return }
                    self.timeout?.cancel()
                    self.ready = true
                    self.onReady?()
                    if self.ready { self.receiveHeader() }
                case .failed, .cancelled, .waiting:
                    self.close()
                default:
                    break
                }
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.close() }
        }
        connection.start(queue: .main)
    }

    @discardableResult public func send(_ message: CompanionMessage, thenClose: Bool = false) -> Bool {
        guard ready, let payload = try? JSONEncoder().encode(message),
              payload.count <= CompanionProtocol.maxFrameBytes else { return false }
        let size = UInt32(payload.count).bigEndian
        var frame = withUnsafeBytes(of: size) { Data($0) }
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated { if thenClose || error != nil { self?.close() } }
        })
        return true
    }

    public func close(after delay: Duration) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { self?.close() }
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        ready = false
        timeout?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        let callback = onClose
        onClose = nil
        onMessage = nil
        onReady = nil
        callback?()
    }

    private func receiveHeader() {
        receive(count: 4) { [weak self] header in
            guard let self else { return }
            let size = header.reduce(0) { ($0 << 8) | Int($1) }
            guard size > 0, size <= CompanionProtocol.maxFrameBytes else { self.close(); return }
            self.receive(count: size) { [weak self] data in
                guard let self else { return }
                guard let message = try? JSONDecoder().decode(CompanionMessage.self, from: data) else {
                    self.close()
                    return
                }
                self.onMessage?(message)
                if self.ready { self.receiveHeader() }
            }
        }
    }

    private func receive(count: Int, completion: @escaping @MainActor (Data) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, eof, error in
            MainActor.assumeIsolated {
                guard let self, self.ready else { return }
                guard error == nil, let data, data.count == count else { self.close(); return }
                completion(data)
                if eof { self.close() }
            }
        }
    }
}
