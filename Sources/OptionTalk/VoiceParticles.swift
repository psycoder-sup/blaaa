import SwiftUI

struct VoiceParticleAnchors: PreferenceKey {
    struct Value {
        var tips: [Int: Anchor<CGRect>] = [:]
        var lines: [Int: Anchor<CGRect>] = [:]
    }

    static var defaultValue: Value { Value() }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.tips.merge(next.tips) { _, latest in latest }
        value.lines.merge(next.lines) { _, latest in latest }
    }
}

struct VoiceParticleFlight {
    struct Target: Equatable {
        let line: Int
        let point: CGPoint
    }

    struct Sample {
        let point: CGPoint
        let diameter: CGFloat
        let opacity: Double
        let blue: Bool
        let glintOpacity: Double
    }

    private struct Mote {
        let origin: CGPoint
        let target: Target
        let birth: TimeInterval
        let duration: TimeInterval
        let variant: Int
        var retired: TimeInterval?
    }

    static let capacity = 8
    private static let retireDuration = 0.09
    private var motes: [Mote] = []
    private var nextEmission: TimeInterval = 0
    private var serial = 0
    var isEmpty: Bool { motes.isEmpty }

    mutating func advance(at time: TimeInterval, level: CGFloat, tips: [CGPoint], target: Target?) {
        motes.removeAll { mote in
            time - mote.birth >= mote.duration || (mote.retired.map { time - $0 >= Self.retireDuration } ?? false)
        }
        for index in motes.indices where motes[index].retired == nil {
            if !Self.matches(motes[index].target, target) {
                motes[index].retired = time
            }
        }
        guard let target, level > 0, !tips.isEmpty, motes.count < Self.capacity, time >= nextEmission else { return }
        let tip = tips[(serial * 3 + 2) % tips.count]
        let variant = serial % 8
        let duration = 0.36 + Double(variant) * 0.031
        motes.append(Mote(origin: tip, target: target, birth: time, duration: duration, variant: variant))
        serial += 1
        nextEmission = time + max(0.059, 0.17 - 0.19 * Double(level))
    }

    func samples(at time: TimeInterval, target: Target?) -> [Sample] {
        motes.compactMap { mote in
            let age = max(0, (time - mote.birth) / mote.duration)
            guard age < 1 else { return nil }
            let retired = mote.retired.map { max(0, 1 - (time - $0) / Self.retireDuration) } ?? 1
            guard retired > 0 else { return nil }
            let canArrive = mote.retired == nil && Self.matches(mote.target, target)
            let terminal = canArrive ? target?.point ?? mote.target.point : mote.target.point
            let eased = pow(age, 1.2)
            let bend = 12 + Double(mote.variant % 4) * 5
            let point = Self.curve(t: eased, from: mote.origin, to: terminal, bend: bend)
            let diameter = (1.15 + Double(mote.variant % 5) * 0.2) * (1 - 0.64 * eased)
            let fade = min(1, age * 12) * min(1, (1 - age) * 5) * retired
            let glint = canArrive ? max(0, 1 - abs(age - 0.93) / 0.07) * 0.29 : 0
            return Sample(point: point, diameter: diameter, opacity: fade * 0.75, blue: mote.variant % 3 != 0,
                          glintOpacity: glint)
        }
    }

    private static func matches(_ original: Target, _ current: Target?) -> Bool {
        guard let current, original.line == current.line else { return false }
        return hypot(current.point.x - original.point.x, current.point.y - original.point.y) <= 5
    }

    private static func curve(t: CGFloat, from origin: CGPoint, to target: CGPoint, bend: CGFloat) -> CGPoint {
        let u = 1 - t
        let first = CGPoint(x: origin.x + bend * 0.55, y: origin.y - bend)
        let second = CGPoint(x: target.x + bend, y: target.y - 7)
        return CGPoint(x: u * u * u * origin.x + 3 * u * u * t * first.x + 3 * u * t * t * second.x + t * t * t * target.x,
                       y: u * u * u * origin.y + 3 * u * u * t * first.y + 3 * u * t * t * second.y + t * t * t * target.y)
    }
}

struct VoiceParticleCanvas: View {
    let level: CGFloat
    let tips: [CGPoint]
    let lines: [CGRect]
    let target: VoiceParticleFlight.Target?
    @Environment(\.colorScheme) private var colorScheme
    @State private var flight = VoiceParticleFlight()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: flight.isEmpty && (level == 0 || target == nil || tips.isEmpty))) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, _ in
                let blue = colorScheme == .dark ? Color(red: 0.68, green: 0.84, blue: 1) :
                    Color(red: 0.29, green: 0.52, blue: 0.75)
                let glyphs = lines.map { $0.insetBy(dx: -1.5, dy: -1) }
                let samples = flight.samples(at: time, target: target)
                for mote in samples {
                    guard !glyphs.contains(where: { $0.contains(mote.point) }) else { continue }
                    let color = mote.blue ? blue : Color.white
                    let moteRect = CGRect(x: mote.point.x - mote.diameter / 2, y: mote.point.y - mote.diameter / 2,
                                          width: mote.diameter, height: mote.diameter)
                    context.fill(Path(ellipseIn: moteRect), with: .color(color.opacity(mote.opacity)))
                }
                let glint = samples.map(\.glintOpacity).max() ?? 0
                if glint > 0, let target {
                    let glow = CGRect(x: target.point.x - 1.2, y: target.point.y - 1.2, width: 2.4, height: 2.4)
                    context.fill(Path(ellipseIn: glow), with: .color(blue.opacity(glint)))
                }
            }
            .onChange(of: time, initial: true) { _, time in
                flight.advance(at: time, level: level, tips: tips, target: target)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
