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
        XCTAssertEqual(decay.energy, 0)
        XCTAssertGreaterThan(decay.levels[3], 0.2)
        XCTAssertLessThan(decay.levels[3], loud.levels[3] * 0.7)
        XCTAssertEqual(meter.reading(at: 3.17).levels, Array(repeating: 0, count: 7))
    }

    @MainActor func testLoudSpeechProducesLargerDenserFlightsWithoutASweep() throws {
        let soft = run(level: 8, bands: .init([0.34, 0.31, 0.26, 0.31, 0.25, 0.22, 0.20]))
        let normal = run(level: 15, bands: .init([0.54, 0.59, 0.43, 0.63, 0.42, 0.39, 0.33]))
        let loud = run(level: 23, bands: .init([0.78, 0.85, 0.73, 0.88, 0.65, 0.62, 0.54]))
        XCTAssertGreaterThan(soft.diameters.count, 0)
        XCTAssertGreaterThan(normal.diameters.count, 2 * soft.diameters.count)
        XCTAssertGreaterThan(loud.diameters.count, 2 * normal.diameters.count)
        XCTAssertGreaterThan(try XCTUnwrap(normal.diameters.min()), try XCTUnwrap(soft.diameters.max()))
        XCTAssertGreaterThan(try XCTUnwrap(loud.diameters.min()), try XCTUnwrap(normal.diameters.max()))
        XCTAssertGreaterThan(loud.maxSimultaneous, normal.maxSimultaneous)
        XCTAssertGreaterThanOrEqual(loud.maxSimultaneous, 8)
        XCTAssertLessThanOrEqual(loud.maxSimultaneous, 24)
        let moves = zip(loud.starts, loud.starts.dropFirst()).map { $1 - $0 }
        XCTAssertGreaterThan(Set(loud.starts).count, 5)
        XCTAssertGreaterThan(moves.filter { $0 > 0 }.count, moves.count / 3)
        XCTAssertGreaterThan(moves.filter { $0 < 0 }.count, moves.count / 3)
        XCTAssertFalse(moves.indices.dropLast(4).contains { index in
            moves[index..<(index + 5)].allSatisfy { $0 == 8 }
        })
    }

    @MainActor func testChangingBandsMoveLaunchesToTheActiveTips() {
        let bass = run(level: 16, bands: .init([0.76, 0.63, 0.30, 0.15, 0.11, 0.08, 0.07]))
        let treble = run(level: 16, bands: .init([0.07, 0.08, 0.11, 0.15, 0.30, 0.63, 0.76]))
        XCTAssertGreaterThan(bass.starts.filter { $0 < 0 }.count, bass.starts.count * 3 / 4)
        XCTAssertGreaterThan(treble.starts.filter { $0 > 0 }.count, treble.starts.count * 3 / 4)
    }

    @MainActor func testShortPulseStartsAtTipsContinuesToTheGlyphAndExpiresAtCutoff() throws {
        let meter = VoiceMeter()
        let stream = VoiceParticleStream(seed: 4)
        let target = CGPoint(x: 45, y: -44)
        func tick(_ time: TimeInterval, target: CGPoint) -> VoiceParticleStream.Frame {
            stream.frame(at: time, reading: meter.reading(at: time), edge: -28, target: target)
        }
        for index in 0..<20 {
            let time = Double(index) / 60
            meter.record(level: 3, bands: .init([0.31, 0.13, 0.10, 0, 0, 0, 0]), at: time)
            XCTAssertTrue(tick(time, target: target).particles.isEmpty)
        }

        meter.record(level: 23, bands: .init([0.7, 0.8, 0.65, 0.88, 0.7, 0.5, 0.35]), at: 1)
        let pulse = tick(1.017, target: target)
        let first = try XCTUnwrap(pulse.particles.first)
        let index = try XCTUnwrap(VoiceMeter.bars.firstIndex { $0.x == first.tip.x })
        let bar = VoiceMeter.bars[index]
        XCTAssertEqual(first.tip.y, -bar.height(at: meter.reading(at: 1.017).levels[index]) / 2, accuracy: 0.001)
        XCTAssertEqual(first.trailStart, first.tip)
        XCTAssertEqual(first.center.y + first.diameter / 2, first.tip.y, accuracy: 0.001)
        XCTAssertEqual(tick(1.017, target: target).particles.count, pulse.particles.count)

        meter.record(level: 2, bands: .zero, at: 1.064)
        let flightSizes = (65...99).map { tick(1 + Double($0) / 1000, target: target).particles.count }
        XCTAssertTrue(flightSizes.allSatisfy { $0 == pulse.particles.count }, "Cutoff does not add launches")
        let shifted = CGPoint(x: -45, y: -37)
        var reachedInside = false
        for time in stride(from: 1.22, through: 1.47, by: 0.01) {
            let before = tick(time, target: target)
            let after = tick(time, target: shifted)
            for (original, moved) in zip(before.particles, after.particles) where original.inside {
                XCTAssertGreaterThan(original.center.x, moved.center.x)
                XCTAssertLessThan(original.center.y, moved.center.y)
                XCTAssertLessThanOrEqual(abs(moved.trailStart.x), 30)
                reachedInside = true
            }
        }
        XCTAssertTrue(reachedInside)
        XCTAssertTrue(tick(1.52, target: target).particles.isEmpty)
        XCTAssertTrue(tick(1.52, target: target).pendants.isEmpty)
        let restarted = VoiceParticleStream(seed: 4)
        XCTAssertTrue(restarted.frame(at: 1.1, reading: VoiceMeter().reading(at: 1.1),
                                      edge: -28, target: target).particles.isEmpty)
    }

    @MainActor func testRefreshRateDoesNotSetLaunchCount() {
        let bands = BandSnapshot([0.78, 0.85, 0.73, 0.88, 0.65, 0.62, 0.54])
        let thirty = run(level: 23, bands: bands, fps: 30)
        let sixty = run(level: 23, bands: bands, fps: 60)
        XCTAssertLessThanOrEqual(abs(thirty.starts.count - sixty.starts.count), 2)
    }

    @MainActor private func run(level: Int, bands: BandSnapshot, fps: Int = 60) -> (starts: [CGFloat], diameters: [CGFloat], maxSimultaneous: Int) {
        let meter = VoiceMeter()
        let stream = VoiceParticleStream(seed: 941)
        meter.record(level: level, bands: bands, at: -1)
        var starts: [CGFloat] = []
        var diameters: [CGFloat] = []
        var maxSimultaneous = 0
        for tick in 0..<(3 * fps) {
            let time = Double(tick) / Double(fps)
            let frame = stream.frame(at: time, reading: meter.reading(at: time),
                                     edge: -28, target: CGPoint(x: 35, y: -45))
            maxSimultaneous = max(maxSimultaneous, frame.particles.count)
            for particle in frame.particles where !particle.inside &&
                abs(particle.center.y + particle.diameter / 2 - particle.tip.y) < 0.0001 {
                starts.append(particle.tip.x)
                diameters.append(particle.diameter)
            }
        }
        return (starts, diameters, maxSimultaneous)
    }
}
