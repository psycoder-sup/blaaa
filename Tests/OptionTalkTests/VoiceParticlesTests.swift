import CoreGraphics
@testable import OptionTalk
import XCTest

final class VoiceParticlesTests: XCTestCase {
    @MainActor func testQuietLevelChangesMoveTheVisibleCenterBar() {
        let meter = VoiceMeter()
        let center = VoiceMeter.bars[3]
        func height(at time: TimeInterval) -> CGFloat {
            center.height(at: meter.reading(at: time).levels[3])
        }

        XCTAssertEqual(height(at: 0), 4)
        meter.record(level: 7, bands: .init([0.16, 0.11, 0.09, 0.20, 0.1, 0.06, 0.04]), at: 1)
        let quiet = height(at: 1.05)
        XCTAssertGreaterThan(quiet, 7)

        meter.record(level: 10, bands: .init([0.27, 0.23, 0.21, 0.31, 0.22, 0.17, 0.15]), at: 2)
        let stronger = height(at: 2.05)
        XCTAssertGreaterThan(stronger - quiet, 3.5)
        XCTAssertLessThan(stronger, 13)

        meter.record(level: 2, bands: .zero, at: 3)
        XCTAssertEqual(height(at: 3.17), 4)
    }

    @MainActor func testQuietSpeechIsVisibleAndNormalSpeechLeavesHeadroom() {
        let meter = VoiceMeter()
        let quiet = BandSnapshot([0.34, 0.28, 0.23, 0.18, 0.13, 0.10, 0.08])
        meter.record(level: 8, bands: quiet, at: 0)
        let attack = meter.reading(at: 0.018)
        let settled = meter.reading(at: 0.05)
        XCTAssertGreaterThan(attack.levels[0], settled.levels[0] * 0.65)
        XCTAssertGreaterThan(settled.levels[0], settled.levels[6] + 0.12)
        XCTAssertGreaterThan(VoiceMeter.bars[0].height(at: settled.levels[0]), 5)

        meter.record(level: 15, bands: .init([0.55, 0.48, 0.38, 0.61, 0.34, 0.24, 0.15]), at: 1)
        let normal = meter.reading(at: 1.05)
        XCTAssertGreaterThan(normal.levels[3], settled.levels[3] + 0.35)
        XCTAssertLessThan(normal.levels[3], 0.78)

        meter.record(level: 22, bands: .init([0.85, 0.72, 0.74, 0.89, 0.67, 0.52, 0.38]), at: 2)
        let loud = meter.reading(at: 2.05)
        XCTAssertGreaterThan(loud.levels[3], normal.levels[3] + 0.2)

        meter.record(level: 2, bands: quiet, at: 3)
        let decay = meter.reading(at: 3.04)
        XCTAssertFalse(decay.voiced)
        XCTAssertGreaterThan(decay.levels[3], 0.2)
        XCTAssertLessThan(decay.levels[3], loud.levels[3] * 0.7)
        XCTAssertEqual(meter.reading(at: 3.17).levels, Array(repeating: 0, count: 7))
    }

    @MainActor func testSwappingStrongAndWeakAdjacentBandsSwapsCountsAndSizesAtTheSameVolume() throws {
        let first = launches(bands: .init([0, 0, 0.84, 0.39, 0, 0, 0]))
        let second = launches(bands: .init([0, 0, 0.39, 0.84, 0, 0, 0]))
        let left = VoiceMeter.bars[2].x
        let right = VoiceMeter.bars[3].x
        for (result, strong, weak) in [(first, left, right), (second, right, left)] {
            let strongLaunches = result.filter { $0.tip.x == strong }
            let weakLaunches = result.filter { $0.tip.x == weak }
            XCTAssertGreaterThan(weakLaunches.count, 0)
            XCTAssertGreaterThan(strongLaunches.count, 2 * weakLaunches.count)
            XCTAssertGreaterThan(try XCTUnwrap(strongLaunches.map(\.diameter).min()),
                                 try XCTUnwrap(weakLaunches.map(\.diameter).max()))
            XCTAssertEqual(strongLaunches.count + weakLaunches.count, result.count)
        }
    }

