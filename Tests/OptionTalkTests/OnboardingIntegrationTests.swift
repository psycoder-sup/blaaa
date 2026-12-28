import AppKit
import OptionTalkCore
import SwiftUI
@testable import OptionTalk
import XCTest

@MainActor final class OnboardingIntegrationTests: XCTestCase {
    func testLaunchUpgradesAndProgress() async throws {
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        let defaults = fixture.defaults
        let noAccess = fixture.permissions
        XCTAssertTrue(OnboardingPreferences.shouldPresent(defaults, domain: fixture.domain, priorAppData: false, permissions: noAccess))
        XCTAssertFalse(OnboardingPreferences.shouldPresent(defaults, domain: fixture.domain, priorAppData: true, permissions: noAccess))
        XCTAssertFalse(OnboardingPreferences.shouldPresent(defaults, domain: fixture.domain, priorAppData: false, permissions: .init(
            microphone: false, accessibility: false, inputMonitoring: true)))
        defaults.register(defaults: ["SUEnableAutomaticChecks": true])
        XCTAssertTrue(OnboardingPreferences.shouldPresent(defaults, domain: fixture.domain, priorAppData: false, permissions: noAccess))

        for (key, value) in ["locale": "ko-KR", "allowPaste": false, "useNano": true, "optionSide": "right"] as [String: Any] {
            defaults.set(value, forKey: key)
            XCTAssertFalse(OnboardingPreferences.shouldPresent(defaults, domain: fixture.domain, priorAppData: false, permissions: noAccess), key)
            defaults.removeObject(forKey: key)
        }
        let upgraded = AppModel(preferences: defaults, loadNano: { nil }, recordingCue: { _ in })
        XCTAssertTrue(upgraded.useNano)
        XCTAssertEqual(upgraded.locale, "ko-KR")
        upgraded.shutdown()

        fixture.flow.open(replay: false)
        fixture.flow.next()
        XCTAssertEqual(fixture.flow.step, .permissions)
        fixture.flow.close()
        XCTAssertTrue(OnboardingPreferences.shouldPresent(defaults, domain: fixture.domain, priorAppData: true, permissions: noAccess))
        fixture.flow.open(replay: false)
        XCTAssertEqual(fixture.flow.step, .permissions)
        XCTAssertEqual(fixture.model.onboardingInput, .paused)
        XCTAssertEqual(OnboardingLanguage.preferred(in: ["fr-FR", "ko-KR", "en-GB"]), .korean)
        XCTAssertEqual(OnboardingLanguage.preferred(in: ["en-GB", "ko-KR"]), .english)
        XCTAssertEqual(OnboardingLanguage.preferred(in: ["fr-FR"]), .english)
        for query in ["Replay Setup", "설정 안내 다시 보기"] {
            let results = SettingsSearchResult.find(query, hasTranscript: false, hasCorrections: false, hasOnboarding: true)
            XCTAssertEqual(results.first?.destination, .init(section: .permissions, group: .onboarding))
        }
    }

    func testPermissionOrderDenialManualFallbackAndAutomaticReturn() async throws {
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        let flow = fixture.flow
        flow.open(replay: false)
        flow.next()
        XCTAssertEqual(flow.nextPermission, .microphone)
        fixture.press(true)
        fixture.press(false)
        XCTAssertTrue(fixture.sessions.isEmpty)

        flow.allow(.inputMonitoring)
        XCTAssertTrue(fixture.settings.isEmpty)
        flow.allow(.microphone)
        try await until { fixture.microphoneRequests == 1 && !flow.requestingMicrophone }
        XCTAssertEqual(flow.microphone, .denied)
        XCTAssertEqual(flow.step, .permissions)
        flow.allow(.microphone)
        XCTAssertEqual(fixture.settings, [.microphone])
        XCTAssertTrue(flow.manual)
        flow.checkAgain()
        XCTAssertTrue(flow.rechecked)
        XCTAssertEqual(flow.nextPermission, .microphone)

        fixture.permissions = .init(microphone: true, accessibility: false, inputMonitoring: false)
        flow.refresh()
        XCTAssertEqual(flow.nextPermission, .inputMonitoring)
        XCTAssertEqual(fixture.returned, 1)
        flow.allow(.inputMonitoring)
        XCTAssertEqual(flow.guiding, .inputMonitoring)
        XCTAssertFalse(flow.manual)
        flow.leaveGuide()
        XCTAssertTrue(flow.manual)
        flow.allow(.inputMonitoring)
        XCTAssertTrue(flow.manual)
        flow.refresh()
        XCTAssertEqual(flow.nextPermission, .inputMonitoring)
        fixture.permissions = .init(microphone: true, accessibility: false, inputMonitoring: true)
        flow.refresh()
        XCTAssertEqual(flow.nextPermission, .accessibility)
        flow.allow(.accessibility)
        fixture.permissions = Self.granted
        flow.refresh()
        XCTAssertEqual(flow.step, .language)
        XCTAssertNil(flow.guiding)
        XCTAssertFalse(flow.manual)
        XCTAssertEqual(fixture.returned, 4)

        for permission in OnboardingPermission.allCases {
            XCTAssertTrue(permission.settingsURL(major: 27).absoluteString.contains("com.apple.settings.PrivacySecurity.extension?"))
            XCTAssertTrue(permission.settingsURL(major: 12).absoluteString.contains("com.apple.preference.security?"))
        }
    }

