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
    struct Sample {
        let point: CGPoint
        let diameter: CGFloat
        let opacity: Double
        let glintOpacity: Double
    }

    static let capacity = 8

    static func sample(progress: Double, index: Int, origin: CGPoint, target: CGPoint) -> Sample? {
        let delay = Double(index % capacity) * 0.024
        let age = (progress - delay) / 0.81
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
    let revision: Int
    let tips: [CGPoint]
    let targets: [CGPoint]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let blue = colorScheme == .dark ? Color(red: 0.60, green: 0.85, blue: 1) :
            Color(red: 0.16, green: 0.43, blue: 0.70)
        let strength = contrast == .increased ? 0.55 : 1.0
        return Color.clear.keyframeAnimator(initialValue: 1.0, trigger: revision) { _, progress in
            Canvas { context, _ in
                guard !tips.isEmpty, progress < 1 else { return }
                for (index, target) in targets.prefix(VoiceParticleFlight.capacity).enumerated() {
                    let tip = tips[(index * 3 + 2) % tips.count]
                    guard let mote = VoiceParticleFlight.sample(progress: progress, index: index, origin: tip, target: target)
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
        } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(1, duration: 0.24)
        }
    }
}
