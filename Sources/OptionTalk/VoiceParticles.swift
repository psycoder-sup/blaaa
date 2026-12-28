import SwiftUI

@MainActor final class VoiceMeter {
    struct Bar {
        let x: CGFloat
        let growth: CGFloat

        func height(at level: CGFloat) -> CGFloat {
            let displayLevel = level * (1.45 - 0.45 * level)
            return 4 + growth * displayLevel
        }
    }

    static let bars = [7, 11, 14, 15, 14, 11, 7].enumerated().map { index, growth in
        Bar(x: CGFloat(index - 3) * 8, growth: CGFloat(growth))
    }

    struct Reading {
        let levels: [CGFloat]
        let voiced: Bool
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

    private static let sensitivity: [CGFloat] = [0.52, 0.73, 0.90, 1, 0.90, 0.73, 0.52]
    private static let bandGains: [CGFloat] = [0.58, 0.65, 0.90, 1.65, 1.72, 2.20, 2.50]
    private var lanes = Array(repeating: Envelope(), count: bars.count)
    private var loudness = Envelope()
    private var voiced = false

    func record(level: Int, bands: BandSnapshot, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let bandLevels = bands.levels
        voiced = (level >= 6 || (voiced && level > 4)) && bandLevels.contains { $0 >= 0.10 }
        let volume = voiced ? Self.response(CGFloat(level) / CGFloat(AudioMeter.maximumLevel)) : 0
        loudness.record(volume, at: time)
        for (index, level) in bandLevels.enumerated() {
            let strength = max(0, min(1, (CGFloat(level) - 0.06) / 0.94))
            let weighted = strength * Self.bandGains[index]
            let activity = weighted / (1 - strength + weighted)
            lanes[index].record(voiced ? activity : 0, at: time)
        }
    }

    func reading(at time: TimeInterval) -> Reading {
        let volume = loudness.value(at: time)
        let levels = lanes.enumerated().map { index, lane in
            let band = lane.value(at: time)
            return Self.sensitivity[index] * (volume * (0.62 + 0.38 * band) + (1 - volume) * 0.28 * band)
        }
        return Reading(levels: levels, voiced: voiced)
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
        let diameter: CGFloat
    }

    struct Frame {
        var particles: [Particle] = []
        var pendants: [Pendant] = []
    }

    private struct Flight {
        let start: TimeInterval
        let lane: Int
        let tip: CGPoint
        let radius: CGFloat
    }

    private struct Lane {
        var credit: Double = 0
        var threshold: Double?
        var lastActive: TimeInterval?
        var lastLaunch: TimeInterval?
    }

    static let riseDuration = 0.392
    static let absorptionDuration = 0.248
    private static let wettingDuration = 0.052
    private static let lifetime = riseDuration + absorptionDuration
    private var flights: [Flight] = []
    private var lanes = Array(repeating: Lane(), count: VoiceMeter.bars.count)
    private var lastTick: TimeInterval?
    private var randomState: UInt64

    init(seed: UInt64 = UInt64.random(in: UInt64.min...UInt64.max)) {
        randomState = seed
        flights.reserveCapacity(35)
    }

