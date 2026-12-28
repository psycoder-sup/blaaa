import AppKit
import CoreGraphics
import OptionTalkCore
import ServiceManagement
import SwiftUI

@MainActor final class OnboardingWindow: NSObject, NSWindowDelegate {
    static let initialSize = CGSize(width: 784, height: 606)
    static let minimumSize = CGSize(width: 660, height: 516)
    private let flow: OnboardingFlow
    private let window: NSWindow
    private let appURL: URL?
    private let appIcon: NSImage
    private let onFinished: () -> Void
    private var guide: PermissionGuide?

    init(flow: OnboardingFlow, onFinished: @escaping () -> Void) {
        self.flow = flow
        self.onFinished = onFinished
        let bundle = Bundle.main.bundleURL
        appURL = bundle.pathExtension == "app" ? bundle : nil
        appIcon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
        let hostWindow = OnboardingHostWindow(contentRect: CGRect(origin: .zero, size: Self.initialSize),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window = hostWindow
        super.init()
        hostWindow.onModifier = { [weak flow] event in
            flow?.welcomeFlagsChanged(code: Int(event.keyCode), flags: UInt64(event.modifierFlags.rawValue),
                                      at: OnboardingClock.now)
        }
        window.delegate = self
        window.title = "Blaaa"
        window.setAccessibilityIdentifier("BlaaaOnboarding")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = Self.minimumSize
        window.contentView = NSHostingView(rootView: OnboardingView(
            flow: flow, model: flow.model, appIcon: appIcon, appURL: appURL,
            revealApp: { [weak self] in
                if let url = self?.appURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            },
            showLoginItems: { SMAppService.openSystemSettingsLoginItems() }
        ))
        window.center()

        flow.openPermission = { [weak self] in self?.openSettings(for: $0) }
        flow.canContinueGuide = { [weak self] in self?.guide?.isAttached == true }
        flow.stopGuide = { [weak self] in self?.stopGuide() }
        flow.returnToWindow = { [weak self] in self?.showWindow() }
        flow.didFinish = { [weak self] in
            self?.hideWindow()
            self?.onFinished()
        }
        flow.model.didChangePermissions = { [weak flow] state in flow?.refresh(state) }
    }

    var isOpen: Bool { flow.isOpen }

    func present(replay: Bool) {
        if flow.isOpen, guide != nil { flow.leaveGuide(); return }
        flow.open(replay: replay)
        showWindow()
    }

    func applicationDidBecomeActive() {
        flow.refresh()
        flow.setKey(window.isKeyWindow)
    }

    func applicationDidResignActive() { flow.setKey(false) }

    func close() {
        flow.close()
        hideWindow()
    }

    func windowDidBecomeKey(_ notification: Notification) { flow.setKey(NSApp.isActive) }
    func windowDidResignKey(_ notification: Notification) { flow.setKey(false) }
    func windowWillClose(_ notification: Notification) { flow.close() }

    private func showWindow(activate: Bool = true) {
        flow.setWindowPresented(true)
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            flow.setKey(window.isKeyWindow && NSApp.isActive)
        } else if !window.isVisible {
            window.orderFront(nil)
        }
    }

    private func hideWindow() {
        flow.setWindowPresented(false)
        window.orderOut(nil)
    }

    private func openSettings(for permission: OnboardingPermission) {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        guard NSWorkspace.shared.open(permission.settingsURL(major: major)) else {
            flow.showManual()
            if let root = URL(string: "x-apple.systempreferences:") { NSWorkspace.shared.open(root) }
            showWindow(activate: false)
            return
        }
        guard permission != .microphone, !flow.manual, let appURL else {
            flow.showManual()
            showWindow(activate: false)
            return
        }
        stopGuide()
        guide = PermissionGuide(permission: permission, icon: appIcon, appURL: appURL,
                                attached: { [weak self] in self?.hideWindow() },
                                manual: { [weak self] in self?.flow.leaveGuide() },
                                unavailable: { [weak self] in
                                    self?.flow.showManual()
                                    self?.showWindow(activate: false)
                                })
        guide?.start()
    }

    private func stopGuide() {
        guide?.stop()
        guide = nil
    }
}

@MainActor private final class OnboardingHostWindow: NSWindow {
    var onModifier: ((NSEvent) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged, isKeyWindow, NSApp.isActive { onModifier?(event) }
        super.sendEvent(event)
    }
}

struct OnboardingAppIcon: View {
    let image: NSImage
    let url: URL?
    let size: CGFloat

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .overlay {
                if let url { AppBundleDragView(url: url, image: image).accessibilityHidden(true) }
            }
            .accessibilityLabel(L10n.text("onboarding.guide.icon"))
    }
}

private struct AppBundleDragView: NSViewRepresentable {
    let url: URL
    let image: NSImage

    func makeNSView(context: Context) -> BundleDragSource { BundleDragSource(url: url, image: image) }
    func updateNSView(_ view: BundleDragSource, context: Context) {}
}

@MainActor private final class BundleDragSource: NSView, NSDraggingSource {
    let url: URL
    let image: NSImage
    private var start: NSPoint?

