import CoreGraphics
@testable import OptionTalk
import XCTest

final class VoiceParticlesTests: XCTestCase {
    @MainActor func testVerticalFlightsRemainInTheirLanesAndBecomePendants() {
        let meter = VoiceMeter(level: 0.6, at: 0)
        let stream = VoiceParticleStream()
        XCTAssertTrue(stream.particles(at: 0, meter: meter).isEmpty)
        stream.aim(at: CGPoint(x: 100, y: -38), time: 0)
        _ = stream.particles(at: 0, meter: meter)
        for tick in 1...600 {
            let time = Double(tick) / 60
            let particles = stream.particles(at: time, meter: meter)
            let pendants = stream.pendants(at: time, meter: meter)
            XCTAssertLessThanOrEqual(particles.count + pendants.count, 7)
            XCTAssertTrue(particles.allSatisfy { [-24.0, -16, -8, 0, 8, 16, 24].contains(Double($0.center.x)) })
            XCTAssertTrue(pendants.allSatisfy { $0.radius >= 0 && $0.centerDepth >= 0 })
        }
        XCTAssertFalse(stream.pendants(at: 0.43, meter: meter).isEmpty)
    }
    @MainActor func testIndependentMeterEnvelopes() {
        let meter = VoiceMeter(level: 0, at: 0)
        meter.record(bands: BandSnapshot([1, 0, 0, 0, 0, 0, 0]), at: 0)
        XCTAssertEqual(meter.levels(at: 1), [1, 0, 0, 0, 0, 0, 0])
        meter.record(bands: .zero, at: 1)
        XCTAssertEqual(meter.levels(at: 2), Array(repeating: 0, count: 7))
    }
}
