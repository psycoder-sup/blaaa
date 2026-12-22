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

struct GlyphFormation {
    private static let flight = 0.128
    private static let stagger = 0.019
    let glyphs: [RollingPreview.Glyph]
    let start = Date()
    var end: Date {
        start.addingTimeInterval(Self.flight + Self.stagger * Double(max(0, glyphs.count - 1)))
    }

    func elapsed(at date: Date) -> Double { max(0, date.timeIntervalSince(start)) }

    static func age(elapsed: Double, index: Int) -> Double {
        (elapsed - Self.stagger * Double(index)) / Self.flight
    }

    static func ink(elapsed: Double, index: Int) -> Double {
        let arrival = min(1, max(0, (age(elapsed: elapsed, index: index) - 0.72) / 0.28))
        return 0.15 + 0.85 * arrival
    }
}

struct VoiceParticleFlight {
    struct Sample {
        let point: CGPoint
        let diameter: CGFloat
        let opacity: Double
        let glintOpacity: Double
    }

    static let capacity = 8

    static func sample(elapsed: Double, index: Int, origin: CGPoint, target: CGPoint) -> Sample? {
        let age = GlyphFormation.age(elapsed: elapsed, index: index)
        guard age >= 0, age < 1 else { return nil }
        let eased = pow(age, 1.15)
        let bend = CGFloat(index.isMultiple(of: 2) ? 13 : -13)
        let point = curve(t: eased, from: origin, to: target, bend: bend)
        let opacity = min(1, age * 12) * min(1, (1 - age) * 7)
        let glint = max(0, 1 - abs(age - 0.91) / 0.09) * 0.62
        return Sample(point: point, diameter: 2.6 - 1.45 * eased, opacity: opacity, glintOpacity: glint)
    }

    private static func curve(t: CGFloat, from origin: CGPoint, to target: CGPoint, bend: CGFloat) -> CGPoint {
        let u = 1 - t
        let first = CGPoint(x: origin.x + bend, y: origin.y + (target.y - origin.y) * 0.35)
        let second = CGPoint(x: target.x + bend, y: target.y)
        return CGPoint(x: u * u * u * origin.x + 3 * u * u * t * first.x + 3 * u * t * t * second.x + t * t * t * target.x,
                       y: u * u * u * origin.y + 3 * u * u * t * first.y + 3 * u * t * t * second.y + t * t * t * target.y)
    }
}

struct VoiceParticleCanvas: View {
    let formation: GlyphFormation
    let tips: [CGPoint]
    let targets: [CGPoint?]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let blue = colorScheme == .dark ? Color(red: 0.60, green: 0.85, blue: 1) :
            Color(red: 0.16, green: 0.43, blue: 0.70)
        let strength = contrast == .increased ? 0.55 : 1.0
        return TimelineView(.animation(minimumInterval: 1.0 / 60)) { tick in
            let elapsed = formation.elapsed(at: tick.date)
            Canvas { context, _ in
                guard !tips.isEmpty else { return }
                for (index, point) in targets.enumerated() {
                    guard let target = point else { continue }
                    let tip = tips[(index * 3 + 2) % tips.count]
                    guard let mote = VoiceParticleFlight.sample(elapsed: elapsed, index: index, origin: tip, target: target)
                    else { continue }
                    let radius = mote.diameter / 2
                    let rect = CGRect(x: mote.point.x - radius, y: mote.point.y - radius,
                                      width: mote.diameter, height: mote.diameter)
                    context.fill(Path(ellipseIn: rect), with: .color(blue.opacity(mote.opacity * strength)))
                    if mote.glintOpacity > 0 {
                        let glow = CGRect(x: target.x - 2.5, y: target.y - 2.5, width: 5, height: 5)
                        context.stroke(Path(ellipseIn: glow), with: .color(blue.opacity(mote.glintOpacity * strength)))
                    }
                }
            }
        }
    }
}
