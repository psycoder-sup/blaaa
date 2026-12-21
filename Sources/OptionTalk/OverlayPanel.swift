import AppKit
import ColorSync
import Combine
import OptionTalkCore
import SwiftUI

final class OverlayPanel: NSPanel {
    private static let positionKey = "overlayPanelBottomAnchor"
    private static let expandedSize = CGSize(width: 306, height: 500)
    private let positionDefaults: UserDefaults?
    private let model: AppModel
    private let companionControls: CompanionControls
    private let host: NSHostingView<OverlayView>
    private let chip = PanelDragRegion.Surface()
    private var resizeSubscription: AnyCancellable?
    private var compactLayout: CompactPanelLayout?
    private var layoutSize = CGSize.zero
    private var anchorOffset = CGPoint.zero
    private var anchor: PanelAnchor?
    private var defaultDisplay = NSScreen.main?.panelDisplayID
    private var dragOrigin: (mouse: NSPoint, window: NSPoint)?
    fileprivate static let dragThreshold: CGFloat = 3

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(model: AppModel, companionControls: CompanionControls, positionDefaults: UserDefaults? = .standard) {
        self.positionDefaults = positionDefaults
        self.model = model
        self.companionControls = companionControls
        host = NSHostingView(rootView: OverlayView(model: model, companionControls: companionControls, size: CompactPanelLayout.chipSize, resetPosition: {}))
        if let data = positionDefaults?.data(forKey: Self.positionKey) {
            anchor = try? JSONDecoder().decode(PanelAnchor.self, from: data)
        }
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Blaaa"
        level = .floating
        hidesOnDeactivate = false
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        // The chip's glass supplies its own edge. A window shadow adds a dark rim.
        hasShadow = model.expanded
        isMovableByWindowBackground = false
        becomesKeyOnlyIfNeeded = true
        // Let the window own its frame so content updates cannot move the saved anchor.
        host.sizingOptions = []
        let content = NSView()
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        chip.setAccessibilityIdentifier("OptionTalkExpand")
        chip.onClick = { [weak model] in model?.expanded = true }
        content.addSubview(chip)
        contentView = content
        resizeSubscription = model.$expanded.removeDuplicates()
            .combineLatest(model.$recording.removeDuplicates(), model.$preview.map(\.isEmpty).removeDuplicates())
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.fitOnScreen() }
            }
    }

    func fitOnScreen() {
        guard dragOrigin == nil, let primary = NSScreen.screens.first else { return }
        if hasShadow != model.expanded {
            hasShadow = model.expanded
        }
        let display = anchor?.display ?? defaultDisplay
        let preferredScreen = NSScreen.screens.first { $0.panelDisplayID == display }
        let screen = preferredScreen ?? primary
        let visible = screen.visibleFrame
        let position = (preferredScreen == nil ? nil : anchor) ?? PanelAnchor(
            display: screen.panelDisplayID,
            bottomCenter: CGPoint(x: visible.midX, y: visible.minY + 16),
            visibleFrame: visible
        )
        let compact = model.expanded ? nil : CompactPanelLayout(
            anchor: position, visible: visible, showsPreview: model.showsLivePreview
        )
        let targetFrame = compact?.frame ?? position.frame(size: Self.expandedSize, in: visible)
        let anchoredRect = compact?.chip ?? targetFrame
        anchorOffset = CGPoint(x: anchoredRect.midX - targetFrame.minX, y: anchoredRect.minY - targetFrame.minY)
        if layoutSize != targetFrame.size || compactLayout != compact {
            layoutSize = targetFrame.size
            compactLayout = compact
            host.rootView = OverlayView(model: model, companionControls: companionControls, size: layoutSize,
                                        compactLayout: compact, resetPosition: { [weak self] in self?.resetPosition() },
                                        updateChipState: { [weak chip] in chip?.stateLabel = $0 })
        }
        if frame != targetFrame { setFrame(targetFrame, display: true) }
        chip.isHidden = compact == nil
        if let compact {
            chip.frame = compact.chip.offsetBy(dx: -targetFrame.minX, dy: -targetFrame.minY)
        }
    }

    func resetPosition() {
        defaultDisplay = (screen ?? NSScreen.main)?.panelDisplayID
        anchor = nil
        positionDefaults?.removeObject(forKey: Self.positionKey)
        fitOnScreen()
    }

    func drag(from mouseDown: NSPoint, to mouse: NSPoint) {
        let delta = CGPoint(x: mouse.x - mouseDown.x, y: mouse.y - mouseDown.y)
        if dragOrigin == nil {
            guard hypot(delta.x, delta.y) >= Self.dragThreshold else { return }
            dragOrigin = (mouseDown, frame.origin)
        }
        guard let dragOrigin else { return }
        setFrameOrigin(CGPoint(
            x: dragOrigin.window.x + mouse.x - dragOrigin.mouse.x,
            y: dragOrigin.window.y + mouse.y - dragOrigin.mouse.y
        ))
    }

    func finishDrag(at mouse: NSPoint) -> Bool {
        guard dragOrigin != nil else { return false }
        dragOrigin = nil
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? screen ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let contentBottomCenter = CGPoint(x: frame.minX + anchorOffset.x, y: frame.minY + anchorOffset.y)
            let drop = PanelAnchor(display: screen.panelDisplayID, bottomCenter: contentBottomCenter, visibleFrame: visible)
            let fitted = model.expanded ? drop.frame(size: Self.expandedSize, in: visible) :
                CompactPanelLayout(anchor: drop, visible: visible, showsPreview: false).chip
            let saved = PanelAnchor(display: screen.panelDisplayID, bottomCenter: CGPoint(x: fitted.midX, y: fitted.minY), visibleFrame: visible)
            anchor = saved
            if let data = try? JSONEncoder().encode(saved) {
                positionDefaults?.set(data, forKey: Self.positionKey)
            }
        }
        fitOnScreen()
        return true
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
        var onClick: (() -> Void)?
        var stateLabel: String? {
            didSet {
                if stateLabel != oldValue, window != nil {
                    NSAccessibility.post(element: self, notification: .valueChanged)
                }
            }
        }

        override var acceptsFirstResponder: Bool { false }
        override func isAccessibilityElement() -> Bool { onClick != nil }
        override func accessibilityRole() -> NSAccessibility.Role? { onClick == nil ? nil : .button }
        override func accessibilityLabel() -> String? { onClick == nil ? nil : "Blaaa 펼치기" }
        override func accessibilityValue() -> Any? { stateLabel }
        override func accessibilityHelp() -> String? {
            onClick == nil ? nil : "전체 상태, 녹음 버튼 및 설정을 엽니다. 끌어서 이동할 수 있습니다."
        }
        override func accessibilityPerformPress() -> Bool {
            guard let onClick else { return false }
            onClick()
            return true
        }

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
            defer { mouseDown = nil }
            guard let mouseDown, let mouse = screenPoint(for: event), let panel else { return }
            if panel.finishDrag(at: mouse) { return }
            if hypot(mouse.x - mouseDown.x, mouse.y - mouseDown.y) < OverlayPanel.dragThreshold,
               bounds.contains(convert(event.locationInWindow, from: nil)) {
                onClick?()
            }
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
