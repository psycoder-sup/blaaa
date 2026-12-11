#if DEBUG
@testable import BlaaaCompanionLink
#else
import BlaaaCompanionLink
#endif
import Network
import XCTest

final class TransportTests: XCTestCase {
    @MainActor func testMatchingKeyTransportsOnlyFinalTextAndControlFrames() async throws {
        let key = try PairingCode.generate()
        try await exchange(serverKey: key, clientKey: key)
    }

    #if DEBUG
    @MainActor func testLocalPairingUsesLeadingZeroAndRejectsOtherCodesAndTestSets() async throws {
        let seed = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        let otherSeed = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        let mac = PairingEnrollment(acceptanceSeed: seed)
        let phone = PairingEnrollment(acceptanceSeed: seed)
        let pin = String(format: "%04d", 46)
        let server = try XCTUnwrap(mac.parse(pin))
        let client = try XCTUnwrap(phone.parse(pin))
        XCTAssertTrue(server.display == pin && server.display.first == "0")
        let wrongPIN = try XCTUnwrap(phone.parse(String(format: "%04d", 47)))
        let wrongSeed = try XCTUnwrap(PairingEnrollment(acceptanceSeed: otherSeed).parse(pin))
        XCTAssertTrue(server.serviceName == client.serviceName)
        XCTAssertTrue(server.serviceName != wrongPIN.serviceName && server.serviceName != wrongSeed.serviceName)
        try await exchange(serverKey: server, clientKey: client)
        try await reject(serverKey: server, clientKeys: [wrongPIN, wrongSeed], includePlaintext: false)
    }

    func testMissingOrMalformedLocalSeedFailsClosed() {
        for seed in [nil, Data(repeating: 0, count: 31)] as [Data?] {
            let pairing = PairingEnrollment(acceptanceSeed: seed)
            XCTAssertTrue(pairing.usesLocalPIN)
            XCTAssertFalse(pairing.available)
            XCTAssertNil(pairing.parse(String(format: "%04d", 46)))
            XCTAssertThrowsError(try pairing.generate())
        }
    }
    #endif

    func testNormalBuildOnlyUsesLongPairing() throws {
        #if !BLAAA_LOCAL_ACCEPTANCE_PAIRING
        let pairing = PairingEnrollment.current
        XCTAssertFalse(pairing.usesLocalPIN)
        XCTAssertTrue(pairing.available)
        XCTAssertNil(pairing.parse(String(format: "%04d", 46)))
        let generated = try pairing.generate()
        XCTAssertTrue(pairing.parse(generated.display)?.serviceName == generated.serviceName)
        #endif
    }

    @MainActor private func exchange(serverKey: PairingCode, clientKey: PairingCode) async throws {
        let ready = expectation(description: "listener is ready")
        let gotText = expectation(description: "received synthetic final text")
        let gotReceipt = expectation(description: "received delivery receipt")
        let listener = try makeListener(serverKey)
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
                    case .stop(1, nil):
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
        let client = CompanionChannel(NWConnection(host: "127.0.0.1", port: port, using: clientKey.parameters()))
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
        try await reject(serverKey: PairingCode.generate(), clientKeys: [PairingCode.generate()], includePlaintext: true)
    }

    @MainActor private func reject(serverKey: PairingCode, clientKeys: [PairingCode], includePlaintext: Bool) async throws {
        let listenerReady = expectation(description: "listener is ready")
        let wrongKeyClosed = expectation(description: "wrong key rejected")
        wrongKeyClosed.expectedFulfillmentCount = clientKeys.count
        let bothRejected = expectation(description: "both inbound channels closed")
        bothRejected.expectedFulfillmentCount = clientKeys.count + (includePlaintext ? 1 : 0)
        let listener = try makeListener(serverKey)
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
        let wrongKeys = clientKeys.map { key in
            CompanionChannel(NWConnection(host: "127.0.0.1", port: port, using: key.parameters()))
        }
        defer { wrongKeys.forEach { $0.close() }; servers.forEach { $0.close() } }
        for wrongKey in wrongKeys {
            wrongKey.onReady = { XCTFail("Incorrect PSK was accepted") }
            wrongKey.onClose = { wrongKeyClosed.fulfill() }
            wrongKey.start()
        }

        let plaintext = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { plaintext.cancel() }
        plaintext.stateUpdateHandler = { state in
            if case .ready = state {
                plaintext.send(content: Data("plaintext fixture".utf8), contentContext: .finalMessage,
                               isComplete: true, completion: .idempotent)
            }
        }
        if includePlaintext { plaintext.start(queue: .main) }
        await fulfillment(of: [wrongKeyClosed, bothRejected], timeout: 10)
    }

    private func makeListener(_ code: PairingCode) throws -> NWListener {
        let parameters = code.parameters()
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        return listener
    }
}
