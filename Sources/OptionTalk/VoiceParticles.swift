import SwiftUI

@MainActor final class VoiceMeter {
    struct Bar {
        let x: CGFloat
        let growth: CGFloat

        func height(at level: CGFloat) -> CGFloat { 4 + growth * level }
    }

    static let bars = [3, 7, 11, 15, 11, 7, 3].enumerated().map { index, growth in
        Bar(x: CGFloat(index - 3) * 8, growth: CGFloat(growth))
    }

    private struct Ramp {
        let start: TimeInterval
        let from: CGFloat
        let to: CGFloat

        func level(at time: TimeInterval) -> CGFloat {
            let duration = to > from ? 0.045 : 0.18
            let remaining = min(1, max(0, 1 - (time - start) / duration))
            return to + (from - to) * remaining * remaining * remaining
        }
    }

    private var ramps: [Ramp]
    private var lanes: [VoiceMeter] = []

    func record(bands: BandSnapshot, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if lanes.isEmpty { lanes = bands.levels.map { VoiceMeter(level: CGFloat($0), at: time) } }
        for (meter, value) in zip(lanes, bands.levels) { meter.record(level: CGFloat(value), at: time) }
    }

    func levels(at time: TimeInterval) -> [CGFloat] {
        lanes.isEmpty ? Array(repeating: level(at: time), count: 7) : lanes.map { $0.level(at: time) }
    }

    init(level: CGFloat, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        ramps = [Ramp(start: time, from: level, to: level)]
    }

    func record(level: CGFloat, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard level != ramps.last?.to else { return }
        let sample = self.level(at: time)
        ramps.append(Ramp(start: time, from: sample, to: level))
        let cutoff = time - VoiceParticleStream.lifetime
        if let retained = ramps.lastIndex(where: { $0.start <= cutoff }), retained > 0 {
            ramps.removeFirst(retained)
        }
    }

    func level(at time: TimeInterval) -> CGFloat {
        (ramps.last { $0.start <= time } ?? ramps[0]).level(at: time)
    }
}

@MainActor final class VoiceParticleStream {
    struct Particle {
        let center: CGPoint
        let diameter: CGFloat
        let opacity: Double
    }

    static let lifetime = 0.64
    private var start: TimeInterval?
    private var target: CGPoint?

    func aim(at target: CGPoint, time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.target = target
    }

    func pendants(at time: TimeInterval, meter: VoiceMeter) -> [Pendant] {
        guard let start else { return [] }
        return VoiceMeter.bars.enumerated().compactMap { lane, bar in
            let elapsed = time - start - Double(lane) * Self.lifetime / 7
            guard elapsed >= 0 else { return nil }
            let age = elapsed.truncatingRemainder(dividingBy: Self.lifetime)
            guard (meter.levels(at: time - age).max() ?? 0) > 0.01 else { return nil }
            guard age >= 0.392 else { return nil }
            let fraction = min(1, (age - 0.392) / 0.248)
            let absorbed = fraction * fraction * (3 - 2 * fraction)
            let wet = min(1, (age - 0.392) / 0.052)
            let wetted = wet * wet * (3 - 2 * wet)
            let radius = (1.18 + 0.47 * meter.levels(at: time - age)[lane]) * (1 - absorbed)
            let angle = 0.88 * wetted + 0.11 * absorbed
            return Pendant(lane: lane, x: bar.x, radius: radius,
                           centerDepth: radius * (1 - 0.12 * absorbed), neckAngle: angle,
                           shoulder: radius * (sin(angle) + 1.42 * wetted), wetted: wetted)
        }
    }

    func particles(at time: TimeInterval, meter: VoiceMeter) -> [Particle] {
        guard let target else { return [] }
        let first = start ?? time
        if start == nil { start = first }
        return VoiceMeter.bars.enumerated().compactMap { lane, bar in
            let elapsed = time - first - Double(lane) * Self.lifetime / 7
            guard elapsed >= 0 else { return nil }
            let age = elapsed.truncatingRemainder(dividingBy: Self.lifetime)
            guard (meter.levels(at: time - age).max() ?? 0) > 0.01 else { return nil }
            guard age < 0.392 else { return nil }
            let level = meter.levels(at: time - age)[lane]
            let radius = 1.18 + 0.47 * level
            let tip = -bar.height(at: level) / 2 - radius
            let carried = tip + (target.y + radius - tip) * age / 0.392
            let y = min(carried, -bar.height(at: meter.levels(at: time)[lane]) / 2 - radius)
            return Particle(center: CGPoint(x: bar.x, y: y), diameter: radius * 2, opacity: 1)
        }
    }

}

struct VoiceMeterCanvas: View {
    struct Absorption: Equatable {
        let point: CGPoint
        let start: Date
    }

    let meter: VoiceMeter?
    let stream: VoiceParticleStream?
    let barColor: Color
    let origin: CGPoint
    let absorptions: [Absorption]
    let scroll: RollingPreview.Scroll?
    let previewBottom: CGFloat?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let meter {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                let time = ProcessInfo.processInfo.systemUptime + tick.date.timeIntervalSinceNow
                drawing(levels: meter.levels(at: time), particles: stream?.particles(at: time, meter: meter) ?? [],
                        absorptionDate: stream == nil ? nil : tick.date)
            }
        } else {
            drawing(levels: Array(repeating: 0, count: 7), particles: [], absorptionDate: nil)
        }
    }

    private func drawing(levels: [CGFloat], particles: [VoiceParticleStream.Particle], absorptionDate: Date?) -> some View {
        let strength = contrast == .increased ? 0.72 : 1.0
        return Canvas { context, _ in
            var bars = Path()
            for (index, bar) in VoiceMeter.bars.enumerated() {
                let height = bar.height(at: levels[index])
                let rect = CGRect(x: origin.x + bar.x - 2, y: origin.y - height / 2, width: 4, height: height)
                bars.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            }
            context.fill(bars, with: .color(.white))

            func draw(at center: CGPoint, diameter: CGFloat, opacity: Double) {
                let radius = diameter / 2
                let rect = CGRect(x: origin.x + center.x - radius, y: origin.y + center.y - radius,
                                  width: diameter, height: diameter)
                context.fill(Path(ellipseIn: rect), with: .color(Color.white.opacity(opacity * strength)))
            }
            for particle in particles {
                draw(at: particle.center, diameter: particle.diameter, opacity: particle.opacity)
            }

        }
    }
}
