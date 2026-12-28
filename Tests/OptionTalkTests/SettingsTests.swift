import AppKit
import BlaaaCompanionLink
import XCTest
@testable import OptionTalk

@MainActor final class SettingsTests: XCTestCase {
    func testSearchIndexesRealControlsAndHidesUnavailableTranscriptActions() {
        func search(_ query: String, transcript: Bool = false, corrections: Bool = false) -> [SettingsSearchResult] {
            SettingsSearchResult.find(query, hasTranscript: transcript, hasCorrections: corrections)
        }
        XCTAssertTrue(search("   웹   ").contains { $0.destination.group == .insertion })
        XCTAssertEqual(search("clipboard paste").first?.destination.group, .insertion)
        XCTAssertEqual(search("오른쪽 Option").first?.destination.group, .shortcut)
        XCTAssertTrue(search("pairing code").contains { $0.destination.group == .companion })
        XCTAssertTrue(search("software update").contains { $0.destination.section == .updates })
        XCTAssertTrue(search("업데이트 자동 확인").contains { $0.destination.section == .updates })
        XCTAssertEqual(search("user dictionary").first?.destination.section, .dictionary)
        XCTAssertEqual(search("사용자 사전").first?.destination.section, .dictionary)
        XCTAssertTrue(search("사전에 추가").isEmpty)
        XCTAssertEqual(search("사전에 추가", transcript: true).first?.destination.group, .session)
        XCTAssertTrue(search("원문", transcript: true).isEmpty)
        XCTAssertEqual(search("원문", transcript: true, corrections: true).first?.destination.group, .session)
        XCTAssertTrue(search("    ").isEmpty)
        XCTAssertTrue(search("payment account").isEmpty)
    }

    func testUpdaterStaysUnavailableWithoutReleaseConfiguration() {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil else {
            XCTFail("This fixture requires an unconfigured test host.")
            return
        }
        let updater = AppUpdater(isBusy: { false })
        updater.start()
        updater.check()
        XCTAssertFalse(updater.available)
        XCTAssertFalse(updater.canCheck)
        XCTAssertFalse(updater.checksAutomatically)
    }

    func testPermissionSearchUsesTheSameLabelAsTheSettingsPage() {
        let model = AppModel(useNano: false)
        for query in ["Device Control and Data Access", "기기 제어 및 데이터 접근", "Accessibility", "손쉬운 사용", "접근성"] {
            let results = SettingsSearchResult.find(query, hasTranscript: false, hasCorrections: false)
            XCTAssertTrue(results.contains { $0.destination.group == .permissions && $0.title == model.accessibilityLabel },
                          "Expected the system permission row for \(query)")
        }
    }

    func testSearchNavigationBackForwardAndBranching() {
        let navigation = SettingsNavigation()
        let microphone = SettingsDestination(section: .permissions, group: .permissions)
        let models = SettingsDestination(section: .models)
        navigation.query = "마이크"
        navigation.open(microphone)
        XCTAssertEqual(navigation.destination, microphone)
        XCTAssertTrue(navigation.query.isEmpty)
        navigation.open(models)
        navigation.open(models)
        navigation.back()
        XCTAssertEqual(navigation.destination, microphone)
        navigation.forward()
        XCTAssertEqual(navigation.destination, models)
        navigation.back()
        navigation.open(.init(section: .dictionary))
        XCTAssertFalse(navigation.canGoForward)
        XCTAssertTrue(navigation.showsDictionary)
        navigation.query = "permission"
        XCTAssertFalse(navigation.showsDictionary)
        navigation.back()
        navigation.back()
        XCTAssertEqual(navigation.destination.section, .dictation)
        XCTAssertFalse(navigation.canGoBack)
    }

