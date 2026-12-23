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
    override func accessibilityLabel() -> String? { L10n.text("recording.holdButton") }
    override func accessibilityHelp() -> String? { L10n.text("recording.holdAccessibility") }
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
        let label = held ? L10n.text("recording.releaseButton") : L10n.text("recording.holdButton")
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor]
        let size = (label as NSString).size(withAttributes: attributes)
        (label as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}
