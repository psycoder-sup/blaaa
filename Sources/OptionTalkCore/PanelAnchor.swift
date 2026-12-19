import Foundation
import CoreGraphics

/// The panel's bottom center, measured from the display's usable bottom center.
public struct PanelAnchor: Codable {
    public let display: String
    private let horizontalOffset: CGFloat
    private let bottomOffset: CGFloat

    public init(display: String, bottomCenter: CGPoint, visibleFrame: CGRect) {
        self.display = display
        horizontalOffset = bottomCenter.x - visibleFrame.midX
        bottomOffset = bottomCenter.y - visibleFrame.minY
    }

    public func frame(size preferredSize: CGSize, in visibleFrame: CGRect, padding: CGFloat = 0) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: padding, dy: padding)
        let width = min(preferredSize.width, bounds.width)
        let height = min(preferredSize.height, bounds.height)
        let x = min(max(visibleFrame.midX + horizontalOffset - width / 2, bounds.minX), bounds.maxX - width)
        let y = min(max(visibleFrame.minY + bottomOffset, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
