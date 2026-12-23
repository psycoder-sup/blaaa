import AppKit
import SwiftUI

/// Receives pointer down/up without becoming first responder.
struct HoldToTalkButton: NSViewRepresentable {
    let action: (Bool) -> Void
    func makeNSView(context: Context) -> HoldSurface { let view = HoldSurface(); view.action = action; return view }
    func updateNSView(_ view: HoldSurface, context: Context) { view.action = action }
}
final class HoldSurface: NSView {
    var action: ((Bool) -> Void)?
    private var held = false
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "여기를 누른 채 말하기" }
    override func accessibilityHelp() -> String? { "누르는 동안 녹음하고 놓는 순간의 입력 커서를 사용합니다. 키보드에서는 설정에서 선택한 Option을 길게 누르세요." }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { held = true; needsDisplay = true; action?(true) }
    override func mouseUp(with event: NSEvent) { release() }
    func release() {
        guard held else { return }
        held = false
        needsDisplay = true
        action?(false)
    }
    override func draw(_ dirtyRect: NSRect) {
        (held ? NSColor.systemRed : NSColor.systemTeal).withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        let label = held ? "듣는 중 · 놓으면 완료" : "여기를 누른 채 말하기"
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor]
        let size = (label as NSString).size(withAttributes: attributes)
        (label as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}