    @MainActor func testFlightRisesLinearlyAtItsOwnXThenBecomesOnlyAnEdgePendant() throws {
        for strength in [0.4, 0.85] {
            let meter = VoiceMeter()
            let stream = VoiceParticleStream(seed: 4)
            meter.record(level: 16, bands: .init([0, 0, 0, 0, strength, 0, 0]), at: -1)
            func tick(_ time: TimeInterval) -> VoiceParticleStream.Frame {
                stream.frame(at: time, reading: meter.reading(at: time), edge: -28)
            }
            let launch = try XCTUnwrap((0...150).lazy.map { Double($0) / 60 }.first { !tick($0).particles.isEmpty })
            let first = try XCTUnwrap(tick(launch).particles.first)
            meter.record(level: 0, bands: .zero, at: launch + 0.001)
            XCTAssertEqual(first.tip.x, VoiceMeter.bars[4].x)
            XCTAssertEqual(first.center.y + first.diameter / 2, first.tip.y, accuracy: 0.001)
            let radius = first.diameter / 2
            for fraction in [0.25, 0.5, 0.75, 0.999] {
                let frame = tick(launch + 0.392 * fraction)
                let bead = try XCTUnwrap(frame.particles.first)
                let endY = -28 + PanelContour.strokeWidth / 2 + radius
                XCTAssertEqual(frame.particles.count, 1)
                XCTAssertEqual(bead.center.x, first.tip.x)
                XCTAssertEqual(bead.center.y, first.center.y + (endY - first.center.y) * fraction, accuracy: 0.001)
                XCTAssertTrue(frame.pendants.isEmpty)
            }
            let contact = tick(launch + 0.393)
            let pendant = try XCTUnwrap(contact.pendants.first)
            XCTAssertEqual(pendant.x, first.tip.x)
            XCTAssertEqual(pendant.radius, radius, accuracy: 0.001)
            XCTAssertTrue(contact.particles.isEmpty)
            let wet = try XCTUnwrap(tick(launch + 0.445).pendants.first)
            XCTAssertGreaterThan(wet.shoulder, pendant.shoulder)
            XCTAssertTrue(tick(launch + 0.641).pendants.isEmpty)
            XCTAssertTrue(tick(launch + 1).particles.isEmpty)
        }
    }

    @MainActor func testSilenceAndRestartDoNotReuseQueuedEmissions() {
        let bands = BandSnapshot([0.85, 0.73, 0.56, 0.68, 0.48, 0.52, 0.38])
        let meter = VoiceMeter()
        let stream = VoiceParticleStream(seed: 4)
        meter.record(level: 22, bands: bands, at: -1)
        for tick in 0..<60 {
            let time = Double(tick) / 60
            _ = stream.frame(at: time, reading: meter.reading(at: time), edge: -28)
        }
        meter.record(level: 0, bands: bands, at: 1)
        let silence = stream.frame(at: 1.65, reading: meter.reading(at: 1.65), edge: -28)
        XCTAssertTrue(silence.particles.isEmpty)
        XCTAssertTrue(silence.pendants.isEmpty)

        let restarted = VoiceParticleStream(seed: 4)
        let empty = restarted.frame(at: 1.65, reading: VoiceMeter().reading(at: 1.65), edge: -28)
        XCTAssertTrue(empty.particles.isEmpty)
        XCTAssertTrue(empty.pendants.isEmpty)
    }

    @MainActor func testRefreshRateDoesNotSetLaunchCount() {
        let bands = BandSnapshot([0, 0.85, 0.73, 0, 0, 0, 0])
        let thirty = launches(bands: bands, fps: 30).count
        let sixty = launches(bands: bands, fps: 60).count
        XCTAssertLessThanOrEqual(abs(thirty - sixty), 2)
    }

    @MainActor private func launches(bands: BandSnapshot, fps: Int = 60) -> [VoiceParticleStream.Particle] {
        let meter = VoiceMeter()
        let stream = VoiceParticleStream(seed: 941)
        meter.record(level: 16, bands: bands, at: -1)
        return (0..<(6 * fps)).flatMap { tick in
            let time = Double(tick) / Double(fps)
            return stream.frame(at: time, reading: meter.reading(at: time), edge: -28).particles.filter {
                abs($0.center.y + $0.diameter / 2 - $0.tip.y) < 0.0001
            }
        }
    }
}
