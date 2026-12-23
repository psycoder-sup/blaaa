import SwiftUI

struct Pendant {
    let lane: Int
    let x: CGFloat
    let radius: CGFloat
    let centerDepth: CGFloat
    let neckAngle: CGFloat
    let shoulder: CGFloat
    let wetted: Double

    func appendUnderside(to path: inout Path, at centerX: CGFloat, baseline: CGFloat) {
        let cy = baseline + centerDepth
        func point(_ angle: CGFloat) -> CGPoint {
            CGPoint(x: centerX + radius * sin(angle), y: cy - radius * cos(angle))
        }
        let joint = point(neckAngle)
        let shoulderRun = shoulder - radius * sin(neckAngle)
        let depth = max(0, joint.y - baseline)
        let tangent = min(radius * 0.40, depth / max(0.001, sin(neckAngle)) * 0.72)
        let rightHandle = CGPoint(x: joint.x - tangent * cos(neckAngle), y: joint.y - tangent * sin(neckAngle))

        path.addLine(to: CGPoint(x: centerX + shoulder, y: baseline))
        path.addCurve(to: joint,
                      control1: CGPoint(x: centerX + shoulder - shoulderRun * 0.50, y: baseline),
                      control2: rightHandle)

        // The belly is a circular arc with matching tangents at both shoulders.
        let angles = [neckAngle, .pi / 2, .pi, 3 * .pi / 2, 2 * .pi - neckAngle]
        for (start, end) in zip(angles, angles.dropFirst()) {
            let a = point(start), b = point(end)
            let handle = radius * 4 / 3 * tan((end - start) / 4)
            path.addCurve(to: b,
                          control1: CGPoint(x: a.x + handle * cos(start), y: a.y + handle * sin(start)),
                          control2: CGPoint(x: b.x - handle * cos(end), y: b.y - handle * sin(end)))
        }
        path.addCurve(to: CGPoint(x: centerX - shoulder, y: baseline),
                      control1: CGPoint(x: 2 * centerX - rightHandle.x, y: rightHandle.y),
                      control2: CGPoint(x: centerX - shoulder + shoulderRun * 0.50, y: baseline))
    }
}

struct PanelContour: Shape {
    static let strokeWidth: CGFloat = 0.9

    func path(in rect: CGRect) -> Path {
        let left = rect.minX, right = rect.maxX, top = rect.minY, bottom = rect.maxY
        let r: CGFloat = 14
        let k = r * 0.5522847498
        var path = Path()
        path.move(to: CGPoint(x: left + r, y: top))
        path.addLine(to: CGPoint(x: right - r, y: top))
        path.addCurve(to: CGPoint(x: right, y: top + r), control1: CGPoint(x: right - r + k, y: top),
                      control2: CGPoint(x: right, y: top + r - k))
        path.addLine(to: CGPoint(x: right, y: bottom - r))
        path.addCurve(to: CGPoint(x: right - r, y: bottom), control1: CGPoint(x: right, y: bottom - r + k),
                      control2: CGPoint(x: right - r + k, y: bottom))
        path.addLine(to: CGPoint(x: left + r, y: bottom))
        path.addCurve(to: CGPoint(x: left, y: bottom - r), control1: CGPoint(x: left + r - k, y: bottom),
                      control2: CGPoint(x: left, y: bottom - r + k))
        path.addLine(to: CGPoint(x: left, y: top + r))
        path.addCurve(to: CGPoint(x: left + r, y: top), control1: CGPoint(x: left, y: top + r - k),
                      control2: CGPoint(x: left + r - k, y: top))
        path.closeSubpath()
        return path
    }
}
