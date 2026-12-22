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

    static let lifetime = 0.64
    private var start: TimeInterval?
    private var aim: Aim?

    func aim(at target: CGPoint, time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard aim?.to != target else { return }
        let previous = start == nil ? target : aim?.at(time).point ?? target
        let distance = hypot(target.x - previous.x, target.y - previous.y)
        aim = Aim(from: previous, to: target, start: time,
                  duration: min(0.18, 0.06 + distance / 650), fadesAtTurn: distance > 40)
    }

    func particles(at time: TimeInterval, meter: VoiceMeter) -> [Particle] {
        guard let aim else { return [] }
        let firstFrame = start ?? time
        if start == nil { start = firstFrame }
        let (target, turnOpacity) = aim.at(time)
        let stagger = Self.lifetime / Double(VoiceMeter.bars.count)
        return VoiceMeter.bars.enumerated().compactMap { index, bar in
            let laneStart = firstFrame + Double(index) * stagger
            let elapsed = time - laneStart
            guard elapsed >= 0 else { return nil }
            let flight = elapsed.truncatingRemainder(dividingBy: Self.lifetime)
            let age = flight / Self.lifetime
            let level = meter.level(at: time - flight)
            let tip = CGPoint(x: bar.x, y: -bar.height(at: level) / 2)
            let travel = min(1, age / 0.86)
            let reach = travel * travel * (3 - 2 * travel)
            let center = CGPoint(x: tip.x + (target.x - tip.x) * reach,
                                 y: tip.y + (target.y - tip.y) * travel)
            let edgeOpacity = min(1, age * 27, (1 - age) * 6.5)
            let bendOpacity = 1 - (1 - turnOpacity) * age * age
            let diameter = (1.85 + level * 1.3) * (1 - 0.30 * age)
            return Particle(center: center, diameter: diameter, opacity: (0.62 + 0.32 * level) * edgeOpacity * bendOpacity)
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
                drawing(level: meter.level(at: time), particles: stream?.particles(at: time, meter: meter) ?? [],
                        absorptionDate: stream == nil ? nil : tick.date)
            }
        } else {
            drawing(level: 0, particles: [], absorptionDate: nil)
        }
    }

    private func drawing(level: CGFloat, particles: [VoiceParticleStream.Particle], absorptionDate: Date?) -> some View {
        let blue = colorScheme == .dark ? Color(red: 0.65, green: 0.87, blue: 1) :
            Color(red: 0.12, green: 0.39, blue: 0.69)
        let strength = contrast == .increased ? 0.72 : 1.0
        return Canvas { context, _ in
            var bars = Path()
            for bar in VoiceMeter.bars {
                let height = bar.height(at: level)
                let rect = CGRect(x: origin.x + bar.x - 2, y: origin.y - height / 2, width: 4, height: height)
                bars.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            }
            context.fill(bars, with: .color(barColor))

            func draw(at center: CGPoint, diameter: CGFloat, opacity: Double) {
                let radius = diameter / 2
                let rect = CGRect(x: origin.x + center.x - radius, y: origin.y + center.y - radius,
                                  width: diameter, height: diameter)
                context.fill(Path(ellipseIn: rect), with: .color(blue.opacity(opacity * strength)))
            }
            for particle in particles {
                draw(at: particle.center, diameter: particle.diameter, opacity: particle.opacity)
            }
            if let previewBottom, let date = absorptionDate {
                let shift = scroll?.offset(at: date) ?? 0
                for absorption in absorptions {
                    let age = date.timeIntervalSince(absorption.start) / 0.14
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
