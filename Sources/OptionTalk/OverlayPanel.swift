import AppKit
import ColorSync
import Combine
import OptionTalkCore
import SwiftUI

final class OverlayPanel: NSPanel {
    struct Layout: Equatable {
        let chip: CGRect
        let preview: CGRect?
        let frame: CGRect
        let signalTarget: CGPoint?
        let absorptions: [VoiceMeterCanvas.Absorption]

        init(placement: CompactPanelLayout, content transcript: OverlayPreview, previewSize: CGSize?, showsSignal: Bool) {
            let chip = placement.chip
            self.chip = chip
            let space = placement.preview
            preview = space.flatMap { space in
                previewSize.map { size in
                    let width = min(size.width, space.width)
                    return CGRect(x: chip.midX - width / 2, y: space.minY, width: width, height: size.height)
                }
            }
            if showsSignal, let preview, let point = transcript.insertionPoint {
                signalTarget = CGPoint(x: preview.minX + point.x, y: preview.maxY - point.y)
                let rowIndices = Dictionary(uniqueKeysWithValues: transcript.transcript.rows.enumerated().map { ($1.id, $0) })
                absorptions = transcript.transcript.glyphs.compactMap { glyph in
                    guard let index = rowIndices[glyph.row], glyph.bounds.upperBound > glyph.bounds.lowerBound else { return nil }
                    let x = OverlayPreview.horizontalPadding / 2 + (glyph.bounds.lowerBound + glyph.bounds.upperBound) / 2
                    return .init(point: CGPoint(x: preview.minX + x - chip.midX,
                                                y: chip.midY - preview.maxY + transcript.baseline(for: index)),
                                 start: glyph.start)
                }
            } else {
                signalTarget = nil
                absorptions = []
            }
            let padding = CompactPanelLayout.effectPadding
            frame = chip.union(preview ?? chip).insetBy(dx: -padding, dy: -padding)
        }