    func testAttachedGuideChangesPaneOnlyAfterAuthorizationCheck() async throws {
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        let flow = fixture.flow
        fixture.permissions = .init(microphone: true, accessibility: false, inputMonitoring: false)
        flow.canContinueGuide = { true }
        flow.open(replay: false)
        flow.next()
        flow.allow(.inputMonitoring)
        flow.refresh()
        XCTAssertEqual(fixture.settings, [.inputMonitoring])
        XCTAssertEqual(fixture.returned, 0)

        fixture.permissions = .init(microphone: true, accessibility: false, inputMonitoring: true)
        flow.refresh()
        XCTAssertEqual(fixture.settings, [.inputMonitoring, .accessibility])
        XCTAssertEqual(flow.guiding, .accessibility)
        XCTAssertEqual(fixture.returned, 0)

        fixture.permissions = Self.granted
        flow.refresh()
        XCTAssertEqual(flow.step, .language)
        XCTAssertNil(flow.guiding)
        XCTAssertEqual(fixture.returned, 1)
    }

    func testModelDownloadRetryAndInterruptedPreparation() async throws {
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        let flow = fixture.flow
        fixture.permissions = Self.granted
        fixture.modelAvailable = false
        fixture.modelFailure = true
        fixture.openLanguage()
        try await until { flow.modelState == .notInstalled }
        XCTAssertFalse(flow.canAdvance)
        flow.chooseLanguage(.korean)
        try await until { flow.modelState == .notInstalled }
        flow.prepare(download: true)
        try await until { flow.download?.fractionCompleted == 0.4 }
        XCTAssertEqual(flow.modelState, .downloading)
        XCTAssertFalse(flow.canAdvance)
        try await until { flow.modelState == .failed }
        XCTAssertFalse(flow.canAdvance)

        fixture.modelFailure = false
        fixture.modelAvailable = true
        flow.prepare(download: true)
        try await until { flow.modelState == .ready }
        XCTAssertTrue(flow.canAdvance)
        XCTAssertEqual(fixture.modelRequests.last?.language, .korean)
        XCTAssertEqual(fixture.modelRequests.filter(\.download).count, 2)
        flow.next()
        XCTAssertEqual(flow.step, .playground)
        flow.close()

        fixture.modelAvailable = false
        flow.open(replay: false)
        try await until { flow.step == .language && flow.modelState == .notInstalled }
        flow.prepare(download: true)
        try await until { flow.download != nil }
        flow.close()
        fixture.modelAvailable = true
        flow.open(replay: false)
        try await until { flow.modelState == .ready }
        XCTAssertEqual(flow.step, .language)
        XCTAssertNil(flow.download)
    }