    init(url: URL, image: NSImage) {
        self.url = url
        self.image = image
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }
    override func mouseUp(with event: NSEvent) { start = nil }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let location = convert(event.locationInWindow, from: nil)
        guard hypot(start.x - location.x, start.y - location.y) >= 4 else { return }
        self.start = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let dragRect = NSRect(x: location.x - bounds.width / 2, y: location.y - bounds.height / 2,
                             width: bounds.width, height: bounds.height)
        item.setDraggingFrame(dragRect, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

struct PermissionGuideView: View {
    let permission: OnboardingPermission
    let appIcon: NSImage
    let appURL: URL?
    let manual: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 2) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BlaaaDots.tint(scheme))
                BlaaaDots(size: 4, spacing: 3).frame(height: 18)
                OnboardingAppIcon(image: appIcon, url: appURL, size: 47)
            }
            .frame(width: 68)
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("onboarding.guide.title", permission.title))
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.text("onboarding.guide.detail"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("onboarding.guide.return"), action: manual)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: scheme == .dark ? 0.132 : 0.976), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(.primary.opacity(contrast == .increased ? 0.35 : 0.15))
        }
    }
}

@MainActor private final class GuidePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor private final class GuideHost: NSHostingView<PermissionGuideView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct PermissionGuidePlacement {
    static func below(_ settings: CGRect, on screen: CGRect, size: CGSize) -> CGRect? {
        let margin: CGFloat = 8
        guard settings.intersects(screen), size.width <= screen.width - 2 * margin else { return nil }
        let y = settings.minY - size.height - margin
        guard y >= screen.minY + margin, y + size.height <= screen.maxY else { return nil }
        let x = min(max(settings.midX - size.width / 2, screen.minX + margin), screen.maxX - size.width - margin)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    static func appKitBounds(_ window: CGRect, screen: CGRect, quartzScreen: CGRect) -> CGRect {
        CGRect(x: screen.minX + window.minX - quartzScreen.minX,
               y: screen.maxY - (window.maxY - quartzScreen.minY),
               width: window.width, height: window.height)
    }
}

@MainActor private final class PermissionGuide {
    private static let size = CGSize(width: 470, height: 120)
    private let panel: GuidePanel
    private let host: GuideHost
    private let attached: () -> Void
    private let unavailable: () -> Void
    private var timer: Timer?
    private var lastFit: TimeInterval = 0

    init(permission: OnboardingPermission, icon: NSImage, appURL: URL, attached: @escaping () -> Void,
         manual: @escaping () -> Void, unavailable: @escaping () -> Void) {
        self.attached = attached
        self.unavailable = unavailable
        host = GuideHost(rootView: PermissionGuideView(permission: permission, appIcon: icon,
                                                       appURL: appURL, manual: manual))
        panel = GuidePanel(contentRect: CGRect(origin: .zero, size: Self.size),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.title = L10n.text("onboarding.guide.title", permission.title)
        panel.setAccessibilityIdentifier("BlaaaPermissionGuide")
    }

    func start() {
        lastFit = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.14, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        hide()
    }

    var isAttached: Bool {
        panel.isVisible && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
    }

    private func track() {
        let now = ProcessInfo.processInfo.systemUptime
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier == "com.apple.systempreferences",
           let pid = front?.processIdentifier, let frame = frameBelowSettings(pid: pid) {
            lastFit = now
            if frame != panel.frame { panel.setFrame(frame, display: true) }
            if !panel.isVisible {
                attached()
                panel.contentView = host
                panel.orderFrontRegardless()
            }
        } else {
            if panel.isVisible { hide() }
            if now - lastFit > 4 { unavailable() }
        }
    }

    private func hide() {
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func frameBelowSettings(pid: pid_t) -> CGRect? {
        // Read only WindowServer geometry for System Settings. This needs neither AX nor a screen capture.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        let rects = windows.compactMap { entry -> CGRect? in
            guard entry[kCGWindowOwnerPID as String] as? pid_t == pid,
                  entry[kCGWindowLayer as String] as? Int == 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 420, rect.height >= 260 else { return nil }
            return rect
        }
        guard let settings = rects.first else { return nil }
        let candidates = NSScreen.screens.compactMap { screen -> (NSScreen, CGRect, CGFloat)? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let quartz = CGDisplayBounds(id.uint32Value)
            let overlap = quartz.intersection(settings)
            guard !overlap.isNull, !overlap.isEmpty else { return nil }
            return (screen, quartz, overlap.width * overlap.height)
        }
        guard let (screen, quartz, _) = candidates.max(by: { $0.2 < $1.2 }) else { return nil }
        let rect = PermissionGuidePlacement.appKitBounds(settings, screen: screen.frame, quartzScreen: quartz)
        return PermissionGuidePlacement.below(rect, on: screen.visibleFrame, size: Self.size)
    }
}

@MainActor final class OnboardingMenuHint {
    private var panel: NSPanel?
    private var hide: Task<Void, Never>?

    func show(near button: NSStatusBarButton) {
        guard let itemWindow = button.window, let screen = itemWindow.screen else { return }
        dismiss()
        let view = NSHostingView(rootView:
            Label(L10n.text("onboarding.hint"), systemImage: "arrow.up")
                .font(.callout.weight(.medium))
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
        )
        let size = view.fittingSize
        let item = itemWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let x = min(max(item.midX - size.width / 2, screen.visibleFrame.minX + 6),
                    screen.visibleFrame.maxX - size.width - 6)
        let panel = GuidePanel(contentRect: CGRect(x: x, y: item.minY - size.height - 6,
                                                   width: size.width, height: size.height),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.contentView = view
        self.panel = panel
        panel.orderFrontRegardless()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.dismiss() }
        }
    }

    func dismiss() {
        hide?.cancel()
        hide = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
