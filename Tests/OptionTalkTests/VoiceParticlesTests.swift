import CoreGraphics
@testable import OptionTalk
import XCTest

final class VoiceParticlesTests: XCTestCase {
    @MainActor func testSignalIsBoundedAndContinuousThroughSilence() {
        let stream = VoiceParticleStream(level: 0, at: 0)
        let tip = VoiceParticleStream.Tip(center: CGPoint(x: 40, y: 67), growth: 12)
        let target = CGPoint(x: 42, y: 26)

        for tick in 1...600 {
            let particles = stream.particles(at: Double(tick) / 60, tips: [tip], target: target)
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
        stream.record(level: 1, at: 2)
        stream.record(level: 0, at: 2.18)

        func loudY(at time: Double) throws -> CGFloat {
            let particles = stream.particles(at: time, tips: [tip], target: target)
            let loud = particles.filter { $0.diameter > 2 }
            XCTAssertFalse(loud.isEmpty)
            XCTAssertTrue(particles.contains { $0.diameter < 1.85 && $0.opacity > 0.3 })
            return try XCTUnwrap(loud.first).center.y
        }
        XCTAssertGreaterThan(try loudY(at: 2.19), try loudY(at: 2.43))
        XCTAssertTrue(stream.particles(at: 2.9, tips: [tip], target: target).allSatisfy { $0.diameter < 2 })
    }
}