    func testPracticeUsesOptionAndNeverConsultsDeliveryOrClipboard() async throws {
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        let flow = fixture.flow
        fixture.permissions = Self.granted
        fixture.model.shortcut = .right
        fixture.model.publishFinalTranscript("Earlier dictation")
        try await fixture.openPractice()

        fixture.model.holdButton(true)
        fixture.model.holdButton(false)
        XCTAssertTrue(fixture.sessions.isEmpty)
        fixture.press(true, side: .left)
        fixture.press(false, side: .left)
        XCTAssertTrue(fixture.sessions.isEmpty)

        let empty = try await fixture.releasePractice()
        empty.complete(" \n ")
        try await until { !fixture.model.busy }
        XCTAssertTrue(fixture.model.error)
        XCTAssertNil(fixture.model.practiceResult)
        XCTAssertFalse(flow.canAdvance)
        fixture.model.resetPractice()

        let failure = try await fixture.releasePractice()
        failure.fail()
        try await until { !fixture.model.busy }
        XCTAssertTrue(fixture.model.error)
        XCTAssertFalse(flow.canAdvance)

        let speech = try await fixture.releasePractice()
        XCTAssertEqual(speech.locale, flow.language.rawValue)
        speech.complete("  A different sentence from the sample.  ")
        try await until { !fixture.model.busy }
        XCTAssertEqual(fixture.model.practiceResult, "A different sentence from the sample.")
        XCTAssertEqual(fixture.model.text, "Earlier dictation")
        XCTAssertTrue(flow.canAdvance)
        XCTAssertEqual(fixture.targetReads, 0)
        XCTAssertEqual(fixture.recoveryChecks, 0)
        XCTAssertEqual(fixture.clipboard.accesses, 0)
    }

    func testFocusLossCloseAndLateFinalizationCannotEscapeTrial() async throws {
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        let flow = fixture.flow
        fixture.permissions = Self.granted
        try await fixture.openPractice()
        let interrupted = try await fixture.releasePractice()
        flow.setKey(false)
        interrupted.complete("Delayed while unfocused")
        flow.setKey(true)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(fixture.model.practiceResult)

        fixture.press(true)
        try await until { fixture.model.recording }
        flow.close()
        fixture.press(false)
        XCTAssertEqual(fixture.sessions.last?.finishes, 0)
        XCTAssertEqual(fixture.model.onboardingInput, .closed)
        flow.open(replay: false)
        try await until { flow.modelState == .ready }
        flow.setKey(true)
        let late = try await fixture.releasePractice()
        flow.close()
        flow.open(replay: true)
        late.complete("Delayed after replay opened")
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(flow.step, .welcome)
        XCTAssertNil(fixture.model.practiceResult)
        XCTAssertEqual(fixture.targetReads, 0)
        XCTAssertEqual(fixture.clipboard.accesses, 0)
        XCTAssertEqual(fixture.recoveryChecks, 0)

        flow.close()
        fixture.press(true)
        try await until { fixture.model.recording }
        XCTAssertTrue(fixture.model.showsDictationIndicator)
        fixture.press(false)
        try await until { fixture.sessions.last?.finishes == 1 }
        XCTAssertEqual(fixture.targetReads, 1)
        XCTAssertGreaterThan(fixture.clipboard.accesses, 0)
        fixture.sessions.last?.complete("Normal dictation")
        try await until { !fixture.model.busy }
        XCTAssertEqual(fixture.model.text, "Normal dictation")
    }

