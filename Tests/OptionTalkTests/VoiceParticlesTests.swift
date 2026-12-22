import CoreGraphics
@testable import OptionTalk
import XCTest

final class VoiceParticlesTests: XCTestCase {
    @MainActor func testHeldParticlesConvergeAtTheTargetFarFromTheChip() throws {
        let stream = VoiceParticleStream(level: 0.6, at: 0)
        let tip = VoiceParticleStream.Tip(center: .zero, growth: 12)
        let first = CGPoint(x: -36, y: -38)
        let farRight = CGPoint(x: 150, y: -38)
        stream.aim(at: first, time: 0)
        let before = try XCTUnwrap(stream.particles(at: 15, tips: [tip]).first)
        XCTAssertEqual(before.center.x, first.x, accuracy: 2)
        stream.aim(at: farRight, time: 15)
        let turn = try XCTUnwrap(stream.particles(at: 15.09, tips: [tip]).first)
        XCTAssertGreaterThan(turn.center.x, first.x)
        XCTAssertLessThan(turn.center.x, farRight.x)
        let settled = try XCTUnwrap(stream.particles(at: 19.995, tips: [tip]).first)
        XCTAssertEqual(settled.center.x, farRight.x, accuracy: 2)
        XCTAssertEqual(settled.center.y, farRight.y, accuracy: 3)
        XCTAssertGreaterThan(settled.opacity, 0.10)
    }

    @MainActor func testSignalIsBoundedAndContinuousThroughSilence() {
        let stream = VoiceParticleStream(level: 0, at: 0)
        let tip = VoiceParticleStream.Tip(center: CGPoint(x: 40, y: 67), growth: 12)
        let target = CGPoint(x: 42, y: 26)
        stream.aim(at: target, time: 0)

        for tick in 1...600 {
            let particles = stream.particles(at: Double(tick) / 60, tips: [tip])
            XCTAssertTrue(particles.contains { $0.opacity >= 0.24 })
            XCTAssertLessThanOrEqual(particles.count, 15)
            XCTAssertTrue(particles.allSatisfy {
                (tip.center.x...target.x).contains($0.center.x) && (target.y...65).contains($0.center.y)
            })
        }
    }

    @MainActor func testLoudPulseTravelsUpwardThroughQuietParticles() throws {
        let stream = VoiceParticleStream(level: 0, at: 0)
        let tip = VoiceParticleStream.Tip(center: CGPoint(x: 40, y: 67), growth: 12)
        let target = CGPoint(x: 42, y: 26)
        stream.aim(at: target, time: 0)
        stream.record(level: 1, at: 2)
        stream.record(level: 0, at: 2.18)

        func loudY(at time: Double) throws -> CGFloat {
            let particles = stream.particles(at: time, tips: [tip])
            let loud = particles.filter { $0.diameter > 2 }
            XCTAssertFalse(loud.isEmpty)
            XCTAssertTrue(particles.contains { $0.diameter < 1.85 && $0.opacity > 0.3 })
            return try XCTUnwrap(loud.first).center.y
        }
        XCTAssertGreaterThan(try loudY(at: 2.19), try loudY(at: 2.43))
        XCTAssertTrue(stream.particles(at: 2.9, tips: [tip]).allSatisfy { $0.diameter < 2 })
    }
}
