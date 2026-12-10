import AppKit
import ColorSync
import OptionTalkCore
import SwiftUI

final class OverlayPanel: NSPanel {
    private static let positionKey = "overlayPanelAnchor"
    private static let preferredWidth: CGFloat = 264
    private let model: AppModel
    private let host: NSHostingView<OverlayView>
    private var layoutSize = CGSize.zero
    private var anchor: PanelAnchor?
    private var dragOrigin: (mouse: NSPoint, window: NSPoint)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(model: AppModel) {
        self.model = model
        host = NSHostingView(rootView: OverlayView(model: model, width: Self.preferredWidth, heightLimit: 460))
        if let data = UserDefaults.standard.data(forKey: Self.positionKey) {
            anchor = try? JSONDecoder().decode(PanelAnchor.self, from: data)
        }
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "OptionTalk"
        level = .floating
        hidesOnDeactivate = false
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        becomesKeyOnlyIfNeeded = true
        // Let the window own its frame so content updates cannot move the saved anchor.
        host.sizingOptions = []
        contentView = host
    }

    func fitOnScreen() {
        guard dragOrigin == nil, let primary = NSScreen.screens.first else { return }
        let preferredScreen = NSScreen.screens.first { $0.panelDisplayID == anchor?.display }
        let screen = preferredScreen ?? primary
        let visible = screen.visibleFrame
        let size = CGSize(width: min(Self.preferredWidth, visible.width), height: min(460, visible.height))
        if layoutSize != size {
            layoutSize = size
            host.rootView = OverlayView(model: model, width: size.width, heightLimit: size.height)
        }
        let position = (preferredScreen == nil ? nil : anchor) ?? PanelAnchor(
            display: screen.panelDisplayID,
            topLeft: CGPoint(x: visible.maxX - size.width - 28, y: visible.maxY - 28),
            visibleFrame: visible
        )
        let height = model.expanded ? size.height : OverlayView.compactHeight(hasTranscript: !model.text.isEmpty)
        let targetFrame = position.frame(size: CGSize(width: size.width, height: height), in: visible)
        if frame != targetFrame { setFrame(targetFrame, display: true) }
    }

    func drag(from mouseDown: NSPoint, to mouse: NSPoint) {
        let delta = CGPoint(x: mouse.x - mouseDown.x, y: mouse.y - mouseDown.y)
        if dragOrigin == nil {
            guard hypot(delta.x, delta.y) >= 3 else { return }
            dragOrigin = (mouseDown, frame.origin)
        }
        guard let dragOrigin else { return }
        setFrameOrigin(CGPoint(
            x: dragOrigin.window.x + mouse.x - dragOrigin.mouse.x,
            y: dragOrigin.window.y + mouse.y - dragOrigin.mouse.y
        ))
    }

    func finishDrag(at mouse: NSPoint) {
        guard dragOrigin != nil else { return }
        dragOrigin = nil
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? screen ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let drop = PanelAnchor(display: screen.panelDisplayID, topLeft: CGPoint(x: frame.minX, y: frame.maxY), visibleFrame: visible)
            let fitted = drop.frame(size: frame.size, in: visible)
            let saved = PanelAnchor(display: screen.panelDisplayID, topLeft: CGPoint(x: fitted.minX, y: fitted.maxY), visibleFrame: visible)
            anchor = saved
            if let data = try? JSONEncoder().encode(saved) {
                UserDefaults.standard.set(data, forKey: Self.positionKey)
            }
        }
        fitOnScreen()
    }
}

private extension NSScreen {
    var panelDisplayID: String {
        guard let display = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return localizedName
        }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display.uint32Value)?.takeRetainedValue() else {
            return display.stringValue
        }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

struct PanelDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {}

    final class Surface: NSView {
        private var mouseDown: NSPoint?
        private var panel: OverlayPanel? { window as? OverlayPanel }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            mouseDown = screenPoint(for: event)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let mouseDown, let mouse = screenPoint(for: event) else { return }
            panel?.drag(from: mouseDown, to: mouse)
        }
        override func mouseUp(with event: NSEvent) {
            mouseDown = nil
            if let mouse = screenPoint(for: event) { panel?.finishDrag(at: mouse) }
        }

        private func screenPoint(for event: NSEvent) -> NSPoint? {
            // Use the event's screen coordinates because its window moves during the drag.
            if let location = event.cgEvent?.location, let primary = NSScreen.screens.first {
                return NSPoint(x: location.x, y: primary.frame.maxY - location.y)
            }
            return window?.convertPoint(toScreen: event.locationInWindow)
        }
    }
}