    func testCompletionRevalidatesAndReplayLeavesSettingsAlone() async throws {
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        fixture.permissions = Self.granted
        let flow = fixture.flow
        try await fixture.openPractice()
        let first = try await fixture.releasePractice()
        first.complete("Practice worked")
        try await until { flow.canAdvance }
        flow.next()
        XCTAssertEqual(flow.step, .ready)
        XCTAssertEqual(fixture.loginRequests, 0)
        fixture.loginFailure = true
        flow.startAtLogin()
        XCTAssertEqual(flow.login, .failed)
        fixture.loginFailure = false
        flow.startAtLogin()
        XCTAssertEqual(flow.login, .approval)
        XCTAssertEqual(fixture.loginRequests, 2)

        flow.close()
        flow.open(replay: false)
        try await until { flow.modelState == .ready }
        XCTAssertEqual(flow.step, .ready)
        XCTAssertTrue(flow.canAdvance)
        fixture.permissions = .init(microphone: true, accessibility: false, inputMonitoring: true)
        flow.next()
        XCTAssertEqual(flow.step, .permissions)
        XCTAssertFalse(fixture.defaults.bool(forKey: OnboardingPreferences.completed))

        fixture.permissions = Self.granted
        flow.refresh()
        try await until { flow.modelState == .ready }
        flow.next()
        flow.setKey(true)
        let retry = try await fixture.releasePractice()
        retry.complete("New practice")
        try await until { flow.canAdvance }
        flow.next()
        flow.next()
        XCTAssertFalse(flow.isOpen)
        XCTAssertTrue(fixture.defaults.bool(forKey: OnboardingPreferences.completed))
        XCTAssertEqual(fixture.defaults.string(forKey: "locale"), flow.language.rawValue)
        XCTAssertFalse(fixture.defaults.bool(forKey: "useNano"))
        XCTAssertFalse(OnboardingPreferences.shouldPresent(fixture.defaults, domain: fixture.domain,
                                                           priorAppData: true, permissions: Self.granted))

        fixture.model.locale = "ko-KR"
        fixture.model.useNano = true
        try await fixture.openPractice(replay: true, language: .english)
        flow.close()
        flow.open(replay: true)
        try await until { flow.modelState == .ready }
        XCTAssertEqual(flow.step, .playground)
        XCTAssertEqual(flow.language, .english)
        flow.setKey(true)
        let replay = try await fixture.releasePractice()
        replay.complete("Replay works")
        try await until { flow.canAdvance }
        flow.next()
        flow.next()
        XCTAssertEqual(fixture.model.locale, "ko-KR")
        XCTAssertTrue(fixture.model.useNano)
        XCTAssertNil(fixture.defaults.object(forKey: OnboardingPreferences.replayStep))
        XCTAssertEqual(fixture.loginRequests, 2)
    }

    func testPermissionGuidePositionFollowsDisplaysAndAvoidsCoveringSettings() async {
        let leftQuartz = CGRect(x: -1000, y: 100, width: 1000, height: 800)
        let leftAppKit = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let settings = PermissionGuidePlacement.appKitBounds(CGRect(x: -950, y: 160, width: 520, height: 410),
                                                             screen: leftAppKit, quartzScreen: leftQuartz)
        XCTAssertEqual(settings, CGRect(x: -950, y: 330, width: 520, height: 410))
        let size = CGSize(width: 470, height: 114)
        let panel = PermissionGuidePlacement.below(settings, on: leftAppKit, size: size)
        XCTAssertEqual(panel?.maxY, settings.minY - 8)
        XCTAssertEqual(panel?.midX, settings.midX)
        XCTAssertNil(PermissionGuidePlacement.below(settings.offsetBy(dx: 0, dy: -290), on: leftAppKit, size: size))
    }

    func testWelcomeOptionDemoRespondsLocallyAndClearsOnBlur() async throws {
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        let flow = fixture.flow
        fixture.model.shortcut = .right
        let side = OptionSide.right
        let down = 0x80000 | side.deviceMask
        flow.open(replay: false)
        XCTAssertFalse(flow.isWindowPresented)
        flow.setWindowPresented(true)
        flow.setKey(true)
        XCTAssertNil(flow.artworkPausedAt)
        flow.welcomeFlagsChanged(code: OptionSide.left.keyCode,
                                 flags: 0x80000 | OptionSide.left.deviceMask, at: 0)
        XCTAssertEqual(flow.welcomeDemo, .idle)
        XCTAssertEqual(flow.welcomeDemo.levels(at: 0, reduceMotion: false), Array(repeating: 0, count: 7))
        flow.welcomeFlagsChanged(code: side.keyCode, flags: down, at: 1)
        XCTAssertEqual(flow.welcomeDemo, .held(since: 1))
        let levels = flow.welcomeDemo.levels(at: 1.2, reduceMotion: false)
        XCTAssertEqual(levels.count, 7)
        XCTAssertTrue(levels.allSatisfy { (0...1).contains($0) })
        XCTAssertNotEqual(levels, flow.welcomeDemo.levels(at: 1.5, reduceMotion: false))
        XCTAssertEqual(flow.welcomeDemo.levels(at: 1.2, reduceMotion: true),
                       flow.welcomeDemo.levels(at: 1.5, reduceMotion: true))
        flow.welcomeFlagsChanged(code: side.keyCode, flags: 0, at: 2)
        XCTAssertEqual(flow.welcomeDemo, .released)
        flow.welcomeFlagsChanged(code: side.keyCode, flags: down, at: 3)
        flow.setKey(false)
        XCTAssertNotNil(flow.artworkPausedAt)
        flow.welcomeFlagsChanged(code: side.keyCode, flags: 0, at: 4)
        XCTAssertEqual(flow.welcomeDemo, .idle)
        flow.setKey(true)
        flow.toggleWelcomeDemo(at: 5)
        flow.toggleWelcomeDemo(at: 6)
        XCTAssertEqual(flow.welcomeDemo, .released)
        XCTAssertEqual(fixture.model.onboardingInput, .paused)
        XCTAssertTrue(fixture.sessions.isEmpty)
        XCTAssertEqual(fixture.clipboard.accesses, 0)
        flow.next()
        flow.welcomeFlagsChanged(code: side.keyCode, flags: down, at: 7)
        XCTAssertEqual(flow.welcomeDemo, .idle)
        flow.setWindowPresented(false)
        XCTAssertFalse(flow.isWindowPresented)
        XCTAssertNotNil(flow.artworkPausedAt)
    }

