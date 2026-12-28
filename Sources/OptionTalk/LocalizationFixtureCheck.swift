import AppKit
import BlaaaCompanionLink

@MainActor enum LocalizationFixtureCheck {
    struct EmptyStore: RememberedDeviceStore {
        func load() throws -> RememberedDevice? { nil }
        func save(_ device: RememberedDevice) throws {}
        func remove() throws {}
    }

    static func run(_ app: AppDelegate) async -> Bool {
        let arguments = CommandLine.arguments
        let bundle = Bundle.main
        let language = bundle.preferredLocalizations.first
        let korean = language == "ko"
        let expectsFallback = arguments.contains("--expect-missing-translation")
        let settings = korean && !expectsFallback ? "설정…" : "Settings…"
        let correctionCount = korean ? "사전 적용 12곳" : "Dictionary matches: 12"
        let recovery = korean ? "클립보드에 복사했습니다. ⌘V로 붙여넣으세요." : "Copied to clipboard. Press ⌘V to paste."
        let pronunciation = korean ? "Demo%Kit, 발음 데모킷" : "Demo%Kit, pronunciations: 데모킷"
        let query = korean ? "클립보드 붙여넣기" : "clipboard paste"
        let results = SettingsSearchResult.find(query, hasTranscript: false, hasCorrections: false)
        let deviceControl = L10n.accessibilityPermissionKey == "permissions.deviceControl"
        let koreanPermission = deviceControl ? "기기 제어 및 데이터 접근" : "손쉬운 사용"
        let englishPermission = deviceControl ? "Device Control and Data Access" : "Accessibility"
        let koreanPermissionAvailable = korean && !arguments.contains("--expect-missing-permission-translation")
        let permissionTitle = koreanPermissionAvailable ? koreanPermission : englishPermission
        let permissionResults = SettingsSearchResult.find(permissionTitle, hasTranscript: false, hasCorrections: false)
        let usageKeys = ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription", "NSLocalNetworkUsageDescription"]
        let localUsage = bundle.localizedInfoDictionary ?? [:]
        let originalStatus = app.model.status
        app.model.status = AppModel.clipboardRecoveryStatus
        let recoveryTooltip = app.statusItem.button?.toolTip
        app.model.status = originalStatus

        guard bundle.bundleURL.pathExtension == "app",
              bundle.developmentLocalization == "en",
              Set(bundle.localizations) == ["en", "ko"],
              language == "en" || korean,
              let settingsItem = app.statusItem.menu?.items.first,
              settingsItem.title == settings, settingsItem.keyEquivalent == ",",
              NSApp.mainMenu?.items.first?.submenu?.items.first?.keyEquivalent == ",",
              recoveryTooltip == recovery,
              L10n.text("transcript.correctionCount", Int64(12)) == correctionCount,
              L10n.text("dictionary.entryAX", "Demo%Kit", "데모킷") == pronunciation,
              L10n.text("fixture.missing.key") == "fixture.missing.key",
              results.first?.destination.group == .insertion,
              results.first?.title == (korean ? "웹 입력 호환" : "Web Input Compatibility"),
              app.model.accessibilityLabel == permissionTitle,
              permissionResults.contains(where: { $0.title == permissionTitle && $0.destination.group == .permissions }),
              L10n.text("permissions.microphone") == (korean ? "마이크" : "Microphone"),
              L10n.text("permissions.inputMonitoring") == (korean ? "입력 모니터링" : "Input Monitoring"),
              SettingsSearchResult.find("absent setting", hasTranscript: false, hasCorrections: false).isEmpty,
              app.model.locale == "ko-KR",
              usageKeys.allSatisfy({ key in
                  guard let description = localUsage[key] as? String, !description.isEmpty else { return false }
                  return korean == description.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
              }) else {
            print("FAIL localization: \(language ?? "none"), menu=\(app.statusItem.menu?.items.first?.title ?? "none"), usageKeys=\(localUsage.keys.sorted())")
            return false
        }

        print("PASS bundle=\(language ?? "none"); menu=\(settings); permission=\(permissionTitle); format=\(correctionCount); search=\(results.map(\.title)); dictation locale=\(app.model.locale)")
        for key in usageKeys { print("\(key)=\(localUsage[key] ?? "")") }

        guard let index = arguments.firstIndex(of: "--localization-screenshots"),
              arguments.indices.contains(index + 1) else { return true }
        let destination = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)

        app.showSettings()
        guard let settingsWindow = app.settingsWindow else { return false }
        let window = settingsWindow.window
        window.setContentSize(window.contentMinSize)
        do {
            try await capture(window, into: destination.appendingPathComponent("settings-\(language ?? "en").png"))
            settingsWindow.navigation.query = query
            try await capture(window, into: destination.appendingPathComponent("search-\(language ?? "en").png"))
            settingsWindow.navigation.query = deviceControl
                ? (koreanPermissionAvailable ? "기기 제어" : "Device Control")
                : permissionTitle
            try await capture(window, into: destination.appendingPathComponent("permissions-search-\(language ?? "en").png"))
            settingsWindow.navigation.open(.init(section: .permissions))
            try await capture(window, into: destination.appendingPathComponent("permissions-\(language ?? "en").png"))
            window.close()
            app.showDictionary(.browse)
            guard settingsWindow === app.settingsWindow, settingsWindow.navigation.showsDictionary else { return false }
            try await capture(window, into: destination.appendingPathComponent("dictionary-\(language ?? "en").png"))
            window.close()
            return true
        } catch {
            print("FAIL localization screenshot: \(error.localizedDescription)")
            return false
        }
    }

    private static func capture(_ window: NSWindow, into url: URL) async throws {
        try await Task.sleep(for: .milliseconds(200))
        guard let view = window.contentView else { throw CocoaError(.fileWriteUnknown) }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }
}
