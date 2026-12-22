import CoreGraphics
@testable import OptionTalk
import XCTest

final class VoiceParticlesTests: XCTestCase {
    @MainActor func testFreshStreamStaggersLaunchesFromAllSevenAnimatedBarTops() throws {
        let meter = VoiceMeter(level: 0, at: 0)
        meter.record(level: 1, at: 1)
        let start = 1.004
        let stream = VoiceParticleStream()
        stream.aim(at: CGPoint(x: 130, y: -38), time: start - 1)

        let initial = stream.particles(at: start, meter: meter)
        XCTAssertEqual(initial.count, 1)
        let first = try XCTUnwrap(initial.first)
        XCTAssertEqual(first.center.x, -24)
        XCTAssertEqual(first.opacity, 0)
        let growth: [CGFloat] = [3, 7, 11, 15, 11, 7, 3]
        for index in growth.indices {
            let birth = start + Double(index) * 0.64 / 7
            let particles = stream.particles(at: birth + 0.0001, meter: meter)
            XCTAssertEqual(particles.count, index + 1)
            let newborn = try XCTUnwrap(particles.last)
            let expectedLevel = 1 - pow(max(0, 1 - (birth - 1) / 0.045), 3)
            XCTAssertEqual(newborn.center.x, CGFloat(index - 3) * 8, accuracy: 0.01)
            XCTAssertEqual(newborn.center.y, -(4 + growth[index] * expectedLevel) / 2, accuracy: 0.01)
        }
    }

    @MainActor func testLaunchedParticlesKeepTheRecordedMeterEnvelope() {
        let rising = VoiceMeter(level: 0, at: 0)
        let falling = VoiceMeter(level: 0, at: 0)
        for meter in [rising, falling] { meter.record(level: 1, at: 0.02) }

        let stream = VoiceParticleStream()
        stream.aim(at: CGPoint(x: 40, y: -38), time: 0)
        _ = stream.particles(at: 0, meter: rising)
        falling.record(level: 0, at: 0.55)
        let time = 0.637
        XCTAssertGreaterThan(rising.level(at: time), falling.level(at: time) + 0.8)

        let beforeFall = stream.particles(at: time, meter: rising)
        let afterFall = stream.particles(at: time, meter: falling)
        XCTAssertEqual(afterFall.count, 7)
        for (first, second) in zip(beforeFall, afterFall) {
            XCTAssertEqual(first.center, second.center)
            XCTAssertEqual(first.diameter, second.diameter)
        }
        XCTAssertGreaterThan(beforeFall[3].diameter, beforeFall[0].diameter + 0.7)
    }

    @MainActor func testHeldTextKeepsAtMostOneFlightPerBar() {
        let meter = VoiceMeter(level: 0, at: 0)
        let stream = VoiceParticleStream()
        stream.aim(at: CGPoint(x: 42, y: -38), time: 0)
        _ = stream.particles(at: 0, meter: meter)

        for tick in 36...600 {
            let particles = stream.particles(at: Double(tick) / 60, meter: meter)
            XCTAssertEqual(particles.count, 7)
            XCTAssertTrue(particles.contains { $0.opacity >= 0.24 })
            XCTAssertTrue(particles.allSatisfy {
                (-24...42).contains($0.center.x) && (-38 ... -2).contains($0.center.y)
            })
        }
    }

    @MainActor func testHeldParticlesConvergeAfterTheInsertionPointMoves() throws {
        let meter = VoiceMeter(level: 0.6, at: 0)
        let stream = VoiceParticleStream()
        let first = CGPoint(x: -36, y: -38)
        let farRight = CGPoint(x: 150, y: -38)
        stream.aim(at: first, time: 0)
        _ = stream.particles(at: 0, meter: meter)
        let before = try XCTUnwrap(stream.particles(at: 1.25, meter: meter).first)
        XCTAssertEqual(before.center.x, first.x, accuracy: 2)

        stream.aim(at: farRight, time: 1.26)
        let turn = try XCTUnwrap(stream.particles(at: 1.35, meter: meter).last)
        XCTAssertGreaterThan(turn.center.x, first.x)
        XCTAssertLessThan(turn.center.x, farRight.x)

        let settled = try XCTUnwrap(stream.particles(at: 3.17, meter: meter).first)
        XCTAssertEqual(settled.center.x, farRight.x, accuracy: 2)
        XCTAssertEqual(settled.center.y, farRight.y, accuracy: 3)
        XCTAssertGreaterThan(settled.opacity, 0.10)
    }
}
