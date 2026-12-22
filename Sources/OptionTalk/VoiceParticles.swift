import SwiftUI

struct VoiceParticleTips: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

@MainActor final class VoiceParticleStream {
    struct Particle {
        let center: CGPoint
        let diameter: CGFloat
        let opacity: Double
    }

    private static let interval = 0.045
    private static let lifetime = 0.64
    private let start: TimeInterval
    private var envelope: [(time: TimeInterval, level: CGFloat)]

    init(level: CGFloat, at start: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.start = start
        envelope = [(start, level)]
    }

    func record(level: CGFloat, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        envelope.append((time, level))
        let cutoff = time - Self.lifetime
        if let retained = envelope.lastIndex(where: { $0.time <= cutoff }), retained > 0 {
            envelope.removeFirst(retained)
        }
    }

    func particles(at time: TimeInterval, tips: [CGPoint], target: CGPoint) -> [Particle] {
        guard !tips.isEmpty, time >= start else { return [] }
        let latest = Int((time - start) / Self.interval)
        let earliest = max(0, latest - Int(Self.lifetime / Self.interval))
        return (earliest...latest).compactMap { index in
            let emitted = start + Double(index) * Self.interval
            let age = (time - emitted) / Self.lifetime
            guard age >= 0, age < 1 else { return nil }
            // Each particle carries the level heard at its own emission time.
            let level = envelope.last { $0.time <= emitted }?.level ?? 0
            let lane = index % tips.count
            let tip = tips[lane]
            let endX = target.x + (tip.x - target.x) * 0.23
            let center = CGPoint(x: tip.x + (endX - tip.x) * age,
                                 y: tip.y + (target.y - tip.y) * age)
            let edgeOpacity = min(1, age * 18, (1 - age) * 3.8)
            let diameter = (1.85 + level * 1.3) * (1 - 0.30 * age)
            return Particle(center: center, diameter: diameter, opacity: (0.62 + 0.32 * level) * edgeOpacity)
        }
    }
}

struct VoiceParticleCanvas: View {
    let stream: VoiceParticleStream
    let tips: [CGPoint]
    let target: CGPoint
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let blue = colorScheme == .dark ? Color(red: 0.65, green: 0.87, blue: 1) :
            Color(red: 0.12, green: 0.39, blue: 0.69)
        let strength = contrast == .increased ? 0.72 : 1.0
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
            let time = ProcessInfo.processInfo.systemUptime + tick.date.timeIntervalSinceNow
            let particles = stream.particles(at: time, tips: tips, target: target)
            Canvas { context, _ in
                for particle in particles {
                    let radius = particle.diameter / 2
                    let rect = CGRect(x: particle.center.x - radius, y: particle.center.y - radius,
                                      width: particle.diameter, height: particle.diameter)
                    context.fill(Path(ellipseIn: rect), with: .color(blue.opacity(particle.opacity * strength)))
                }
            }
        }
    }
}
