import CoreGraphics

public struct CompactPanelLayout: Equatable {
    public static let chipSize = CGSize(width: 76, height: 32)
    public let chip: CGRect
    public let preview: CGRect?
    public let frame: CGRect

    public init(anchor: PanelAnchor, visible: CGRect, showsPreview: Bool) {
        let effectPadding: CGFloat = 2
        let safeFrame = visible.insetBy(dx: effectPadding, dy: effectPadding)
        let chip = anchor.frame(size: Self.chipSize, in: visible, padding: effectPadding)
        self.chip = chip

        let gap: CGFloat = 4
        let width = min(336, safeFrame.width)
        let height: CGFloat = 48
        let above = chip.maxY + gap
        let below = chip.minY - gap - height
        let x = min(max(chip.midX - width / 2, safeFrame.minX), safeFrame.maxX - width)
        if showsPreview, above + height <= safeFrame.maxY {
            preview = CGRect(x: x, y: above, width: width, height: height)
        } else if showsPreview, below >= safeFrame.minY {
            preview = CGRect(x: x, y: below, width: width, height: height)
        } else {
            preview = nil
        }
        frame = chip.union(preview ?? chip).insetBy(dx: -effectPadding, dy: -effectPadding)
    }
}