    func frame(at time: TimeInterval, reading: VoiceMeter.Reading, edge: CGFloat) -> Frame {
        if lastTick.map({ time > $0 }) ?? true {
            let elapsed = lastTick.map { min(time - $0, 0.05) } ?? 0
            lastTick = time
            flights.removeAll { time >= $0.start + Self.lifetime }
            emit(at: time, elapsed: elapsed, reading: reading)
        }

        var frame = Frame()
        var largestContacts = [Int: Pendant](minimumCapacity: lanes.count)
        for flight in flights {
            let age = time - flight.start
            guard age >= 0 else { continue }
            if age < Self.riseDuration {
                let launchY = flight.tip.y - flight.radius
                let contactY = edge + PanelContour.strokeWidth / 2 + flight.radius
                let y = launchY + (contactY - launchY) * age / Self.riseDuration
                frame.particles.append(Particle(tip: flight.tip, center: CGPoint(x: flight.tip.x, y: y),
                                                diameter: flight.radius * 2))
                continue
            }
            let fraction = (age - Self.riseDuration) / Self.absorptionDuration
            guard fraction < 1 else { continue }
            let absorbed = fraction * fraction * (3 - 2 * fraction)
            let wet = min(1, (age - Self.riseDuration) / Self.wettingDuration)
            let wetted = wet * wet * (3 - 2 * wet)
            let radius = flight.radius * (1 - absorbed)
            let angle = 0.88 * wetted + 0.11 * absorbed
            let shoulder = min(3.75, radius * (sin(angle) + 1.42 * wetted))
            let pendant = Pendant(x: flight.tip.x, radius: radius, centerDepth: radius * (1 - 0.12 * absorbed),
                                  neckAngle: angle, shoulder: shoulder, wetted: wetted)
            if radius > (largestContacts[flight.lane]?.radius ?? 0) {
                largestContacts[flight.lane] = pendant
            }
        }
        frame.pendants = largestContacts.values.sorted { $0.x > $1.x }
        return frame
    }

    private func emit(at time: TimeInterval, elapsed: TimeInterval, reading: VoiceMeter.Reading) {
        for index in lanes.indices {
            let activity = reading.levels[index]
            var lane = lanes[index]
            if let lastActive = lane.lastActive, time - lastActive >= 0.20 {
                lane = Lane()
            }
            guard reading.voiced, activity > 0.045 else {
                lanes[index] = lane
                continue
            }
            let threshold = lane.threshold ?? (0.82 + 0.36 * nextUnit())
            if lane.threshold == nil {
                lane.credit = 0.50 + 0.38 * activity
            }
            lane.lastActive = time
            lane.threshold = threshold
            lane.credit += elapsed * (0.30 + 9.0 * activity * sqrt(activity))
            if let lastLaunch = lane.lastLaunch, time - lastLaunch < 0.15 {
                lane.credit = min(lane.credit, threshold)
            } else if lane.credit >= threshold {
                lane.lastLaunch = time
                lane.credit -= threshold
                lane.threshold = 0.82 + 0.36 * nextUnit()
                let bar = VoiceMeter.bars[index]
                let tip = CGPoint(x: bar.x, y: -bar.height(at: reading.levels[index]) / 2)
                flights.append(Flight(start: time, lane: index, tip: tip, radius: 1.34 + 0.78 * activity))
            }
            lanes[index] = lane
        }
    }

    private func nextUnit() -> Double {
        randomState = randomState &* 6364136223846793005 &+ 1442695040888963407
        return Double(randomState >> 40) / 16_777_216
    }
}

struct VoiceMeterCanvas: View {
    let meter: VoiceMeter?
    let stream: VoiceParticleStream?
    let origin: CGPoint
    let panelRect: CGRect?

    var body: some View {
        if let meter {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                let time = ProcessInfo.processInfo.systemUptime + tick.date.timeIntervalSinceNow
                let reading = meter.reading(at: time)
                drawing(levels: reading.levels, frame: particles(at: time, reading: reading))
            }
        } else {
            drawing(levels: Array(repeating: 0, count: VoiceMeter.bars.count), frame: .init())
        }
    }

    private func particles(at time: TimeInterval, reading: VoiceMeter.Reading) -> VoiceParticleStream.Frame {
        guard let stream, let panelRect else { return .init() }
        return stream.frame(at: time, reading: reading, edge: panelRect.maxY - origin.y)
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
            for bead in frame.particles {
                let center = CGPoint(x: origin.x + bead.center.x, y: origin.y + bead.center.y)
                let r = bead.diameter / 2
                var trail = Path()
                trail.move(to: CGPoint(x: center.x, y: origin.y + bead.tip.y))
                trail.addLine(to: center)
                below.stroke(trail, with: .color(.white.opacity(0.20)),
                             style: StrokeStyle(lineWidth: r * 0.62, lineCap: .round))
                let oval = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
                below.fill(Path(ellipseIn: oval), with: .color(.white.opacity(0.92)))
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
