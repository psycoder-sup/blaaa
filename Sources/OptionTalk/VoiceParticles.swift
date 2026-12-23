import SwiftUI

@MainActor final class VoiceMeter {
    struct Bar {
        let x: CGFloat
        let growth: CGFloat

        func height(at level: CGFloat) -> CGFloat {
            let headroom = 1 - level
            let displayLevel = level * (1 + 2 * headroom * headroom)
            return 4 + growth * displayLevel
        }
    }

    static let bars = [7, 11, 14, 15, 14, 11, 7].enumerated().map { index, growth in
        Bar(x: CGFloat(index - 3) * 8, growth: CGFloat(growth))
    }

    struct Reading {
        let levels: [CGFloat]
        let energy: CGFloat
    }

    private struct Envelope {
        var start: TimeInterval = 0
        var from: CGFloat = 0
        var target: CGFloat = 0

        func value(at time: TimeInterval) -> CGFloat {
            let duration = target > from ? 0.036 : 0.16
            let remaining = 1 - min(1, max(0, (time - start) / duration))
            return target + (from - target) * remaining * remaining
        }

        mutating func record(_ level: CGFloat, at time: TimeInterval) {
            guard level != target, level == 0 || abs(level - target) >= 0.012 else { return }
            from = value(at: time)
            start = time
            target = level
        }
    }

    private var lanes = Array(repeating: Envelope(), count: bars.count)
    private var loudness = Envelope()
    private var voiced = false

    func record(level: Int, bands: BandSnapshot, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        voiced = level >= 6 || (voiced && level > 4)
        let volume = voiced ? Self.response(CGFloat(level) / CGFloat(AudioMeter.maximumLevel)) : 0
        loudness.record(volume, at: time)
        for (index, level) in bands.levels.enumerated() {
            lanes[index].record(voiced ? Self.response(CGFloat(level)) : 0, at: time)
        }
    }

    func reading(at time: TimeInterval) -> Reading {
        let volume = loudness.value(at: time)
        let levels = lanes.map { min(1, $0.value(at: time) * 0.83 + volume * 0.17) }
        return Reading(levels: levels, energy: voiced ? volume : 0)
    }

    private static func response(_ level: CGFloat) -> CGFloat {
        let strength = max(0, min(1, (level - 0.16) / 0.84))
        return strength * (1.28 - 0.28 * strength)
    }
}

@MainActor final class VoiceParticleStream {
    struct Particle {
        let tip: CGPoint
        let center: CGPoint
        let trailStart: CGPoint
        let trailControl: CGPoint
        let diameter: CGFloat
        let opacity: Double
        let inside: Bool
    }

    struct Frame {
        var particles: [Particle] = []
        var pendants: [Pendant] = []
    }

    private struct Flight {
        let start: TimeInterval
        let duration: TimeInterval
        let tip: CGPoint
        let entryX: CGFloat
        let radius: CGFloat
    }

    private static let crossing = 0.15
    private static let capacity = 24
    private var flights: [Flight] = []
    private var lastTick: TimeInterval?
    private var credit: Double = 0
    private var spoke = false
    private var previousLane: Int?
    private var randomState: UInt64

    init(seed: UInt64 = UInt64.random(in: UInt64.min...UInt64.max)) {
        randomState = seed
        flights.reserveCapacity(Self.capacity)
    }

    func frame(at time: TimeInterval, reading: VoiceMeter.Reading, edge: CGFloat, target: CGPoint) -> Frame {
        if lastTick.map({ time > $0 }) ?? true {
            let elapsed = lastTick.map { min(time - $0, 0.05) } ?? 0
            lastTick = time
            flights.removeAll { time >= $0.start + $0.duration + Self.crossing }
            emit(at: time, elapsed: elapsed, reading: reading, targetX: target.x)
        }

        var frame = Frame()
        for flight in flights {
            let age = time - flight.start
            guard age >= 0 else { continue }
            if age < flight.duration {
                let progress = age / flight.duration
                let end = CGPoint(x: flight.entryX, y: edge + PanelContour.strokeWidth / 2 + flight.radius)
                let launch = CGPoint(x: flight.tip.x, y: flight.tip.y - flight.radius)
                let control = CGPoint(x: launch.x, y: (launch.y + end.y) / 2)
                let first = mix(launch, control, progress)
                let second = mix(control, end, progress)
                frame.particles.append(Particle(tip: flight.tip, center: mix(first, second, progress),
                                                trailStart: flight.tip, trailControl: first,
                                                diameter: flight.radius * 2, opacity: 0.92, inside: false))
                continue
            }
            let fraction = (age - flight.duration) / Self.crossing
            guard fraction < 1 else { continue }
            let edgePoint = CGPoint(x: flight.entryX, y: edge + PanelContour.strokeWidth / 2)
            let glyph = CGPoint(x: target.x, y: min(target.y, edge - 2))
            let midpoint = CGPoint(x: edgePoint.x + (glyph.x - edgePoint.x) * 0.65, y: edge - 5)
            let first = mix(edgePoint, midpoint, fraction)
            let second = mix(midpoint, glyph, fraction)
            frame.particles.append(Particle(tip: flight.tip, center: mix(first, second, fraction),
                                            trailStart: edgePoint, trailControl: first,
                                            diameter: flight.radius * 1.45 * (1 - 0.5 * fraction),
                                            opacity: 0.72 * (1 - fraction), inside: true))
            let wet = min(1, (age - flight.duration) / 0.045)
            let wetted = wet * wet * (3 - 2 * wet)
            let radius = flight.radius * 0.82 * (1 - fraction * fraction * (3 - 2 * fraction))
            let angle = 0.88 * wetted
            let shoulder = radius * (sin(angle) + 1.42 * wetted)
            if !frame.pendants.contains(where: { abs($0.x - flight.entryX) < $0.shoulder + shoulder + 0.5 }) {
                frame.pendants.append(Pendant(x: flight.entryX, radius: radius, centerDepth: radius,
                                              neckAngle: angle, shoulder: shoulder, wetted: wetted))
            }
        }
        frame.pendants.sort { $0.x > $1.x }
        return frame
    }