    func testOffscreenEvidence() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["BLAAA_ONBOARDING_EVIDENCE"], let language = environment["BLAAA_REVIEW_LANGUAGE"] else {
            throw XCTSkip("Private review capture is opt-in.")
        }
        _ = NSApplication.shared
        let expected = language == "ko" ? "말하면 글이 돼요" : "Say it with Blaaa"
        XCTAssertEqual(L10n.text("onboarding.welcome.title"), expected)
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let appURL = environment["BLAAA_REVIEW_APP"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let icon = try XCTUnwrap(NSImage(contentsOfFile: try XCTUnwrap(environment["BLAAA_REVIEW_ICON"])))
        let fixture = try OnboardingFixture()
        defer { fixture.close() }
        let flow = fixture.flow
        flow.open(replay: false)
        flow.setKey(true)
        func captureStep(_ name: String, time: Double = 0.36, reduced: Bool = false,
                         entrance: Double = 1, size: CGSize = OnboardingWindow.initialSize) throws {
            try capture(name, in: directory, language: language, size: size,
                        render: .init(time: time, reduceMotion: reduced, entrance: entrance)) {
                OnboardingView(flow: flow, model: fixture.model, appIcon: icon, appURL: appURL,
                               revealApp: {}, showLoginItems: {})
            }
        }
        func captureStage(_ name: String) throws {
            try captureStep(name)
            try captureStep("compact-\(name)", size: OnboardingWindow.minimumSize)
            try captureStep("reduced-\(name)", time: 0.67, reduced: true)
        }
        try captureStage("welcome")
        try captureStep("motion-01-idle", time: 0)
        let option = fixture.model.shortcut
        flow.welcomeFlagsChanged(code: option.keyCode, flags: 0x80000 | option.deviceMask, at: 0.1)
        try captureStep("motion-02-option-press", time: 0.1)
        try captureStep("motion-03-waveform", time: 0.32)
        try captureStep("motion-04-waveform", time: 0.67)
        try captureStep("reduced-held", time: 0.67, reduced: true)
        flow.welcomeFlagsChanged(code: option.keyCode, flags: 0, at: 0.76)
        try captureStep("motion-05-release-text", time: 0.76)
        flow.next()
        try captureStep("motion-06-transition-enter", time: 0.82, entrance: 0.35)
        try captureStep("motion-07-transition-settle", time: 0.93, entrance: 0.78)
        try captureStep("motion-08-permissions", time: 1.03)
        try captureStage("permissions")
        fixture.permissions = .init(microphone: true, accessibility: false, inputMonitoring: false)
        flow.refresh()
        try captureStep("permissions-input")
        try capture("guide", in: directory, language: language, size: .init(width: 470, height: 120)) {
            PermissionGuideView(permission: .inputMonitoring, appIcon: icon, appURL: appURL, manual: {})
        }
        try capture("guide-accessibility", in: directory, language: language, size: .init(width: 470, height: 120)) {
            PermissionGuideView(permission: .accessibility, appIcon: icon, appURL: appURL, manual: {})
        }
        for (index, time) in [0.0, 0.28, 0.6].enumerated() {
            let sequence = String(format: "%02d", index + 9)
            try capture("motion-\(sequence)-guide", in: directory, language: language,
                        size: .init(width: 470, height: 120), render: .init(time: time)) {
                PermissionGuideView(permission: .inputMonitoring, appIcon: icon, appURL: appURL, manual: {})
            }
        }
        try capture("reduced-guide", in: directory, language: language, size: .init(width: 470, height: 120),
                    render: .init(time: 0.6, reduceMotion: true)) {
            PermissionGuideView(permission: .inputMonitoring, appIcon: icon, appURL: appURL, manual: {})
        }
        flow.showManual()
        try captureStep("permissions-manual")
        fixture.microphone = .denied
        fixture.permissions = .init(microphone: false, accessibility: false, inputMonitoring: false)
        flow.refresh()
        flow.allow(.microphone)
        flow.checkAgain()
        try captureStep("fit-microphone-denied", size: OnboardingWindow.minimumSize)
        fixture.permissions = .init(microphone: true, accessibility: false, inputMonitoring: true)
        flow.refresh()
        flow.showManual()
        flow.checkAgain()
        try captureStep("fit-permissions-accessibility", size: OnboardingWindow.minimumSize)
        fixture.permissions = Self.granted
        flow.refresh()
        try await until { flow.modelState == .ready }
        flow.chooseLanguage(language == "ko" ? .korean : .english)
        try await until { flow.modelState == .ready }
        try captureStage("language")
        flow.next()
        flow.setKey(true)
        try captureStage("trial")
        fixture.press(true)
        try await until { fixture.model.recording }
        fixture.model.refreshInputLevel()
        XCTAssertEqual(fixture.model.inputBands, TrialSpeech.bands)
        try captureStep("trial-recording")
        let speech = try XCTUnwrap(fixture.sessions.last)
        fixture.press(false)
        try await until { speech.finishes == 1 }
        speech.complete(flow.language.sample)
        try await until { flow.canAdvance }
        try captureStep("trial-result")
        flow.next()
        try captureStage("ready")
    }

