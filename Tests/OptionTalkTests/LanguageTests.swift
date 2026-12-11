import AppKit
import OptionTalkCore
import XCTest
@testable import OptionTalk

@MainActor final class LanguageTests: XCTestCase {
    private let abc = KeyboardInputSource(sourceID: "com.apple.keylayout.ABC", modeID: nil)
    private let hangul = KeyboardInputSource(
        sourceID: "com.apple.inputmethod.Korean.2SetKorean",
        modeID: "com.apple.inputmethod.Korean.2SetKorean"
    )
    private let unknown = KeyboardInputSource(sourceID: "com.example.keyboard", modeID: nil)

    func testMapsSelectedSourceAndMode() {
        XCTAssertEqual(abc.dictationLanguage, .english)
        XCTAssertEqual(hangul.dictationLanguage, .korean)
        XCTAssertEqual(KeyboardInputSource(sourceID: nil, modeID: hangul.modeID).dictationLanguage, .korean)
        XCTAssertEqual(KeyboardInputSource(sourceID: hangul.sourceID, modeID: nil).dictationLanguage, .korean)
        XCTAssertNil(unknown.dictationLanguage)
        XCTAssertNil(KeyboardInputSource(sourceID: abc.sourceID, modeID: "com.example.mode").dictationLanguage)
        XCTAssertNil(KeyboardInputSource(sourceID: "com.apple.inputmethod.Korean", modeID: nil).dictationLanguage)
    }

    func testPressLocksLanguageThroughFinalizationForBothTriggers() async throws {
        let (defaults, domain) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("en-US", forKey: "locale")
        var source = hangul
        let speech = TestSpeech()
        let model = AppModel(
            sessionFixture: SessionFixtureConfiguration(pid: -1, allowPaste: false, speech: speech),
            languageDefaults: defaults, readKeyboard: { source }
        )
        defer { model.shutdown() }
        await model.armSessionFixture()
        XCTAssertFalse(model.followKeyboard)
        XCTAssertEqual(model.manualLanguage, .english)
        XCTAssertTrue(model.modelStatus.hasPrefix("English"))
        model.followKeyboard = true
        await model.checkModel()
        XCTAssertTrue(model.modelStatus.hasPrefix("한국어"))

        for (button, language) in [(false, DictationLanguage.english), (true, .korean)] {
            source = button ? hangul : abc
            // Skip the input-source notification to exercise the fresh read at press.
            trigger(model, button: button, down: true)
            source = button ? abc : hangul
            model.manualLanguage = .english
            model.followKeyboard = false
            XCTAssertTrue(model.modelStatus.hasPrefix(language.label))
            try await wait { model.recording }
            XCTAssertEqual(speech.started.last, language.rawValue)
            model.followKeyboard = true
            model.refreshLanguage()
            XCTAssertTrue(model.modelStatus.hasPrefix(language.label))
            trigger(model, button: button, down: false)
            try await wait { speech.finalizing }
            source = unknown
            model.manualLanguage = button ? .english : .korean
            XCTAssertTrue(model.modelStatus.hasPrefix(language.label))
            speech.allowFinish = true
            try await wait { !model.busy }
            XCTAssertTrue(model.modelStatus.hasPrefix(model.manualLanguage.label))
            speech.allowFinish = false
        }
        XCTAssertEqual(speech.started, ["en-US", "ko-KR"])
        XCTAssertEqual(defaults.string(forKey: "locale"), "en-US")
        XCTAssertTrue(defaults.bool(forKey: "followKeyboard"))
        source = unknown
        model.manualLanguage = .korean
        trigger(model, button: true, down: true)
        try await wait { model.recording }
        XCTAssertEqual(speech.started.last, "ko-KR")
        model.cancel()
        trigger(model, button: true, down: false)
    }

    func testModelCheckFromPreviousSourceCannotAuthorizeRecordingOrDownload() async throws {
        let (defaults, domain) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: "followKeyboard")
        var source = hangul
        let speech = TestSpeech()
        let loader = TestLoader()
        let model = AppModel(
            sessionFixture: SessionFixtureConfiguration(pid: -1, allowPaste: false, speech: speech),
            languageDefaults: defaults, readKeyboard: { source }, prepareSpeech: loader.prepare
        )
        defer { model.shutdown(); loader.complete(.unsupported) }
        let setup = Task { await model.armSessionFixture() }
        try await wait { loader.requests.count == 1 }
        source = abc
        model.refreshLanguage()
        source = hangul
        model.refreshLanguage()
        source = abc

        trigger(model, button: false, down: true)
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.expanded)
        XCTAssertTrue(model.modelStatus.hasPrefix("English"))
        trigger(model, button: false, down: false)
        loader.complete(.ready(nil))
        try await wait { loader.requests.count == 2 }
        XCTAssertFalse(model.modelReady)
        model.prepareModel()
        XCTAssertEqual(loader.requests.count, 2)
        loader.complete(.needsDownload)
        await setup.value
        XCTAssertTrue(model.modelStatus.contains("모델 설치 필요"))
        XCTAssertTrue(model.canPrepareModel)
        trigger(model, button: true, down: true)
        trigger(model, button: true, down: false)
        XCTAssertTrue(speech.started.isEmpty)

        // With a stale panel, the click must not download for the newly selected source.
        source = hangul
        model.prepareModel()
        XCTAssertTrue(model.modelReady)
        XCTAssertEqual(loader.requests.count, 2)
        source = abc
        model.refreshLanguage()
        model.prepareModel()
        source = hangul
        model.refreshLanguage()
        try await wait { loader.requests.count == 3 }
        XCTAssertEqual(loader.requests.map(\.language), [.korean, .english, .english])
        XCTAssertEqual(loader.requests.map(\.download), [false, false, true])
        loader.complete(.unsupported)
        await model.checkModel()
        XCTAssertTrue(model.modelReady)
        source = abc
        model.refreshLanguage()
        XCTAssertTrue(model.modelStatus.contains("지원하지 않습니다"))
        XCTAssertFalse(model.canPrepareModel)
    }

    private func trigger(_ model: AppModel, button: Bool, down: Bool) {
        if button {
            model.holdButton(down)
        } else {
            let key = model.keys.side
            model.keys.receive(type: .flagsChanged, code: key.keyCode, flags: down ? 0x80000 | key.deviceMask : 0)
        }
    }

    private func isolatedDefaults() -> (UserDefaults, String) {
        let domain = "local.optiontalk.language-tests.\(UUID())"
        return (UserDefaults(suiteName: domain)!, domain)
    }

    private func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard .now < deadline else { throw TalkError("Timed out waiting for a language test transition") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor private final class TestSpeech: DictationSpeech {
    private(set) var started: [String] = []
    private(set) var finalizing = false
    var allowFinish = false

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {
        started.append(locale)
    }

    func endInput() {}

    func finish() async throws -> String {
        finalizing = true
        defer { finalizing = false }
        while !allowFinish { try await Task.sleep(for: .milliseconds(5)) }
        return ""
    }

    func cancel() {}
}

@MainActor private final class TestLoader {
    private(set) var requests: [(language: DictationLanguage, download: Bool)] = []
    private var waiting: CheckedContinuation<LanguageModelState, Never>?

    func prepare(_ language: DictationLanguage, download: Bool) async -> LanguageModelState {
        requests.append((language, download))
        return await withCheckedContinuation { waiting = $0 }
    }

    func complete(_ state: LanguageModelState) {
        let continuation = waiting
        waiting = nil
        continuation?.resume(returning: state)
    }
}
