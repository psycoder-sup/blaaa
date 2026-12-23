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
                                   (.success(""), .failure("인식된 발음이 없습니다. 다시 말해 주세요.")),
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
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }))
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

        let window = DictionaryWindow(model: model)
        window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertEqual(model.pronunciation.state, .idle)
        XCTAssertEqual(registration.cancels, 1)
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
        let model = AppModel(sessionFixture: config)
        try model.dictionary.save(.init(spelling: "DemoKit", aliases: ["데모킷"]))
        model.armSessionFixture()
        defer { model.shutdown() }
        model.holdButton(true)
        try await wait { model.recording }
        XCTAssertEqual(model.preview, "원래 미리보기")
        XCTAssertEqual(captures, 0)
        candidate = releaseTarget
        model.holdButton(false)
        XCTAssertEqual(captures, 1)
        candidate = previousTarget
        speech.readyToFinish = true
        try await wait { !model.busy }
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
        let delegate = AppDelegate(model: model, presentDictionary: { presentations.append($0) })
        let menu = NSMenu()
        delegate.configureDictionaryAccess(in: menu)
        let item = try XCTUnwrap(menu.item(withTitle: L10n.text("settings.dictionary")))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        let window = try XCTUnwrap(delegate.dictionaryWindow)
        model.openDictionary?(.selectAlias(transcript.id))
        XCTAssertEqual(presentations, [window.window, window.window])
        XCTAssertEqual(window.editor.draft?.transcriptID, transcript.id)
        window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        window.navigate(.edit(try XCTUnwrap(transcript.corrections.first?.entryID)))
        XCTAssertEqual(window.editor.draft?.spelling, "DemoKit")
        XCTAssertEqual(releaseTarget.insertions.count, 1)

        speech.readyToFinish = false
        model.holdButton(true)
        try await wait { model.recording }
        XCTAssertNil(model.finalTranscript)
        model.holdButton(false)
        try await wait { speech.finishes == 2 }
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
