import Foundation
import CoreGraphics

/// The compact panel's top-left corner, measured from the display's usable top-left.
public struct PanelAnchor: Codable {
    public let display: String
    private let leftOffset: CGFloat
    private let topOffset: CGFloat

    public init(display: String, topLeft: CGPoint, visibleFrame: CGRect) {
        self.display = display
        leftOffset = topLeft.x - visibleFrame.minX
        topOffset = visibleFrame.maxY - topLeft.y
    }

    public func frame(size preferredSize: CGSize, in visibleFrame: CGRect) -> CGRect {
        let width = min(preferredSize.width, visibleFrame.width)
        let height = min(preferredSize.height, visibleFrame.height)
        let x = min(max(visibleFrame.minX + leftOffset, visibleFrame.minX), visibleFrame.maxX - width)
        let y = min(max(visibleFrame.maxY - topOffset - height, visibleFrame.minY), visibleFrame.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
