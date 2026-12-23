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

struct PendantPreviewShape: Shape {
    let pendants: [Pendant]
    let centerX: CGFloat
    func path(in rect: CGRect) -> Path {
        let r: CGFloat = 14
        var path = Path()
        path.move(to: CGPoint(x: r, y: 0))
        path.addLine(to: CGPoint(x: rect.maxX-r, y: 0))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: r), control: CGPoint(x: rect.maxX, y: 0))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY-r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX-r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        for pendant in pendants.sorted(by: { $0.x > $1.x }) {
            pendant.appendUnderside(to: &path, at: centerX + pendant.x, baseline: rect.maxY)
        }
        path.addLine(to: CGPoint(x: r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: 0, y: rect.maxY-r), control: CGPoint(x: 0, y: rect.maxY))
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        path.closeSubpath()
        return path
    }
}
