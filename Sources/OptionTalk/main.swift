import AppKit
import SwiftUI
import Combine
import OptionTalkCore
import BlaaaCompanionLink

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    let model: AppModel
    private let firstOnboarding: Bool
    private var onboarding: OnboardingWindow?
    private let onboardingHint = OnboardingMenuHint()
    private lazy var updates = AppUpdater { [weak self] in self?.isUpdateBlocked == true }
    private var isUpdateBlocked: Bool {
        model.busy || model.onboardingVisible || model.pronunciation.isActive ||
            companion.hasPendingInsertion || ClipboardPaste.busy
    }
    private(set) var settingsWindow: SettingsWindow?
    private var previousDictationApp: NSRunningApplication?
    private var returnsToTestField = false
    private var activeAppSubscription: AnyCancellable?
    private var listeningPanel: OverlayPanel!
    var testWindow: NSWindow?
    private(set) weak var testEditor: CompanionTestEditor?
    var statusItem: NSStatusItem!
    private(set) lazy var companion = CompanionReceiver(
        captureCaret: { [weak self] in self?.testEditor?.captureCompanionCaret() },
        captureCompatibilityCaret: {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                return nil
            }
            guard let target = try? InsertionTarget(requireCollapsedCaret: true) else { return nil }
            guard target.validate() else { target.stopObserving(); return nil }
            return target
        },
        permitsClipboardFallback: { AX.allowsCompanionClipboardFallback() },
        store: companionStore,
        allowsInsertion: { [weak self] in
            guard let self else { return false }
            return !model.busy && !model.onboardingVisible
        }
    )
    private var companionSubscription: AnyCancellable?
    private var dictationStatusSubscription: AnyCancellable?
    private let companionToggle = NSMenuItem()
    private let companionPair = NSMenuItem()
    private let companionStatus = NSMenuItem()
    private let companionRememberStatus = NSMenuItem()
    private let companionForget = NSMenuItem()
    private let companionStore: (any RememberedDeviceStore)?
    private let settingsPresentation: (@MainActor (NSWindow) -> Void)?

    init(model: AppModel, firstOnboarding: Bool = false, companionStore: (any RememberedDeviceStore)? = nil,
         settingsPresentation: (@MainActor (NSWindow) -> Void)? = nil) {
        self.model = model
        self.firstOnboarding = firstOnboarding
        self.companionStore = companionStore
        self.settingsPresentation = settingsPresentation
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments
        if arguments.contains("--localization-fixture") {
            configureInterface()
            Task { exit(await LocalizationFixtureCheck.run(self) ? 0 : 1) }
            return
        }
        if arguments.contains("--preload-check") {
            Task {
                await model.checkModel(download: false)
                print(model.modelStatus)
                exit(model.modelReady ? 0 : 1)
            }
            return
        }
        if arguments.count == 4, arguments[1] == "--insertion-fixture", let pid = pid_t(arguments[2]) {
            Task { exit(await InsertionFixtureCheck.run(pid: pid, mode: arguments[3]) ? 0 : 1) }
            return
        }
        if arguments.count >= 5, arguments[1] == "--nano-fixture", let pid = pid_t(arguments[2]) {
            let report = URL(fileURLWithPath: arguments[3])
            let paths = arguments.dropFirst(4).map { URL(fileURLWithPath: $0) }
            Task { exit(await NanoFixtureCheck.run(pid: pid, report: report, audio: paths) ? 0 : 1) }
            return
        }
        if arguments.count == 6, arguments[1] == "--session-fixture", let pid = pid_t(arguments[2]) {
            let report = URL(fileURLWithPath: arguments[3])
            Task { exit(await SessionFixtureCheck.run(pid: pid, report: report, scenario: arguments[4], web: arguments[5] == "web") ? 0 : 1) }
            return
        }
        if arguments.count == 5, arguments[1] == "--companion-fixture", let pid = pid_t(arguments[2]) {
            let report = URL(fileURLWithPath: arguments[3])
            Task { exit(await CompanionFixtureCheck.run(pid: pid, report: report, scenario: arguments[4]) ? 0 : 1) }
            return
        }
        if let index = arguments.firstIndex(of: "--speech-fixture"), arguments.count > index + 1 {
            let url = URL(fileURLWithPath: arguments[index + 1])
            Task { await model.runAudioFixture(url); NSApp.terminate(nil) }
            return
        }
        configureInterface()
        if CommandLine.arguments.contains("--companion-controls-fixture") {
            Task { exit(await CompanionControlsFixtureCheck.run(self) ? 0 : 1) }
            return
        }
        model.replayOnboarding = { [weak self] in self?.presentOnboarding() }
        if firstOnboarding { presentOnboarding() }
        updates.start()
        model.launch()
        companionSubscription = model.$machine.map { $0.phase != .idle }.removeDuplicates().sink { [weak self] busy in
            if busy, self?.model.onboardingVisible == false { self?.companion.invalidateCaret() }
        }
        if CommandLine.arguments.contains("--test-field") || CommandLine.arguments.contains("--button-check") { showTest() }
    }
    func configureInterface() {
        listeningPanel = OverlayPanel(model: model)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        dictationStatusSubscription = model.$status.map { status -> String? in
            [AppModel.clipboardRecoveryStatus, AppModel.unconfirmedClipboardRecoveryStatus].contains(status) ? status : nil
        }.removeDuplicates().sink { [weak self] recovery in
                let message = recovery ?? "Blaaa"
                self?.statusItem.button?.image = NSImage(systemSymbolName: recovery != nil ? "document.on.clipboard" : "waveform",
                                                       accessibilityDescription: message)
                self?.statusItem.button?.toolTip = message
            }
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.text("menu.settings"), action: #selector(showSettings), keyEquivalent: ",")
        let check = menu.addItem(withTitle: UpdateText.string("Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "")
        check.setAccessibilityIdentifier("BlaaaCheckForUpdates")
        installApplicationMenu()
        configureDictionaryAccess(in: menu)
        menu.addItem(withTitle: L10n.text("testField.title"), action: #selector(showTest), keyEquivalent: "")
        let phone = NSMenuItem(title: L10n.text("settings.companion"), action: nil, keyEquivalent: "")
        let phoneMenu = NSMenu(title: phone.title)
        phoneMenu.delegate = self
        companionToggle.action = #selector(toggleCompanion)
        companionPair.title = L10n.text("companion.showCode")
        companionPair.action = #selector(showCompanionCode)
        companionForget.title = L10n.text("companion.forget")
        companionForget.action = #selector(forgetCompanion)
        for item in [companionStatus, companionToggle, companionPair, companionRememberStatus, companionForget] {
            item.target = self
            phoneMenu.addItem(item)
        }
        phone.submenu = phoneMenu
        menu.addItem(phone)
        menu.addItem(.separator()); menu.addItem(withTitle: L10n.text("menu.quit"), action: #selector(quit), keyEquivalent: "q")
        for item in menu.items { item.target = self }; statusItem.menu = menu
        model.showTestField = { [weak self] in self?.showTest() }
        model.openSettings = { [weak self] section in self?.presentSettings(section) }
    }

    private func installApplicationMenu() {
        let mainMenu = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu(title: "Blaaa")
        applicationMenu.addItem(withTitle: L10n.text("menu.settings"), action: #selector(showSettings), keyEquivalent: ",").target = self
        applicationMenu.addItem(withTitle: L10n.text("onboarding.closeWindow"),
                                action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: L10n.text("menu.quit"), action: #selector(quit), keyEquivalent: "q").target = self
        applicationItem.submenu = applicationMenu
        mainMenu.addItem(applicationItem)
        NSApp.mainMenu = mainMenu
    }

    @objc private func checkForUpdates() { updates.check() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(checkForUpdates) else { return true }
        return updates.canCheck && !isUpdateBlocked
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updates.deferTerminationIfNeeded() ? .terminateLater : .terminateNow
    }

    @objc func showSettings() { presentSettings() }

    func presentSettings(_ section: SettingsSection? = nil, dictionary route: DictionaryRoute? = nil) {
        if onboarding?.isOpen == true { presentOnboarding(); return }
        if settingsPresentation == nil { rememberDictationTarget() }
        if settingsWindow == nil {
            let settings = SettingsWindow(model: model, companion: companionControls(inTestWindow: false),
                                          updates: updates) { [weak self] down in
                self?.holdFromSettings(down)
            }
            if settingsPresentation == nil {
                settings.window.center()
                activeAppSubscription = NSWorkspace.shared.notificationCenter
                    .publisher(for: NSWorkspace.didActivateApplicationNotification)
                    .receive(on: RunLoop.main)
                    .sink { [weak self] _ in self?.rememberDictationTarget() }
            }
            settingsWindow = settings
        }
        guard let settingsWindow else { return }
        settingsWindow.navigate(to: section, dictionary: route)
        let window = settingsWindow.window
        if let settingsPresentation {
            settingsPresentation(window)
        } else {
            if window.isMiniaturized { window.deminiaturize(nil) }
            if route != nil {
                NSApp.activate()
            } else {
                NSApp.activate(ignoringOtherApps: section == nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func presentOnboarding() {
        let active = onboarding?.isOpen == true
        let initialLaunch = firstOnboarding && onboarding == nil
        guard active || initialLaunch ||
                (!model.busy && !model.pronunciation.isActive &&
                 !companion.hasPendingInsertion && !ClipboardPaste.busy) else { return }
        onboardingHint.dismiss()
        if onboarding == nil {
            onboarding = OnboardingWindow(flow: OnboardingFlow(model: model)) { [weak self] in
                guard let self, let button = statusItem?.button else { return }
                onboardingHint.show(near: button)
            }
        }
        if !active {
            if !initialLaunch { companion.invalidateCaret() }
            settingsWindow?.window.orderOut(nil)
            testWindow?.orderOut(nil)
        }
        let replay = !firstOnboarding || UserDefaults.standard.bool(forKey: OnboardingPreferences.completed)
        onboarding?.present(replay: replay)
    }

    private func rememberDictationTarget() {
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousDictationApp = frontmost
            returnsToTestField = false
        } else if testWindow?.isKeyWindow == true {
            returnsToTestField = true
        }
    }

    private func holdFromSettings(_ down: Bool) {
        guard !model.onboardingVisible else { return }
        if down, !model.busy {
            // Settings is key for editing. Return focus to the previous input app for
            // this explicit recording action, then capture the actual caret on release.
            if returnsToTestField, let testWindow, testWindow.isVisible {
                testWindow.makeKeyAndOrderFront(nil)
                restoreTestCaret()
            } else if let app = previousDictationApp, !app.isTerminated {
                NSApp.yieldActivation(to: app)
                app.activate()
            }
        }
        model.holdButton(down)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        listeningPanel?.fitOnScreen()
        onboardingHint.dismiss()
    }
    func applicationDidBecomeActive(_ notification: Notification) { onboarding?.applicationDidBecomeActive() }
    func applicationDidResignActive(_ notification: Notification) { onboarding?.applicationDidResignActive() }
    @objc func quit() { NSApp.terminate(nil) }
    func configureDictionaryAccess(in menu: NSMenu) {
        let item = menu.addItem(withTitle: L10n.text("settings.dictionary"), action: #selector(showDictionaryFromMenu), keyEquivalent: "")
        item.target = self
        item.setAccessibilityIdentifier("BlaaaUserDictionaryMenu")
        model.openDictionary = { [weak self] route in self?.showDictionary(route) }
        model.dictionaryIsKey = { [weak self] in self?.settingsWindow?.isDictionaryKey == true }
    }

    @objc func showDictionaryFromMenu() { showDictionary(.browse) }

    func showDictionary(_ route: DictionaryRoute) {
        guard !model.busy else { return }
        presentSettings(.dictionary, dictionary: route)
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        companionStatus.title = companion.status
        companionPair.isHidden = companion.pairingCode == nil
        companionForget.isHidden = !companion.canForget
        companionRememberStatus.title = companion.rememberStatus
        companionRememberStatus.isHidden = companion.rememberStatus.isEmpty
        companionToggle.title = companion.enabled ? L10n.text("companion.turnOff") : L10n.text("companion.turnOn")
    }
    private func companionControls(inTestWindow: Bool) -> CompanionControls {
        CompanionControls(receiver: companion,
                          toggle: { [weak self] in self?.toggleReceiver(inTestWindow: inTestWindow) },
                          showCode: { [weak self] in self?.presentPairingCode(inTestWindow: inTestWindow) },
                          forget: { [weak self] in self?.companion.forgetDevice() })
    }

    @objc private func toggleCompanion() { toggleReceiver(inTestWindow: false) }
    @objc private func showCompanionCode() { presentPairingCode(inTestWindow: false) }
    @objc private func forgetCompanion() { companion.forgetDevice() }

    private func toggleReceiver(inTestWindow: Bool) {
        guard !model.onboardingVisible else { return }
        if companion.enabled {
            companion.stop()
            if inTestWindow { restoreTestCaret() }
        } else {
            do {
                let fixture = CommandLine.arguments.contains("--companion-controls-fixture")
                try companion.start(code: PairingEnrollment.current.generate(), advertise: !fixture)
                if !companion.hasRememberedPhone {
                    presentPairingCode(inTestWindow: inTestWindow)
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = L10n.text("companion.startError")
                alert.informativeText = L10n.text("companion.startRetry")
                alert.addButton(withTitle: L10n.text("action.ok"))
                presentCompanionAlert(alert, inTestWindow: inTestWindow)
            }
        }
    }
    private func presentPairingCode(inTestWindow: Bool) {
        guard !model.onboardingVisible, let code = companion.pairingCode else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("companion.pair")
        alert.informativeText = PairingEnrollment.current.usesLocalPIN
            ? L10n.text("companion.pairPIN")
            : L10n.text("companion.pairNetwork")
        let label = NSTextField(labelWithString: code.display)
        label.font = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        label.sizeToFit()
        alert.accessoryView = label
        let done = alert.addButton(withTitle: L10n.text("action.done"))
        done.setAccessibilityIdentifier("BlaaaPairingDone")
        presentCompanionAlert(alert, inTestWindow: inTestWindow)
    }

    private func presentCompanionAlert(_ alert: NSAlert, inTestWindow: Bool) {
        if let window = testWindow, inTestWindow || window.isKeyWindow {
            guard window.attachedSheet == nil else { return }
            let selection = testEditor?.selectedRange()
            alert.beginSheetModal(for: window) { [weak self] _ in
                self?.restoreTestCaret(selection: selection)
            }
        } else if let window = settingsWindow?.window, window.isKeyWindow {
            guard window.attachedSheet == nil else { return }
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func restoreTestCaret(selection: NSRange? = nil) {
        guard let window = testWindow, window.isVisible, let editor = testEditor else { return }
        window.makeFirstResponder(editor)
        if let selection { editor.setSelectedRange(selection) }
    }
    @objc func showTest() {
        guard !model.onboardingVisible else { presentOnboarding(); return }
        model.cancel(L10n.text("testField.opened"))
        if testWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 394), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = L10n.text("testField.window"); window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 395, height: 300)
            let scroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: 520, height: 260)); scroll.autoresizingMask = [.width, .height]; scroll.hasVerticalScroller = true
            scroll.frame.size.height = 215
            let text = CompanionTestEditor(frame: scroll.bounds); text.isRichText = false; text.font = .systemFont(ofSize: 18)
            text.string = L10n.text("testField.prompt") + "\n"; text.setAccessibilityIdentifier("OptionTalkDedicatedTestField")
            text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
            testEditor = text
            scroll.documentView = text; window.contentView?.addSubview(scroll); window.center(); testWindow = window
            let check = NSButton(title: L10n.text("testField.axCheck"), target: self, action: #selector(checkDedicatedTarget))
            check.frame = NSRect(x: 20, y: 250, width: 520, height: 30); check.autoresizingMask = [.width, .minYMargin]
            window.contentView?.addSubview(check)
            let phone = NSHostingView(rootView: companionControls(inTestWindow: true))
            phone.sizingOptions = []
            phone.frame = NSRect(x: 20, y: 284, width: 520, height: 92)
            phone.autoresizingMask = [.width, .minYMargin]
            window.contentView?.addSubview(phone)
        }
        NSApp.activate(ignoringOtherApps: true); testWindow?.makeKeyAndOrderFront(nil)
        restoreTestCaret()
    }
    @objc func checkDedicatedTarget() {
        guard !model.onboardingVisible else { return }
        guard let window = testWindow, let field = testEditor else { return }
        model.cancel(L10n.text("testField.axStart"))
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
            Task { @MainActor in
                do {
                    let target = try InsertionTarget()
                    defer { target.stopObserving() }
                    guard target.pid == ProcessInfo.processInfo.processIdentifier,
                          AX.get(target.element, kAXIdentifierAttribute) as? String == "OptionTalkDedicatedTestField" else {
                        throw TalkError(L10n.text("testField.axFocus"))
                    }
                    let details = AX.describe(target.element)
                    target.stopObserving()
                    let marker = L10n.text("testField.axMarker")
                    guard case .inserted = await target.insert(marker, allowPaste: false),
                          field.string.hasSuffix(marker) else {
                        throw TalkError(L10n.text("testField.axVerify"))
                    }
                    model.reportDedicatedCheck(L10n.text("testField.axPass", details), passed: true)
                } catch { model.reportDedicatedCheck(L10n.text("testField.axFail", error.localizedDescription), passed: false) }
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        onboardingHint.dismiss()
        onboarding?.close()
        companion.stop()
        model.shutdown()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let fixture = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") && $0.hasSuffix("-fixture") }
    let delegate: AppDelegate
    if CommandLine.arguments.contains("--localization-fixture") {
        guard let preferences = UserDefaults(suiteName: "Blaaa.LocalizationFixture.\(UUID())") else { exit(1) }
        let model = AppModel(preferences: preferences, useNano: false, recordingCue: { _ in })
        delegate = AppDelegate(model: model, companionStore: LocalizationFixtureCheck.EmptyStore())
    } else {
        let defaults = UserDefaults.standard
        let first = !fixture && OnboardingPreferences.shouldPresent(
            defaults, domain: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName,
            priorAppData: FileManager.default.fileExists(atPath: DictionaryStore.localURL.path),
            permissions: AppModel.systemPermissions()
        )
        delegate = AppDelegate(model: AppModel(dictionaryURL: fixture ? nil : DictionaryStore.localURL,
                                               preferences: defaults, firstOnboarding: first),
                               firstOnboarding: first)
    }
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
}
