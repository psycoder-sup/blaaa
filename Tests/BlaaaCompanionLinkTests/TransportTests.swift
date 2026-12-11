import BlaaaCompanionLink
import Network
import XCTest

final class TransportTests: XCTestCase {
    @MainActor func testMatchingKeyTransportsOnlyFinalTextAndControlFrames() async throws {
        let key = try PairingCode.generate()
        let ready = expectation(description: "listener is ready")
        let gotText = expectation(description: "received synthetic final text")
        let gotReceipt = expectation(description: "received delivery receipt")
        let listener = try makeListener(key)
        defer { listener.cancel() }
        var server: CompanionChannel?
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                let channel = CompanionChannel(connection)
                server = channel
                var gate = ReleaseGate()
                channel.onMessage = { [weak channel] in
                    switch $0 {
                    case .stop(1):
                        XCTAssertTrue(gate.stop(1))
                        channel?.send(.released(1, true))
                    case .final(1, let text):
                        XCTAssertTrue(gate.consume(1))
                        XCTAssertEqual(text, "안녕 🙂")
                        gotText.fulfill()
                        channel?.send(.receipt(1, .inserted))
                    default:
                        XCTFail("Unexpected request")
                    }
                }
                channel.start()
            }
        }
        listener.start(queue: .main)
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        let client = CompanionChannel(NWConnection(host: "127.0.0.1", port: port, using: key.parameters()))
        defer { client.close(); server?.close() }
        client.onReady = { [weak client] in client?.send(.stop(1)) }
        client.onMessage = { [weak client] in
            switch $0 {
            case .released(1, true): client?.send(.final(1, "안녕 🙂"))
            case .receipt(1, .inserted): gotReceipt.fulfill()
            default: XCTFail("Unexpected response")
            }
        }
        client.start()
        await fulfillment(of: [gotText, gotReceipt], timeout: 5, enforceOrder: true)
    }

    @MainActor func testWrongKeyAndPlainTCPNeverReachApplicationProtocol() async throws {
        let key = try PairingCode.generate()
        let listenerReady = expectation(description: "listener is ready")
        let wrongKeyClosed = expectation(description: "wrong key rejected")
        let bothRejected = expectation(description: "both inbound channels closed")
        bothRejected.expectedFulfillmentCount = 2
        let listener = try makeListener(key)
        defer { listener.cancel() }
        var servers: [CompanionChannel] = []
        listener.stateUpdateHandler = { if case .ready = $0 { listenerReady.fulfill() } }
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                let server = CompanionChannel(connection)
                servers.append(server)
                server.onReady = { XCTFail("Unauthenticated client reached ready") }
                server.onMessage = { _ in XCTFail("Unauthenticated message reached application") }
                server.onClose = { bothRejected.fulfill() }
                server.start()
            }
        }
        listener.start(queue: .main)
        await fulfillment(of: [listenerReady], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        let wrongKey = CompanionChannel(NWConnection(host: "127.0.0.1", port: port, using: try PairingCode.generate().parameters()))
        defer { wrongKey.close(); servers.forEach { $0.close() } }
        wrongKey.onReady = { XCTFail("Incorrect PSK was accepted") }
        wrongKey.onClose = { wrongKeyClosed.fulfill() }
        wrongKey.start()

        let plaintext = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { plaintext.cancel() }
        plaintext.stateUpdateHandler = { state in
            if case .ready = state {
                plaintext.send(content: Data("plaintext fixture".utf8), contentContext: .finalMessage,
                               isComplete: true, completion: .idempotent)
            }
        }
        plaintext.start(queue: .main)
        await fulfillment(of: [wrongKeyClosed, bothRejected], timeout: 10)
    }

    private func makeListener(_ code: PairingCode) throws -> NWListener {
        let parameters = code.parameters()
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        return listener
    }
}
