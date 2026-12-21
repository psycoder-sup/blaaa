import CoreGraphics
@testable import OptionTalk
import XCTest

final class VoiceParticlesTests: XCTestCase {
    private let tips = [CGPoint(x: 40, y: 65)]
    private let line = VoiceParticleFlight.Target(line: 1, point: CGPoint(x: 150, y: 22))

    func testNormalSpeechStaysWithinTheParticleBudgetAndSilenceDrainsIt() {
        var flight = VoiceParticleFlight()
        for frame in 0..<42 {
            let time = Double(frame) / 30
            flight.advance(at: time, level: 0.55, tips: tips, target: line)
            let count = flight.samples(at: time, target: line).count
            XCTAssertLessThanOrEqual(count, 8)
            if frame > 21 { XCTAssertGreaterThanOrEqual(count, 4) }
        }
        flight.advance(at: 1.4, level: 0, tips: tips, target: line)
        XCTAssertFalse(flight.isEmpty, "Particles already in flight can finish on silence")
        flight.advance(at: 2, level: 0, tips: tips, target: line)
        XCTAssertTrue(flight.isEmpty)
        flight.advance(at: 2.1, level: 1, tips: tips, target: nil)
        XCTAssertTrue(flight.isEmpty)
    }

    func testParticleLeavesTheTipAndShrinksIntoTheCurrentLineEnd() throws {
        var flight = VoiceParticleFlight()
        flight.advance(at: 0, level: 0.6, tips: tips, target: line)
        let start = try XCTUnwrap(flight.samples(at: 0.01, target: line).first)
        let middle = try XCTUnwrap(flight.samples(at: 0.18, target: line).first)
        let end = try XCTUnwrap(flight.samples(at: 0.34, target: line).first)
        XCTAssertEqual(start.point.x, tips[0].x, accuracy: 1)
        XCTAssertLessThan(start.point.y, tips[0].y)
        XCTAssertGreaterThan(middle.point.x, start.point.x)
        XCTAssertEqual(end.point.x, line.point.x, accuracy: 4)
        XCTAssertEqual(end.point.y, line.point.y, accuracy: 3)
        XCTAssertLessThan(end.diameter, start.diameter)
        XCTAssertGreaterThan(end.glintOpacity, 0)
        XCTAssertTrue(flight.samples(at: 0.36, target: line).isEmpty)
    }

    func testRevisedLineRetiresOldTrajectoriesWithoutAnotherBurst() {
        var flight = VoiceParticleFlight()
        flight.advance(at: 0, level: 0.55, tips: tips, target: line)
        let revision = VoiceParticleFlight.Target(line: 1, point: CGPoint(x: 190, y: 22))
        flight.advance(at: 0.02, level: 0.55, tips: tips, target: revision)
        XCTAssertEqual(flight.samples(at: 0.02, target: revision).count, 1)
        XCTAssertTrue(flight.samples(at: 0.12, target: revision).isEmpty)

        flight.advance(at: 0.15, level: 0.55, tips: tips, target: revision)
        let next = VoiceParticleFlight.Target(line: 2, point: revision.point)
        flight.advance(at: 0.18, level: 0.55, tips: tips, target: next)
        XCTAssertEqual(flight.samples(at: 0.18, target: next).count, 1)
        XCTAssertTrue(flight.samples(at: 0.28, target: next).isEmpty)

        flight.advance(at: 0.3, level: 0.55, tips: tips, target: next)
        flight.advance(at: 0.31, level: 0, tips: tips, target: nil)
        XCTAssertTrue(flight.samples(at: 0.41, target: nil).isEmpty)
        XCTAssertTrue(VoiceParticleFlight().samples(at: 0.41, target: next).isEmpty)
    }
}