        func relativeToChip(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x - chip.midX, y: chip.midY - point.y)
        }
    }

    private static let positionKey = "overlayPanelBottomAnchor"
    private static let expandedSize = CGSize(width: 306, height: 500)
    private let positionDefaults: UserDefaults?
    private let model: AppModel
    private let companionControls: CompanionControls
    private let isSettings: Bool
    private let foregroundScreen: () -> NSScreen?
    private let shouldReduceMotion: () -> Bool
    private let host: NSHostingView<OverlayView>
    private let chip = PanelDragRegion.Surface()
    private var subscriptions: Set<AnyCancellable> = []
    private var voiceMeter: VoiceMeter?
    private var signal: VoiceParticleStream?
    private var appliedReduceMotion = false
    private var displayedNotice = false
    private var notice: Task<Void, Never>?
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
    private var sessionDisplay: String?
    fileprivate static let dragThreshold: CGFloat = 3

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(model: AppModel, companionControls: CompanionControls, positionDefaults: UserDefaults? = .standard,
         isSettings: Bool = false, foregroundScreen: @escaping () -> NSScreen? = { NSScreen.foreground },
         shouldReduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.positionDefaults = positionDefaults
        self.model = model
        self.companionControls = companionControls
        self.isSettings = isSettings
        self.foregroundScreen = foregroundScreen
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
        hasShadow = isSettings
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
        if !isSettings {
            model.$machine.map(\.id).removeDuplicates().sink { [weak self] id in
                guard let self, id != nil else { return }
                notice?.cancel()
                notice = nil
                sessionDisplay = (foregroundScreen() ?? NSScreen.screens.first)?.panelDisplayID
            }.store(in: &subscriptions)
            model.clipboardRecovered.sink { [weak self] in self?.showClipboardNotice() }.store(in: &subscriptions)
            model.$inputBands.removeDuplicates().sink { [weak self] bands in
                self?.voiceMeter?.record(bands: bands)
            }.store(in: &subscriptions)
        }
        model.$expanded.removeDuplicates()
            .combineLatest(model.$machine.map(\.phase).removeDuplicates(), model.$preview.removeDuplicates())
            .sink { [weak self] _ in self?.scheduleFit() }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.fitOnScreen() }.store(in: &subscriptions)
    }

    private func scheduleFit() {
        guard !fitScheduled else { return }
        fitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            fitScheduled = false
            fitOnScreen()
        }
    }

    func fitOnScreen() {
        guard dragOrigin == nil, let primary = NSScreen.screens.first else { return }
        let reduceMotion = shouldReduceMotion()
        let display = isSettings ? anchor?.display ?? defaultDisplay : sessionDisplay
        let preferredScreen = NSScreen.screens.first { $0.panelDisplayID == display }
        let screen = preferredScreen ?? primary
        // If a display disconnects, keep the session on its replacement even if it reconnects.
        if !isSettings, model.machine.id != nil, preferredScreen == nil {
            sessionDisplay = screen.panelDisplayID
        }
        let visible = screen.visibleFrame
        let position = (isSettings && preferredScreen != nil ? anchor : nil) ?? PanelAnchor(
            display: screen.panelDisplayID,
            bottomCenter: CGPoint(x: visible.midX, y: visible.minY + 18),
            visibleFrame: visible
        )
        let previousSession = previewSession
        if previewSession != model.machine.id {
            previewSession = model.machine.id
            preview = OverlayPreview()
            voiceMeter = nil
            signal = nil
        }
        let hadMeter = voiceMeter != nil
        let hadSignal = signal != nil
        let animatesListening = !isSettings && model.recording && !reduceMotion && notice == nil
        if animatesListening {
            if voiceMeter == nil {
                voiceMeter = VoiceMeter(level: 0)
                voiceMeter?.record(bands: model.inputBands)
            }
        } else {
            voiceMeter = nil
        }
        let reserved = isSettings ? nil : CompactPanelLayout(anchor: position, visible: visible, showsPreview: true)
        let maxWidth = reserved?.preview?.width ?? 0
        let previewChanged = !isSettings && model.recording && preview.update(model.preview, maximumWidth: maxWidth)
        let previewSize: CGSize?
        if case .processing = model.machine.phase {
            previewSize = compactLayout?.preview?.size
        } else {
            previewSize = model.showsLivePreview ? preview.size : nil
        }
        let compact = reserved.map { Layout(placement: $0, content: preview, previewSize: previewSize,
                                             showsSignal: animatesListening && model.showsLivePreview) }
        if let compact, compact.signalTarget != nil, let previewRect = compact.preview {
            let target = CGPoint(x: compact.chip.midX, y: previewRect.minY)
            if signal == nil { signal = VoiceParticleStream() }
            signal?.aim(at: compact.relativeToChip(target))
        } else {
            signal = nil
        }
        let showsNotice = notice != nil
        let targetFrame = showsNotice ? position.frame(size: CGSize(width: 326, height: 54), in: visible, padding: 2) :
            compact?.frame ?? position.frame(size: Self.expandedSize, in: visible)
        let anchoredRect = compact?.chip ?? targetFrame
        anchorOffset = CGPoint(x: anchoredRect.midX - targetFrame.minX, y: anchoredRect.minY - targetFrame.minY)
        if layoutSize != targetFrame.size || compactLayout != compact || previewChanged || previousSession != previewSession ||
            hadMeter != (voiceMeter != nil) || hadSignal != (signal != nil) || appliedReduceMotion != reduceMotion || displayedNotice != showsNotice {
            layoutSize = targetFrame.size
            compactLayout = compact
            appliedReduceMotion = reduceMotion
            displayedNotice = showsNotice
            host.rootView = OverlayView(model: model, companionControls: companionControls, size: layoutSize,
                                        compactLayout: compact, preview: preview, voiceMeter: voiceMeter, signal: signal,
                                        showsClipboardNotice: showsNotice,
                                        resetPosition: { [weak self] in self?.resetPosition() },
                                        updateChipState: { [weak chip] in chip?.stateLabel = $0 },
                                        forceReduceMotion: reduceMotion)
        }
        if frame != targetFrame { setFrame(targetFrame, display: true) }
        chip.isHidden = compact == nil || showsNotice
        if let compact {
            chip.frame = compact.chip.offsetBy(dx: -targetFrame.minX, dy: -targetFrame.minY)
        }
        updateVisibility()
    }

    private func showClipboardNotice() {
        notice?.cancel()
        notice = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            hideClipboardNotice()
        }
        fitOnScreen()
    }

    private func hideClipboardNotice() {
        notice = nil
        // Keep the notice in place while the window fades, then rebuild on the next fit.
        updateVisibility()
    }

    private func updateVisibility() {
        let show = isSettings ? model.expanded : model.machine.phase != .idle || chip.isTracking || notice != nil
        ignoresMouseEvents = !show || notice != nil
        guard show != presented else { return }
        presented = show
        visibilityRevision += 1
        let revision = visibilityRevision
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
        positionDefaults?.removeObject(forKey: Self.positionKey)
        fitOnScreen()
    }

    func drag(from mouseDown: NSPoint, to mouse: NSPoint) {
        guard isSettings else { return }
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
            let fitted = drop.frame(size: Self.expandedSize, in: visible)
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
    static var foreground: NSScreen? {
        guard let primary = screens.first,
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return main }
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid &&
            window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
            let appKitFrame = CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
            func overlap(_ screen: NSScreen) -> CGFloat {
                let intersection = screen.frame.intersection(appKitFrame)
                return intersection.width * intersection.height
            }
            if let screen = screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 {
                return screen
            }
        }
        return main
    }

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
            onClick == nil ? nil : "전체 상태, 녹음 버튼 및 설정을 엽니다."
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
