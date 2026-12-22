import AppKit
import ColorSync
import Combine
import OptionTalkCore
import SwiftUI

final class OverlayPanel: NSPanel {
    typealias CaretLookup = (@escaping @MainActor (CaretGeometry.Bounds?) -> Void) -> Void
    struct Layout: Equatable {
        let chip: CGRect
        let preview: CGRect?
        let frame: CGRect

        init(placement: CompactPanelLayout, previewSize: CGSize?) {
            chip = placement.chip
            let space = placement.preview ?? chip
            if let previewSize, placement.preview != nil {
                let width = min(previewSize.width, space.width)
                let x = min(max(chip.midX - width / 2, space.minX), space.maxX - width)
                let y = space.minY > chip.maxY ? space.minY : space.maxY - previewSize.height
                preview = CGRect(x: x, y: y, width: width, height: previewSize.height)
            } else {
                preview = nil
            }
            let padding = chip.union(space).minX - placement.frame.minX
            frame = chip.union(preview ?? chip).insetBy(dx: -padding, dy: -padding)
        }
    }

    private enum Placement {
        case resolving(UUID)
        case fixed(UUID, CaretGeometry.Bounds?)
    }

    private static let positionKey = "overlayPanelBottomAnchor"
    private static let expandedSize = CGSize(width: 306, height: 500)
    private let positionDefaults: UserDefaults?
    private let model: AppModel
    private let companionControls: CompanionControls
    private let lookupCaret: CaretLookup?
    private let shouldReduceMotion: () -> Bool
    private let host: NSHostingView<OverlayView>
    private let chip = PanelDragRegion.Surface()
    private var resizeSubscription: AnyCancellable?
    private var compactLayout: Layout?
    private var preview = OverlayPreview()
    private var previewSession: UUID?
    private var fitScheduled = false
    private var layoutSize = CGSize.zero
    private var anchorOffset = CGPoint.zero
    private var anchor: PanelAnchor?
    private var defaultDisplay = NSScreen.main?.panelDisplayID
    private var dragOrigin: (mouse: NSPoint, window: NSPoint)?
    private var presented = false
    private var visibilityRevision = 0
    private var placement: Placement?
    fileprivate static let dragThreshold: CGFloat = 3

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(model: AppModel, companionControls: CompanionControls, positionDefaults: UserDefaults? = .standard,
         lookupCaret: CaretLookup? = nil,
         shouldReduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.positionDefaults = positionDefaults
        self.model = model
        self.companionControls = companionControls
        self.lookupCaret = lookupCaret
        self.shouldReduceMotion = shouldReduceMotion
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
        ignoresMouseEvents = true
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
            .combineLatest(model.$machine.map(\.phase).removeDuplicates(), model.$preview.removeDuplicates())
            .sink { [weak self] _ in
                guard let self, !fitScheduled else { return }
                fitScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    fitScheduled = false
                    fitOnScreen()
                }
            }
    }

    func fitOnScreen() {
        guard dragOrigin == nil, let primary = NSScreen.screens.first else { return }
        resolvePlacement()
        if case .resolving = placement, !model.expanded { return }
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
        let previousSession = previewSession
        if previewSession != model.machine.id {
            previewSession = model.machine.id
            preview = OverlayPreview()
        }
        let reserved = model.expanded ? nil : caretLayout() ??
            CompactPanelLayout(anchor: position, visible: visible, showsPreview: true)
        let expandedPreviewWidth = min(Self.expandedSize.width, visible.width) - CompactPanelLayout.chipSize.width - 26
        let maxWidth = model.expanded ? max(0, expandedPreviewWidth) : reserved?.preview?.width ?? 0
        let previewChanged = model.showsLivePreview && preview.update(model.preview, maximumWidth: maxWidth)
        let previewSize: CGSize?
        if case .processing = model.machine.phase {
            previewSize = compactLayout?.preview?.size
        } else {
            previewSize = model.showsLivePreview ? preview.size : nil
        }
        let compact = reserved.map { Layout(placement: $0, previewSize: previewSize) }
        let targetFrame = compact?.frame ?? position.frame(size: Self.expandedSize, in: visible)
        let anchoredRect = compact?.chip ?? targetFrame
        anchorOffset = CGPoint(x: anchoredRect.midX - targetFrame.minX, y: anchoredRect.minY - targetFrame.minY)
        if layoutSize != targetFrame.size || compactLayout != compact || previewChanged || previousSession != previewSession {
            layoutSize = targetFrame.size
            compactLayout = compact
            host.rootView = OverlayView(model: model, companionControls: companionControls, size: layoutSize,
                                        compactLayout: compact, preview: preview,
                                        resetPosition: { [weak self] in self?.resetPosition() },
                                        updateChipState: { [weak chip] in chip?.stateLabel = $0 },
                                        forceReduceMotion: shouldReduceMotion())
        }
        if frame != targetFrame { setFrame(targetFrame, display: true) }
        chip.isHidden = compact == nil
        if let compact {
            chip.frame = compact.chip.offsetBy(dx: -targetFrame.minX, dy: -targetFrame.minY)
        }
        updateVisibility()
    }

    private func resolvePlacement() {
        guard let id = model.machine.id else {
            if case .resolving = placement { placement = nil }
            if !isVisible { placement = nil }
            return
        }
        switch placement {
        case .resolving(id), .fixed(id, _): return
        default: break
        }
        guard let lookupCaret, !model.expanded else { placement = .fixed(id, nil); return }
        placement = .resolving(id)
        let complete: @MainActor (CaretGeometry.Bounds?) -> Void = { [weak self] bounds in
            guard let self, case .resolving(id) = placement, model.machine.id == id else { return }
            placement = .fixed(id, bounds)
            fitOnScreen()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + CaretGeometry.budget) { complete(nil) }
        lookupCaret(complete)
    }

    private func caretLayout() -> CompactPanelLayout? {
        guard case .fixed(_, let bounds?) = placement else { return nil }
        for target in [bounds.caret, bounds.field].compactMap({ $0 }) {
            let center = CGPoint(x: target.midX, y: target.midY)
            guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(center) }),
                  let layout = CompactPanelLayout(target: target, display: screen.panelDisplayID,
                                                  visible: screen.visibleFrame, showsPreview: true)
            else { continue }
            return layout
        }
        return nil
    }

    private func updateVisibility() {
        let show = model.expanded || model.machine.phase != .idle || chip.isTracking
        guard show != presented else { return }
        presented = show
        visibilityRevision += 1
        let revision = visibilityRevision
        ignoresMouseEvents = !show
        let reduceMotion = shouldReduceMotion()
        if show && !isVisible {
            alphaValue = reduceMotion ? 1 : 0
            orderFrontRegardless()
        }
        if reduceMotion {
            alphaValue = show ? 1 : 0
            if !show { orderOut(nil) }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = show ? 0.09 : 0.16
            animator().alphaValue = show ? 1 : 0
        } completionHandler: { [weak self] in
            guard let self, !show, visibilityRevision == revision else { return }
            orderOut(nil)
        }
    }

    func resetPosition() {
        defaultDisplay = (screen ?? NSScreen.main)?.panelDisplayID
        anchor = nil
        placement = model.machine.id.map { .fixed($0, nil) }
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
            placement = model.machine.id.map { .fixed($0, nil) }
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
        var isTracking: Bool { mouseDown != nil }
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
            defer { mouseDown = nil; panel?.fitOnScreen() }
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
