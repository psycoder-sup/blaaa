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
            let carried = tip + (target.y + PanelContour.strokeWidth / 2 + radius - tip) * age / 0.392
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
    let panelRect: CGRect?

    var body: some View {
        if let meter {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                let time = ProcessInfo.processInfo.systemUptime + tick.date.timeIntervalSinceNow
                drawing(levels: meter.levels(at: time), beads: stream?.particles(at: time, meter: meter) ?? [],
                        pendants: stream?.pendants(at: time, meter: meter) ?? [])
            }
        } else {
            drawing(levels: Array(repeating: 0, count: 7), beads: [], pendants: [])
        }
    }

    private func drawing(levels: [CGFloat], beads: [VoiceParticleStream.Particle], pendants: [Pendant]) -> some View {
        let bars = VoiceMeter.bars
        let contour = PanelContour()
        return Canvas { context, size in
            var caps = Path()
            for (bar, level) in zip(bars, levels) {
                let height = bar.height(at: level)
                let rect = CGRect(x: origin.x + bar.x - 2, y: origin.y - height / 2, width: 4, height: height)
                caps.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            }
            context.fill(caps, with: .color(.white.opacity(0.92)))
            guard let panelRect else { return }

            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addPath(contour.path(in: panelRect))
            var below = context
            below.clip(to: outside, style: FillStyle(eoFill: true))
            for bead in beads {
                let x = origin.x + bead.center.x
                let y = origin.y + bead.center.y
                let r = bead.diameter / 2
                let oval = CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
                below.fill(Path(ellipseIn: oval), with: .color(.white.opacity(0.92)))
            }

            let line = Color.white.opacity(0.28)
            let stroke = PanelContour.strokeWidth
            guard !pendants.isEmpty else {
                context.stroke(contour.path(in: panelRect), with: .color(line), lineWidth: stroke)
                return
            }

            // This portion of the lower rim is replaced by one filled silhouette.
            let left = panelRect.midX - 31, right = panelRect.midX + 31
            let top = panelRect.maxY - stroke / 2
            let bottom = panelRect.maxY + stroke / 2
            var remainder = Path(CGRect(origin: .zero, size: size))
            remainder.addRect(CGRect(x: left, y: top - 1, width: right - left, height: stroke + 2))
            var frame = context
            frame.clip(to: remainder, style: FillStyle(eoFill: true))
            frame.stroke(contour.path(in: panelRect), with: .color(line), lineWidth: stroke)

            var fluid = Path()
            fluid.move(to: CGPoint(x: left, y: top))
            fluid.addLine(to: CGPoint(x: right, y: top))
            fluid.addLine(to: CGPoint(x: right, y: bottom))
            for pendant in pendants.sorted(by: { $0.x > $1.x }) {
                pendant.appendUnderside(to: &fluid, at: origin.x + pendant.x, baseline: bottom)
            }
            fluid.addLine(to: CGPoint(x: left, y: bottom))
            fluid.closeSubpath()
            context.fill(fluid, with: .color(line))

            // The color falloff is painted inside the silhouette, with no separate stroke across the neck.
            for pendant in pendants {
                let center = CGPoint(x: origin.x + pendant.x, y: bottom + pendant.centerDepth)
                let inner = 0.91 * pendant.radius
                let outer = pendant.radius * (1.055 + 1.05 * pendant.wetted)
                let paint = Gradient(stops: [
                    .init(color: .white.opacity(0.89), location: 0),
                    .init(color: .white.opacity(0.54), location: 0.47),
                    .init(color: .white.opacity(0), location: 1)
                ])
                context.fill(fluid, with: .radialGradient(paint, center: center, startRadius: inner, endRadius: outer))
            }
        }
    }
}