    private func emit(at time: TimeInterval, elapsed: TimeInterval, reading: VoiceMeter.Reading, targetX: CGFloat) {
        let energy = reading.energy
        guard energy >= 0.07 else {
            credit = 0
            spoke = false
            return
        }

        credit += elapsed * (3 + 53 * energy * energy)
        if !spoke { credit = max(credit, 1 + energy) }
        spoke = true
        let count = min(Int(credit), Self.capacity - flights.count)
        credit.formTruncatingRemainder(dividingBy: 1)
        guard count > 0 else { return }

        let levels = reading.levels
        for _ in 0..<count {
            let weights = levels.indices.map { index in
                let neighbor = max(levels[max(0, index - 1)], levels[min(levels.count - 1, index + 1)])
                let activity = 0.72 * levels[index] + 0.28 * neighbor
                return activity * activity * (previousLane == index ? 0.08 : 1)
            }
            var draw = nextUnit() * weights.reduce(0, +)
            let lane = weights.firstIndex { weight in
                draw -= weight
                return draw < 0
            } ?? levels.index(before: levels.endIndex)
            previousLane = lane
            let bar = VoiceMeter.bars[lane]
            let radius = 0.89 + 1.13 * energy + 0.28 * levels[lane] + 0.18 * nextUnit()
            let tip = CGPoint(x: bar.x, y: -bar.height(at: levels[lane]) / 2)
            let entryX = bar.x * 0.84 + min(17, max(-17, targetX * 0.23)) * 0.32 + (nextUnit() - 0.5) * 7
            flights.append(Flight(start: time, duration: 0.21 + 0.09 * nextUnit(),
                                  tip: tip, entryX: entryX, radius: radius))
        }
    }

    private func nextUnit() -> Double {
        randomState = randomState &* 6364136223846793005 &+ 1442695040888963407
        return Double(randomState >> 40) / 16_777_216
    }

    private func mix(_ from: CGPoint, _ to: CGPoint, _ fraction: CGFloat) -> CGPoint {
        CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction)
    }
}

struct VoiceMeterCanvas: View {
    let meter: VoiceMeter?
    let stream: VoiceParticleStream?
    let origin: CGPoint
    let target: CGPoint?
    let scroll: RollingPreview.Scroll?
    let panelRect: CGRect?

    var body: some View {
        if let meter {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                let time = ProcessInfo.processInfo.systemUptime + tick.date.timeIntervalSinceNow
                let reading = meter.reading(at: time)
                drawing(levels: reading.levels, frame: particles(at: time, date: tick.date, reading: reading))
            }
        } else {
            drawing(levels: Array(repeating: 0, count: VoiceMeter.bars.count), frame: .init())
        }
    }

    private func particles(at time: TimeInterval, date: Date, reading: VoiceMeter.Reading) -> VoiceParticleStream.Frame {
        guard let stream, let target, let panelRect else { return .init() }
        let glyph = CGPoint(x: target.x, y: target.y + (scroll?.offset(at: date) ?? 0))
        return stream.frame(at: time, reading: reading, edge: panelRect.maxY - origin.y, target: glyph)
    }

    private func drawing(levels: [CGFloat], frame: VoiceParticleStream.Frame) -> some View {
        let contour = PanelContour()
        return Canvas { context, size in
            var caps = Path()
            for (bar, level) in zip(VoiceMeter.bars, levels) {
                let height = bar.height(at: level)
                let rect = CGRect(x: origin.x + bar.x - 2, y: origin.y - height / 2, width: 4, height: height)
                caps.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            }
            context.fill(caps, with: .color(.white.opacity(0.92)))
            guard let panelRect else { return }

            let outline = contour.path(in: panelRect)
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addPath(outline)
            var below = context
            below.clip(to: outside, style: FillStyle(eoFill: true))
            var inside = context
            inside.clip(to: outline)
            func absolute(_ point: CGPoint) -> CGPoint {
                CGPoint(x: origin.x + point.x, y: origin.y + point.y)
            }
            for bead in frame.particles {
                let layer = bead.inside ? inside : below
                let center = absolute(bead.center)
                let r = bead.diameter / 2
                var trail = Path()
                trail.move(to: absolute(bead.trailStart))
                trail.addQuadCurve(to: center, control: absolute(bead.trailControl))
                layer.stroke(trail, with: .color(.white.opacity(bead.opacity * 0.27)),
                             style: StrokeStyle(lineWidth: r * 0.62, lineCap: .round))
                let oval = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
                layer.fill(Path(ellipseIn: oval), with: .color(.white.opacity(bead.opacity)))
            }

            let pendants = frame.pendants
            let line = Color.white.opacity(0.28)
            let stroke = PanelContour.strokeWidth
            guard !pendants.isEmpty else {
                context.stroke(outline, with: .color(line), lineWidth: stroke)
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
            frame.stroke(outline, with: .color(line), lineWidth: stroke)

            var fluid = Path()
            fluid.move(to: CGPoint(x: left, y: top))
            fluid.addLine(to: CGPoint(x: right, y: top))
            fluid.addLine(to: CGPoint(x: right, y: bottom))
            for pendant in pendants {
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
