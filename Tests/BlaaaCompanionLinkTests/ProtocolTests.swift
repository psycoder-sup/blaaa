import BlaaaCompanionLink
import XCTest

final class ProtocolTests: XCTestCase {
    func testPasteOptionDecodesOnBothPeerVersions() throws {
        enum OldMessage: Codable, Equatable { case stop(UInt64) }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(OldMessage.self, from:
            encoder.encode(CompanionMessage.stop(1, compatibilityPaste: true))), .stop(1))
        XCTAssertEqual(try decoder.decode(CompanionMessage.self, from:
            encoder.encode(OldMessage.stop(1))), .stop(1))
    }

    func testReleaseIsMonotonicAndSingleUse() {
        var gate = ReleaseGate()
        XCTAssertFalse(gate.consume(1))
        XCTAssertTrue(gate.stop(1))
        XCTAssertFalse(gate.stop(1))
        XCTAssertTrue(gate.stop(2))
        XCTAssertFalse(gate.consume(1))
        XCTAssertTrue(gate.consume(2))
        XCTAssertFalse(gate.consume(2))
        XCTAssertFalse(gate.stop(2))
    }

    func testExpiredReleaseCannotBeRearmed() {
        var gate = ReleaseGate()
        let now = ContinuousClock.now
        XCTAssertTrue(gate.stop(1, now: now))
        XCTAssertFalse(gate.consume(1, now: now.advanced(by: .seconds(12))))
        XCTAssertFalse(gate.stop(1, now: now.advanced(by: .seconds(12))))
    }

    func testPairingCodeRoundTripsAndRejectsWeakInput() throws {
        let generated = try PairingCode.generate()
        XCTAssertEqual(PairingCode(generated.display.lowercased())?.serviceName, generated.serviceName)
        XCTAssertNotEqual(try PairingCode.generate().serviceName, generated.serviceName)
        XCTAssertNil(PairingCode("654321"))
        XCTAssertNil(PairingCode("0000000000000000000000000000000Z"))
    }

    func testOnlyBoundedSingleLinePlainTextIsEligible() {
        XCTAssertTrue(CompanionProtocol.canInsert("안녕 🙂"))
        XCTAssertFalse(CompanionProtocol.canInsert("  "))
        XCTAssertFalse(CompanionProtocol.canInsert("one\ntwo"))
        XCTAssertFalse(CompanionProtocol.canInsert("tab\tkey"))
        XCTAssertFalse(CompanionProtocol.canInsert(String(repeating: "🙂", count: 2049)))
    }
}
