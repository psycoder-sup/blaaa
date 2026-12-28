import AppKit
import OptionTalkCore
import XCTest
@testable import OptionTalk

final class DictionaryExperienceTests: XCTestCase {
    @MainActor func testPersistenceValidationEditAndDelete() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "dictionary.json")
        let store = DictionaryStore(url: url)
        let entry = DictionaryEntry(spelling: "DemoKit", aliases: ["데모킷", "데모 키트"])
        try store.save(entry)
        let reopened = DictionaryStore(url: url)
        XCTAssertEqual(reopened.entries, [entry])
        XCTAssertEqual(reopened.index.apply(to: "데모킷에서").corrected, "DemoKit에서")
        for (invalid, reason) in [
            (DictionaryEntry(spelling: " ", aliases: ["별칭"]), DictionaryStore.Validation.blankSpelling),
            (DictionaryEntry(spelling: "Example", aliases: [" "]), .blankAlias),
            (DictionaryEntry(spelling: "DemoKit", aliases: ["다른 말"]), .duplicateSpelling),
            (DictionaryEntry(spelling: "Example", aliases: ["데모킷"]), .conflictingAlias),
            (DictionaryEntry(spelling: "Example", aliases: ["별칭", "별칭"]), .duplicateAlias)
        ] {
            XCTAssertThrowsError(try reopened.save(invalid)) { XCTAssertEqual($0 as? DictionaryStore.Validation, reason) }
        }
        XCTAssertEqual(reopened.entries, [entry])
        let changed = DictionaryEntry(id: entry.id, spelling: "demoKIT", aliases: ["데모킷"])
        try reopened.save(changed)
        let edited = DictionaryStore(url: url)
        XCTAssertEqual(edited.entries, [changed])
        XCTAssertEqual(edited.index.apply(to: "데모 키트, 데모킷").corrected, "데모 키트, demoKIT")
        try edited.remove(id: entry.id)
        XCTAssertTrue(DictionaryStore(url: url).entries.isEmpty)
        try Data("invalid".utf8).write(to: url)
        let damaged = DictionaryStore(url: url)
        XCTAssertNotNil(damaged.loadError)
        XCTAssertThrowsError(try damaged.save(entry))
        XCTAssertEqual(try Data(contentsOf: url), Data("invalid".utf8))
    }

    @MainActor func testRegistrationPermissionSuccessEmptyErrorAndCancel() async throws {
        let capture = PronunciationCapture()
        capture.start(locale: "ko-KR", makeSpeech: { throw TalkError("model missing") }, permission: { XCTFail(); return false })
        XCTAssertEqual(capture.state, .failure("model missing"))
        let speech = DictionaryFixtureSpeech()
        capture.start(locale: "ko-KR", makeSpeech: { speech }, permission: { false })
        try await wait { !capture.isActive }
        XCTAssertEqual(speech.starts, 0)
        guard case .failure = capture.state else { return XCTFail("Expected permission error") }

        for (result, expected) in [(Result<String, TalkError>.success("데모킷"), PronunciationCapture.State.proposal("데모킷")),
                                   (.success(""), .failure(L10n.text("dictionary.error.noPronunciation"))),
                                   (.failure(TalkError("fixture error")), .failure("fixture error"))] {
            let speech = DictionaryFixtureSpeech()
            speech.result = result
            capture.start(locale: "ko-KR", makeSpeech: { speech }, permission: { true })
            try await wait { capture.state == .recording }
            capture.start(locale: "ko-KR", makeSpeech: { XCTFail(); return speech }, permission: { true })
            capture.stop()
            capture.stop()
            try await wait { !capture.isActive }
            XCTAssertEqual(capture.state, expected)
            XCTAssertEqual(speech.finishes, 1)
        }

        let cancelled = DictionaryFixtureSpeech()
        capture.start(locale: "ko-KR", makeSpeech: { cancelled }, permission: { true })
        try await wait { capture.state == .recording }
        capture.cancel()
        capture.stop()
        XCTAssertEqual(capture.state, .idle)
        XCTAssertEqual(cancelled.finishes, 0)
        XCTAssertEqual(cancelled.cancels, 1)
    }

    @MainActor func testDictionaryEditorAndRegistrationExcludeOrdinaryCapture() async throws {
        let speech = DictionaryFixtureSpeech()
        let preferences = try XCTUnwrap(UserDefaults(suiteName: "dictionary-fixture.\(UUID())"))
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             preferences: preferences, useNano: false)
        defer { model.shutdown() }
        model.dictionaryIsKey = { true }
        model.holdButton(true)
        model.holdButton(false)
        XCTAssertFalse(model.busy)

        let registration = DictionaryFixtureSpeech()
        model.dictionaryIsKey = { false }
        model.pronunciation.start(locale: "ko-KR", makeSpeech: { registration }, permission: { true })
        try await wait { model.pronunciation.state == .recording }
        model.holdButton(true)
        model.holdButton(false)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(speech.starts, 0)

        _ = NSApplication.shared
        let delegate = AppDelegate(model: model, companionStore: LocalizationFixtureCheck.EmptyStore(),
                                   settingsPresentation: { _ in })
        delegate.configureDictionaryAccess(in: NSMenu())
        delegate.showDictionary(.browse)
        let settings = try XCTUnwrap(delegate.settingsWindow)
        settings.dictionaryEditor.open(.init())
        settings.dictionaryEditor.draft?.spelling = "Keep this draft"
        settings.navigation.open(.init(section: .models))
        XCTAssertEqual(model.pronunciation.state, .idle)
        XCTAssertEqual(registration.cancels, 1)
        settings.navigation.back()
        XCTAssertTrue(settings.navigation.showsDictionary)
        XCTAssertEqual(settings.dictionaryEditor.draft?.spelling, "Keep this draft")

        for hide in [
            { settings.navigation.query = "model" },
            { settings.windowWillMiniaturize(Notification(name: NSWindow.willMiniaturizeNotification)) },
            { settings.windowWillClose(Notification(name: NSWindow.willCloseNotification)) }
        ] {
            settings.navigation.query = ""
            let speech = DictionaryFixtureSpeech()
            model.pronunciation.start(locale: "ko-KR", makeSpeech: { speech }, permission: { true })
            try await wait { model.pronunciation.state == .recording }
            hide()
            XCTAssertEqual(model.pronunciation.state, .idle)
            XCTAssertEqual(speech.cancels, 1)
        }
        XCTAssertNil(settings.dictionaryEditor.draft)
        XCTAssertFalse(settings.window.isVisible)

        model.holdButton(true)
        try await wait { model.recording }
        model.startPronunciation()
        guard case .failure = model.pronunciation.state else { return XCTFail("Expected simultaneous capture to be refused") }
        XCTAssertEqual(speech.starts, 1)
        XCTAssertTrue(model.recording)
    }

    @MainActor func testReleaseCaptureOneFinalOneInsertionAndSelection() async throws {
        let speech = DictionaryFixtureSpeech()
        speech.result = .success("🚀 데모킷에서 설명")
        speech.readyToFinish = false
        let releaseTarget = DictionaryFixtureTarget()
        let previousTarget = DictionaryFixtureTarget()
        var candidate = previousTarget
        var captures = 0
        let config = SessionFixtureConfiguration(pid: 0, allowPaste: false, makeSpeech: { speech }, captureTarget: {
            captures += 1
            return candidate
        })
        let domain = "dictionary-fixture.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dictionary-release-" + UUID().uuidString)
        defer {
            preferences.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        let model = AppModel(sessionFixture: config, dictionaryURL: folder.appendingPathComponent("dictionary.json"), preferences: preferences, useNano: false,
                             loadApple: { _, _, _, _ in .init(name: "controlled ready", available: true, speech: nil) })
        try model.dictionary.save(.init(spelling: "DemoKit", aliases: ["데모킷"]))
        model.armSessionFixture()
        defer { model.shutdown() }
        model.holdButton(true)
        try await wait { model.recording }
        print("DICTIONARY_STATE recording", model.machine.phase)
        XCTAssertEqual(model.preview, "원래 미리보기")
        XCTAssertTrue(model.machine.phase.showsDictationIndicator)
        XCTAssertEqual(captures, 0)
        candidate = releaseTarget
        model.holdButton(false)
        print("DICTIONARY_STATE released", model.machine.phase, "captures", captures)
        XCTAssertEqual(captures, 1)
        XCTAssertTrue(model.busy)
        XCTAssertFalse(model.machine.phase.showsDictationIndicator)
        XCTAssertNil(model.finalTranscript)
        XCTAssertTrue(releaseTarget.insertions.isEmpty)
        candidate = previousTarget
        speech.readyToFinish = true
        try await wait { !model.busy }
        print("DICTIONARY_STATE finished", model.machine.phase, "finishes", speech.finishes)
        XCTAssertEqual(speech.finishes, 1)
        XCTAssertEqual(previousTarget.insertions, [])
        XCTAssertEqual(releaseTarget.insertions, ["🚀 DemoKit에서 설명"])
        let transcript = try XCTUnwrap(model.finalTranscript)
        XCTAssertEqual(transcript.raw, "🚀 데모킷에서 설명")
        XCTAssertEqual(transcript.corrected, releaseTarget.insertions.first)
        let range = (transcript.raw as NSString).range(of: "데모킷")
        XCTAssertEqual(RawTranscriptSelection.Coordinator.alias(in: transcript.raw, range: range), "데모킷")
        XCTAssertNil(RawTranscriptSelection.Coordinator.alias(in: transcript.raw, range: NSRange(location: 1, length: 1)))
        XCTAssertEqual(String(SettingsView.highlighted(transcript).characters), transcript.corrected)
        XCTAssertTrue(SettingsView.highlighted(transcript).runs.contains { $0.backgroundColor != nil })

        _ = NSApplication.shared
        var presentations: [NSWindow] = []
        let delegate = AppDelegate(model: model, companionStore: LocalizationFixtureCheck.EmptyStore(),
                                   settingsPresentation: { presentations.append($0) })
        let menu = NSMenu()
        delegate.configureDictionaryAccess(in: menu)
        let item = try XCTUnwrap(menu.item(withTitle: L10n.text("settings.dictionary")))
        delegate.showSettings()
        let settings = try XCTUnwrap(delegate.settingsWindow)
        XCTAssertEqual(settings.navigation.destination.section, .dictation)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertTrue(settings.navigation.showsDictionary)
        XCTAssertFalse(settings.window.isVisible)
        settings.navigation.back()
        XCTAssertEqual(settings.navigation.destination.section, .dictation)
        model.openDictionary?(.selectAlias(transcript.id))
        XCTAssertTrue(settings.navigation.showsDictionary)
        XCTAssertFalse(model.machine.phase.showsDictationIndicator)
        XCTAssertFalse(settings.navigation.canGoForward)
        XCTAssertEqual(settings.dictionaryEditor.draft?.transcriptID, transcript.id)
        settings.dictionaryEditor.draft?.pendingAlias = "데모킷"

        let entryID = try XCTUnwrap(transcript.corrections.first?.entryID)
        model.openDictionary?(.selectAlias(transcript.id))
        model.openDictionary?(.edit(entryID))
        XCTAssertEqual(settings.dictionaryEditor.draft?.pendingAlias, "데모킷")
        XCTAssertEqual(settings.dictionaryEditor.message, L10n.text("dictionary.pendingEdit"))
        XCTAssertTrue(presentations.allSatisfy { $0 === settings.window })
        XCTAssertEqual(presentations.count, 5)

        settings.navigation.back()
        XCTAssertEqual(settings.navigation.destination.section, .dictation)
        _ = model.publishFinalTranscript("New fixture transcript")
        settings.navigation.forward()
        XCTAssertTrue(settings.navigation.showsDictionary)
        XCTAssertEqual(settings.dictionaryEditor.draft?.pendingAlias, "")
        settings.window.close()
        XCTAssertNil(settings.dictionaryEditor.draft)
        model.openDictionary?(.edit(entryID))
        XCTAssertEqual(settings.dictionaryEditor.draft?.spelling, "DemoKit")
        XCTAssertTrue(presentations.last === settings.window)
        XCTAssertEqual(releaseTarget.insertions.count, 1)

        speech.readyToFinish = false
        model.holdButton(true)
        try await wait { model.recording }
        XCTAssertNil(model.finalTranscript)
        model.holdButton(false)
        try await wait { speech.finishes == 2 }
        XCTAssertFalse(model.machine.phase.showsDictationIndicator)
        let presentationCount = presentations.count
        model.openDictionary?(.browse)
        XCTAssertEqual(presentations.count, presentationCount)
        model.cancel()
        speech.readyToFinish = true
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.finalTranscript)
        XCTAssertEqual(releaseTarget.insertions.count, 1)
        XCTAssertEqual(previousTarget.insertions.count, 0)
    }

    @MainActor private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TalkError("Fixture timed out") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor private final class DictionaryFixtureSpeech: DictationSpeech {
    let inputLevel = 0
    var starts = 0
    var finishes = 0
    var cancels = 0
    var readyToFinish = true
    var result: Result<String, TalkError> = .success("데모킷")
    private var ended = false

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {
        starts += 1
        ended = false
        update("원래 미리보기")
    }
    func endInput() { ended = true }
    func finish() async throws -> String {
        XCTAssertTrue(ended)
        finishes += 1
        while !readyToFinish { try await Task.sleep(for: .milliseconds(5)) }
        return try result.get()
    }
    func cancel() { cancels += 1 }
}

@MainActor private final class DictionaryFixtureTarget: DictationInsertionTarget {
    var insertions: [String] = []
    func invalidate() {}
    func validate(text: String) -> Bool { true }
    func stopObserving() {}
    func insert(_ text: String, allowPaste: Bool, recovery: ClipboardPaste.Recovery?,
                forceSelectedTextForFixture: Bool) async -> DictationDelivery {
        XCTAssertFalse(allowPaste)
        insertions.append(text)
        return .inserted("inserted")
    }
}