    private func capture<Content: View>(_ name: String, in directory: URL, language: String, size: CGSize,
                                        render: OnboardingRenderOptions = .init(time: 0.36),
                                        @ViewBuilder view: () -> Content) throws {
        for (scheme, label) in [(ColorScheme.light, "light"), (.dark, "dark")] {
            let content = view().environment(\.colorScheme, scheme)
                .environment(\.appearsActive, true)
                .environment(\.onboardingRender, render)
                .frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: content)
            let frame = CGRect(origin: .zero, size: size)
            let offscreen = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            offscreen.isReleasedWhenClosed = false
            offscreen.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            host.frame = frame
            offscreen.contentView = host
            defer { offscreen.close() }
            XCTAssertFalse(offscreen.isVisible)
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let file = directory.appendingPathComponent("\(language)-\(label)-\(name).png")
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file, options: .atomic)
        }
    }

    private static let granted = PermissionState(microphone: true, accessibility: true, inputMonitoring: true)
}

@MainActor private final class OnboardingFixture {
    let defaults: UserDefaults
    let model: AppModel
    let clipboard = ClipboardProbe()
    let domain = "Blaaa.Onboarding.\(UUID())"
    var permissions = PermissionState(microphone: false, accessibility: false, inputMonitoring: false)
    var microphone = OnboardingMicrophone.undetermined
    var microphoneRequests = 0
    var settings: [OnboardingPermission] = []
    var returned = 0
    var modelAvailable = true
    var modelFailure = false
    var modelRequests: [(language: OnboardingLanguage, download: Bool)] = []
    var login = OnboardingLoginState.off
    var loginFailure = false
    var loginRequests = 0
    private let session = SessionProbe()
    var sessions: [TrialSpeech] { session.speeches }
    var targetReads: Int { session.targetReads }
    var recoveryChecks: Int { session.recoveryChecks }

