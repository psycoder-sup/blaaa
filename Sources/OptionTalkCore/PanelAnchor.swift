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

    public func frame(size preferredSize: CGSize, in visibleFrame: CGRect) -> CGRect {
        let width = min(preferredSize.width, visibleFrame.width)
        let height = min(preferredSize.height, visibleFrame.height)
        let x = min(max(visibleFrame.midX + horizontalOffset - width / 2, visibleFrame.minX), visibleFrame.maxX - width)
        let y = min(max(visibleFrame.minY + bottomOffset, visibleFrame.minY), visibleFrame.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
