import CoreGraphics

public struct CompactPanelLayout: Equatable {
    public static let chipSize = CGSize(width: 70, height: 28)
    public static let previewHeight: CGFloat = 68
    public static let effectPadding: CGFloat = 2
    private static let gap: CGFloat = 14
    public let chip: CGRect
    public let preview: CGRect?
    public let frame: CGRect

    public init?(target: CGRect, display: String, visible: CGRect, showsPreview: Bool) {
        let safeFrame = visible.insetBy(dx: Self.effectPadding, dy: Self.effectPadding)
        let reserved = Self.chipSize.height + Self.gap + Self.previewHeight
        let below = target.minY - 8
        let above = target.maxY + 8
        let point: CGPoint
        let previewBelow: Bool
        if below - reserved >= safeFrame.minY && below <= safeFrame.maxY {
            point = CGPoint(x: target.minX, y: below - Self.chipSize.height)
            previewBelow = true
        } else if above + reserved <= safeFrame.maxY && above >= safeFrame.minY {
            point = CGPoint(x: target.minX, y: above)
            previewBelow = false
        } else {
            return nil
        }
        let anchor = PanelAnchor(display: display, bottomCenter: point, visibleFrame: visible)
        self.init(anchor: anchor, visible: visible, showsPreview: showsPreview, previewBelow: previewBelow)
    }

    public init(anchor: PanelAnchor, visible: CGRect, showsPreview: Bool) {
        self.init(anchor: anchor, visible: visible, showsPreview: showsPreview, previewBelow: false)
    }

    private init(anchor: PanelAnchor, visible: CGRect, showsPreview: Bool, previewBelow: Bool) {
        let safeFrame = visible.insetBy(dx: Self.effectPadding, dy: Self.effectPadding)
        let chip = anchor.frame(size: Self.chipSize, in: visible, padding: Self.effectPadding)
        self.chip = chip

        let width = min(336, safeFrame.width)
        let height = Self.previewHeight
        let above = chip.maxY + Self.gap
        let below = chip.minY - Self.gap - height
        let x = min(max(chip.midX - width / 2, safeFrame.minX), safeFrame.maxX - width)
        let positions = previewBelow ? [below, above] : [above, below]
        let previewY = showsPreview ? positions.first { $0 >= safeFrame.minY && $0 + height <= safeFrame.maxY } : nil
        preview = previewY.map { CGRect(x: x, y: $0, width: width, height: height) }
        frame = chip.union(preview ?? chip).insetBy(dx: -Self.effectPadding, dy: -Self.effectPadding)
    }
}