    func testHistoryToolbarFitsBesideTrafficLightsAtMinimumWindowSize() throws {
        _ = NSApplication.shared
        let preferences = try XCTUnwrap(UserDefaults(suiteName: "settings-fixture.\(UUID())"))
        let model = AppModel(preferences: preferences, useNano: false, recordingCue: { _ in })
        let delegate = AppDelegate(model: model, companionStore: EmptySettingsCompanionStore(), settingsPresentation: { _ in })
        delegate.showSettings()
        let window = try XCTUnwrap(delegate.settingsWindow?.window)
        defer { window.close() }
        let minimum = NSSize(width: 640, height: 450)
        XCTAssertEqual(window.contentMinSize, minimum)
        window.setContentSize(minimum)
        let chrome = try XCTUnwrap(window.contentView?.superview)
        chrome.layoutSubtreeIfNeeded()
        let history = try XCTUnwrap(window.toolbar?.items.first?.view)
        let zoom = try XCTUnwrap(window.standardWindowButton(.zoomButton))
        let historyFrame = history.convert(history.bounds, to: chrome)
        let zoomFrame = zoom.convert(zoom.bounds, to: chrome)
        XCTAssertGreaterThan(historyFrame.minX, zoomFrame.maxX)
        XCTAssertLessThan(historyFrame.maxX, minimum.width * 0.29)
        XCTAssertEqual(historyFrame.midY, zoomFrame.midY, accuracy: 1)
        XCTAssertGreaterThan(chrome.bounds.maxY - historyFrame.maxY, 10)
        XCTAssertGreaterThan(historyFrame.minY, window.contentLayoutRect.maxY)
        XCTAssertFalse(window.isVisible)
    }

    func testExistingPreferenceKeysAreLoadedAndWrittenInIsolatedDomain() throws {
        let domain = "settings-fixture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.setPersistentDomain(["optionSide": "right", "locale": "en-US", "allowPaste": true, "useNano": false],
                                     forName: domain)
        let model = AppModel(preferences: defaults, loadNano: { nil })
        defer { model.shutdown() }
        XCTAssertEqual(model.shortcut, .right)
        XCTAssertEqual(model.locale, "en-US")
        XCTAssertTrue(model.allowPaste)
        XCTAssertFalse(model.useNano)
        model.preparingModel = true
        model.shortcut = .left
        model.locale = "ko-KR"
        model.allowPaste = false
        model.useNano = true
        let reopened = AppModel(preferences: defaults)
        defer { reopened.shutdown() }
        XCTAssertEqual(reopened.shortcut, .left)
        XCTAssertEqual(reopened.locale, "ko-KR")
        XCTAssertFalse(reopened.allowPaste)
        XCTAssertTrue(reopened.useNano)
    }

    func testNativeMenuShortcutAndReopeningReuseOneSettingsWindow() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let delegate = AppDelegate(model: AppModel(useNano: false), companionStore: EmptySettingsCompanionStore())
        delegate.configureInterface()
        defer {
            delegate.settingsWindow?.window.close()
            NSStatusBar.system.removeStatusItem(delegate.statusItem)
            app.mainMenu = previousMenu
            delegate.model.shutdown()
        }
        let menu = try XCTUnwrap(delegate.statusItem.menu)
        XCTAssertEqual(menu.items.map(\.title), [L10n.text("menu.settings"), UpdateText.string("Check for Updates…"),
                                              L10n.text("settings.dictionary"), L10n.text("testField.title"),
                                              L10n.text("settings.companion"), "", L10n.text("menu.quit")])
        let updateItem = try XCTUnwrap(menu.items.first { $0.title == UpdateText.string("Check for Updates…") })
        XCTAssertFalse(delegate.validateMenuItem(updateItem), "Unconfigured builds cannot check for updates")
        XCTAssertNil(delegate.settingsWindow)
        let settingsItem = try XCTUnwrap(menu.items.first)
        XCTAssertTrue(app.sendAction(try XCTUnwrap(settingsItem.action), to: settingsItem.target, from: settingsItem))
        let window = try XCTUnwrap(delegate.settingsWindow?.window)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(window is NSPanel)
        XCTAssertEqual(window.contentMinSize, NSSize(width: 640, height: 450))

        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: ",", charactersIgnoringModifiers: ",",
                                                  isARepeat: false, keyCode: 43))
        XCTAssertTrue(try XCTUnwrap(app.mainMenu).performKeyEquivalent(with: event))
        XCTAssertTrue(delegate.settingsWindow?.window === window)
        window.close()
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(try XCTUnwrap(app.mainMenu).performKeyEquivalent(with: event))
        XCTAssertTrue(delegate.settingsWindow?.window === window)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(app.windows.filter { $0.isVisible && $0.title == window.title }.count, 1)
        XCTAssertFalse(app.windows.contains { $0.isVisible && $0 is OverlayPanel })
    }
}

@MainActor private struct EmptySettingsCompanionStore: RememberedDeviceStore {
    func load() throws -> RememberedDevice? { nil }
    func save(_ device: RememberedDevice) throws {}
    func remove() throws {}
}