    lazy var flow: OnboardingFlow = {
        let flow = OnboardingFlow(model: model, defaults: defaults, readPermissions: { [unowned self] in permissions },
                                  readMicrophone: { [unowned self] in microphone },
                                  requestMicrophone: { [weak self] in
                                      self?.microphoneRequests += 1
                                      self?.microphone = .denied
                                  },
                                  prepareSpeech: { [weak self] language, download, _, report in
            guard let self else { throw CancellationError() }
            self.modelRequests.append((language, download))
            if download {
                let progress = Progress(totalUnitCount: 10)
                progress.completedUnitCount = 4
                report(progress)
                try await Task.sleep(for: .milliseconds(80))
                if self.modelFailure { throw TalkError("Unavailable while offline") }
            }
            return .init(name: "Fixture", available: self.modelAvailable, speech: nil)
        }, getLogin: { [unowned self] in login },
           registerLogin: { [unowned self] in
               loginRequests += 1
               if loginFailure { throw TalkError("Registration refused") }
               login = .approval
           })
        flow.openPermission = { [unowned self] in settings.append($0) }
        flow.returnToWindow = { [unowned self] in returned += 1 }
        return flow
    }()

    init() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let session = session
        model = AppModel(sessionFixture: .init(pid: -1, allowPaste: false, makeSpeech: session.makeSpeech,
                                               captureTarget: session.capture, clipboard: clipboard,
                                               allowsClipboardRecovery: session.recovery),
                         preferences: defaults, firstOnboarding: true,
                         loadNano: { nil }, loadApple: { _, _, _, _ in .init(name: "Fixture", available: true, speech: nil) },
                         recordingCue: { _ in })
        model.armSessionFixture()
    }

    func openLanguage(replay: Bool = false) {
        flow.open(replay: replay)
        flow.next()
        flow.refresh()
    }

    func openPractice(replay: Bool = false, language: OnboardingLanguage? = nil) async throws {
        openLanguage(replay: replay)
        try await until { self.flow.modelState == .ready }
        if let language {
            flow.chooseLanguage(language)
            try await until { self.flow.modelState == .ready }
        }
        flow.next()
        flow.setKey(true)
        XCTAssertEqual(flow.step, .playground)
    }

    func close() {
        flow.close()
        model.shutdown()
        defaults.removePersistentDomain(forName: domain)
    }

    func press(_ down: Bool, side: OptionSide? = nil) {
        let side = side ?? model.shortcut
        model.keys.receive(type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
    }

    func releasePractice() async throws -> TrialSpeech {
        press(true)
        try await until { self.model.recording }
        XCTAssertFalse(model.showsDictationIndicator)
        XCTAssertEqual(model.status, L10n.text("onboarding.practice.listening"))
        let speech = try XCTUnwrap(sessions.last)
        press(false)
        try await until { speech.finishes == 1 }
        return speech
    }
}

@MainActor private final class SessionProbe {
    private(set) var speeches: [TrialSpeech] = []
    private(set) var targetReads = 0
    private(set) var recoveryChecks = 0

    func makeSpeech() -> DictationSpeech {
        let speech = TrialSpeech()
        speeches.append(speech)
        return speech
    }

    func capture() throws -> DictationInsertionTarget {
        targetReads += 1
        throw TalkError("Fixture refuses capture")
    }

    func recovery() -> Bool { recoveryChecks += 1; return false }
}

@MainActor private final class ClipboardProbe: InsertionPasteboard {
    private(set) var accesses = 0
    var changeCount: Int { accesses += 1; return 0 }
    var pasteboardItems: [NSPasteboardItem]? { accesses += 1; return nil }
    func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int { accesses += 1; return 0 }
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool { accesses += 1; return false }
}

@MainActor private final class TrialSpeech: DictationSpeech {
    static let bands = BandSnapshot([0.2, 0.36, 0.64, 0.86, 0.58, 0.38, 0.26])
    private var result: CheckedContinuation<String, Error>?
    private(set) var finishes = 0
    private(set) var locale: String?
    let inputLevel = 12
    var inputBands: BandSnapshot { Self.bands }

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void,
               update: @escaping (String) -> Void) async throws {
        self.locale = locale
        update("Partial practice sentence")
    }

    func endInput() {}
    func finish() async throws -> String {
        finishes += 1
        return try await withCheckedThrowingContinuation { result = $0 }
    }
    func cancel() {}
    func complete(_ text: String) { result?.resume(returning: text); result = nil }
    func fail() { result?.resume(throwing: TalkError("Fixture recognition error")); result = nil }
}

@MainActor private func until(_ condition: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(2)
    while !condition() {
        guard ContinuousClock.now < limit else { throw TalkError("Fixture condition timed out") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
