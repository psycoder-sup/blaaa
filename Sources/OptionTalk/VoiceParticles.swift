import SwiftUI

@MainActor final class VoiceParticleStream {
    struct Tip {
        let center: CGPoint
        let growth: CGFloat
    }

    struct Particle {
        let center: CGPoint
        let diameter: CGFloat
        let opacity: Double
    }

    private struct Aim {
        let from: CGPoint
        let to: CGPoint
        let start: TimeInterval
        let duration: TimeInterval
        let fadesAtTurn: Bool

        func at(_ time: TimeInterval) -> (point: CGPoint, opacity: Double) {
            let progress = min(1, max(0, (time - start) / duration))
            let fraction = progress * progress * (3 - 2 * progress)
            let point = CGPoint(x: from.x + (to.x - from.x) * fraction,
                                y: from.y + (to.y - from.y) * fraction)
            let opacity = fadesAtTurn ? 1 - 0.9 * sin(.pi * progress) : 1
            return (point, opacity)
        }
    }

    private static let interval = 0.045
    private static let lifetime = 0.64
    private let start: TimeInterval
    private var envelope: [(time: TimeInterval, level: CGFloat)]
    private var aim: Aim?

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

    func aim(at target: CGPoint, time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard aim?.to != target else { return }
        let previous = aim?.at(time).point ?? target
        let distance = hypot(target.x - previous.x, target.y - previous.y)
        aim = Aim(from: previous, to: target, start: time,
                  duration: min(0.18, 0.06 + distance / 650), fadesAtTurn: distance > 40)
    }

    func particles(at time: TimeInterval, tips: [Tip]) -> [Particle] {
        guard let aim, !tips.isEmpty, time >= start else { return [] }
        let (target, turnOpacity) = aim.at(time)
        let latest = Int((time - start) / Self.interval)
        let earliest = max(0, latest - Int(Self.lifetime / Self.interval))
        return (earliest...latest).compactMap { index in
            let emitted = start + Double(index) * Self.interval
            let age = (time - emitted) / Self.lifetime
            guard age >= 0, age < 1 else { return nil }
            // Each particle carries the level heard at its own emission time.
            let level = envelope.last { $0.time <= emitted }?.level ?? 0
            let dot = tips[index % tips.count]
            let tip = CGPoint(x: dot.center.x, y: dot.center.y - (4 + dot.growth * level) / 2)
            let reach = age + 0.92 * age * (1 - age)
            let center = CGPoint(x: tip.x + (target.x - tip.x) * reach,
                                 y: tip.y + (target.y - tip.y) * age)
            let edgeOpacity = min(1, age * 18, (1 - age) * 6.5)
            let bendOpacity = 1 - (1 - turnOpacity) * age * age
            let diameter = (1.85 + level * 1.3) * (1 - 0.30 * age)
            return Particle(center: center, diameter: diameter, opacity: (0.62 + 0.32 * level) * edgeOpacity * bendOpacity)
        }
    }
}

struct VoiceParticleCanvas: View {
    struct Absorption: Equatable {
        let point: CGPoint
        let start: Date
    }

    let stream: VoiceParticleStream
    let tips: [VoiceParticleStream.Tip]
    let origin: CGPoint
    let absorptions: [Absorption]
    let scroll: RollingPreview.Scroll?
    let previewBottom: CGFloat?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let blue = colorScheme == .dark ? Color(red: 0.65, green: 0.87, blue: 1) :
            Color(red: 0.12, green: 0.39, blue: 0.69)
        let strength = contrast == .increased ? 0.72 : 1.0
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
            let time = ProcessInfo.processInfo.systemUptime + tick.date.timeIntervalSinceNow
            let particles = stream.particles(at: time, tips: tips)
            Canvas { context, _ in
                func draw(at center: CGPoint, diameter: CGFloat, opacity: Double) {
                    let radius = diameter / 2
                    let rect = CGRect(x: origin.x + center.x - radius, y: origin.y + center.y - radius,
                                      width: diameter, height: diameter)
                    context.fill(Path(ellipseIn: rect), with: .color(blue.opacity(opacity * strength)))
                }
                for particle in particles {
                    draw(at: particle.center, diameter: particle.diameter, opacity: particle.opacity)
                }
                if let previewBottom {
                    let shift = scroll?.offset(at: tick.date) ?? 0
                    for absorption in absorptions {
                        let age = tick.date.timeIntervalSince(absorption.start) / 0.14
                        guard (0..<1).contains(age) else { continue }
                        let y = absorption.point.y + shift + 1 + 4 * (1 - age)
                        guard y < previewBottom else { continue }
                        draw(at: CGPoint(x: absorption.point.x, y: y),
                             diameter: 2.3 - age, opacity: 0.55 * sin(.pi * age))
                    }
                }
            }
        }
    }
}
