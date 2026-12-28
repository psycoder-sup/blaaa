import AVFoundation
import Speech
import XCTest
@testable import OptionTalk

@MainActor final class ModelLifetimeTests: XCTestCase {
    private func requireApple() throws {
        guard ProcessInfo.processInfo.environment["BLAAA_TEST_APPLE_RUNTIME"] == "1" else {
            throw XCTSkip("Requires installed local Apple speech assets")
        }
    }

    func testNanoSelectionChecksFallbackWithoutPreloadingAndAppleSelectionPreloads() async throws {
        var requests: [Bool] = []
        var pending: CheckedContinuation<AppleSpeechPreparation, Error>?
        let app = AppModel(preferences: UserDefaults(suiteName: "blaaa-model-lifetime-tests")!, useNano: true, saveNanoPreference: { _ in }, loadNano: { nil }, loadApple: { _, _, preload, _ in
            requests.append(preload)
            if requests.count == 2 {
                return try await withCheckedThrowingContinuation { pending = $0 }
            }
            return .init(name: "fixture", available: true, speech: nil)
        }, recordingCue: { _ in })
        defer { app.shutdown() }
        await app.checkModel(download: false)
        XCTAssertEqual(requests, [false])
        XCTAssertTrue(app.appleModelReady)
        XCTAssertFalse(app.hasPreloadedAppleSpeech)
        XCTAssertTrue(app.makeDictationSpeech() is SpeechSession)
        app.useNano = false
        try await wait { pending != nil }
        XCTAssertEqual(requests, [false, true])
        app.useNano = true
        pending?.resume(returning: .init(name: "stale", available: false, speech: nil))
        pending = nil
        try await wait { requests.count == 3 && !app.preparingModel }
        XCTAssertEqual(requests, [false, true, false])
        XCTAssertTrue(app.appleModelReady)
        XCTAssertFalse(app.hasPreloadedAppleSpeech)
        XCTAssertTrue(app.makeDictationSpeech() is SpeechSession)
    }

    func testFallbackStaysReadyDuringNanoLoadFailureAndMissingModel() async throws {
        var pending: CheckedContinuation<NanoSpeechRuntime?, Error>?
        let app = AppModel(preferences: UserDefaults(suiteName: "blaaa-model-lifetime-tests")!, useNano: true, saveNanoPreference: { _ in }, loadNano: {
            try await withCheckedThrowingContinuation { pending = $0 }
        }, loadApple: { _, _, preload, _ in
            XCTAssertFalse(preload)
            return .init(name: "fixture", available: true, speech: nil)
        }, recordingCue: { _ in })
        defer { app.shutdown() }
        await app.checkModel(download: false)
        app.updateNanoAvailability()
        try await wait { pending != nil }
        XCTAssertTrue(app.modelReady)
        XCTAssertTrue(app.makeDictationSpeech() is SpeechSession)
        pending?.resume(throwing: TalkError("Synthetic load failure")); pending = nil
        try await wait { app.nanoStatus == L10n.text("models.nanoFailed") }
        XCTAssertTrue(app.modelReady)
        XCTAssertTrue(app.makeDictationSpeech() is SpeechSession)
        app.updateNanoAvailability()
        try await wait { pending != nil }
        pending?.resume(returning: nil); pending = nil
        try await wait { app.nanoStatus == L10n.text("models.nanoMissing") }
        XCTAssertTrue(app.modelReady)
        XCTAssertFalse(app.hasPreloadedAppleSpeech)
    }

    func testShutdownDiscardsInFlightApplePreparation() async throws {
        var pending: CheckedContinuation<AppleSpeechPreparation, Error>?
        let app = AppModel(preferences: UserDefaults(suiteName: "blaaa-model-lifetime-tests")!, useNano: false, saveNanoPreference: { _ in }, loadApple: { _, _, _, _ in
            try await withCheckedThrowingContinuation { pending = $0 }
        }, recordingCue: { _ in })
        let check = Task { await app.checkModel(download: false) }
        try await wait { pending != nil }
        app.shutdown()
        pending?.resume(returning: .init(name: "stale", available: true, speech: nil))
        await check.value
        XCTAssertFalse(app.appleModelReady)
        XCTAssertFalse(app.hasPreloadedAppleSpeech)
    }

    func testAppleAnalyzerReleasesAfterCancelAndFinalRecognition() async throws {
        try requireApple()
        let module = try await LocalModule.select("ko-KR")
        guard await AssetInventory.status(forModules: [module.module]) == .installed else {
            throw XCTSkip("Korean Apple speech assets are not installed; no download performed")
        }
        let url = try fixture()
        for final in [false, true] {
            var prepared: PreparedSpeech? = try await PreparedSpeech.make(module: LocalModule.select("ko-KR"), preload: true)
            weak var releasedSession: SpeechSession?
            weak var releasedAnalyzer: SpeechAnalyzer?
            do {
                let speech = SpeechSession()
                releasedSession = speech
                let running = Task { try await speech.runFixture(locale: "ko-KR", preloaded: prepared, url: url, firstInputDelay: .milliseconds(250)) }
                try await wait { speech.analyzer != nil }
                releasedAnalyzer = speech.analyzer
                XCTAssertNotNil(releasedAnalyzer)
                prepared = nil
                if final {
                    let result = try await running.value
                    XCTAssertFalse(result.isEmpty)
                } else {
                    speech.cancel()
                    running.cancel()
                    _ = await running.result
                }
                speech.cancel()
                XCTAssertNil(speech.analyzer)
            }
            try await wait { releasedSession == nil && releasedAnalyzer == nil }
        }
    }

    func testNanoSessionKeepsRuntimeThroughSwitchThenReleasesAfterFinalAndCancel() async throws {
        guard ProcessInfo.processInfo.environment["BLAAA_TEST_NANO_RUNTIME"] == "1" else { throw XCTSkip("Requires Nano weights") }
        let url = try fixture()
        for final in [false, true] {
            let app = AppModel(preferences: UserDefaults(suiteName: "blaaa-model-lifetime-tests")!, useNano: true, saveNanoPreference: { _ in }, recordingCue: { _ in })
            defer { app.shutdown() }
            app.updateNanoAvailability()
            try await wait(seconds: 90) { app.nano != nil }
            weak var runtime = app.nano
            var session: NanoSpeechSession? = NanoSpeechSession(runtime: try XCTUnwrap(app.nano), fixture: (url, 8))
            var preview = ""
            try await session?.start(locale: "ko-KR", preloaded: nil, onFailure: { XCTFail($0) }, update: { preview = $0 })
            app.useNano = false
            XCTAssertNil(app.nano)
            XCTAssertNotNil(runtime)
            XCTAssertTrue(app.makeDictationSpeech() is SpeechSession)
            if final {
                try await wait(seconds: 30) { !preview.isEmpty }
                session?.endInput()
                let result = try await session?.finish()
                XCTAssertFalse(try XCTUnwrap(result).isEmpty)
            }
            session?.cancel()
            session = nil
            try await wait(seconds: 30) { runtime == nil }
        }
    }

    func testPronunciationFinishesAfterNanoIsDisabledThenReleasesRuntime() async throws {
        guard ProcessInfo.processInfo.environment["BLAAA_TEST_NANO_RUNTIME"] == "1" else { throw XCTSkip("Requires Nano weights") }
        let url = try fixture()
        let app = AppModel(preferences: UserDefaults(suiteName: "blaaa-model-lifetime-tests")!, useNano: true,
                           saveNanoPreference: { _ in }, loadApple: { _, _, _, _ in .init(name: "fixture", available: true, speech: nil) },
                           recordingCue: { _ in })
        defer { app.shutdown() }
        app.updateNanoAvailability()
        try await wait(seconds: 90) { app.nano != nil }
        weak var runtime = app.nano
        app.pronunciation.start(locale: "ko-KR", makeSpeech: {
            NanoSpeechSession(runtime: try XCTUnwrap(app.nano), fixture: (url, 8), previewsEnabled: false)
        }, permission: { true })
        try await wait { app.pronunciation.state == .recording }
        app.useNano = false
        XCTAssertNotNil(runtime)
        try await Task.sleep(for: .seconds(1))
        app.pronunciation.stop()
        try await wait(seconds: 30) { !app.pronunciation.isActive }
        guard case .proposal(let value) = app.pronunciation.state else { return XCTFail("Pronunciation failed after switch") }
        XCTAssertFalse(value.isEmpty)
        try await wait { runtime == nil }
    }

    func testSinglePassRecognitionTiming() async throws {
        try requireApple()
        let module = try await LocalModule.select("ko-KR")
        guard await AssetInventory.status(forModules: [module.module]) == .installed else {
            throw XCTSkip("Korean Apple speech assets are not installed; no download performed")
        }
        let url = try fixture()
        let started = ContinuousClock.now
        let prepared = try await PreparedSpeech.make(module: LocalModule.select("ko-KR"), preload: true)
        print("MODEL_BENCH apple_cold_prepare_ms=\(ms(started.duration(to: .now)))")
        for index in 0..<7 {
            let session = SpeechSession()
            let start = ContinuousClock.now
            let result = try await session.runFixture(locale: "ko-KR", preloaded: index == 0 ? prepared : nil, url: url, firstInputDelay: .zero)
            XCTAssertFalse(result.isEmpty)
            print("MODEL_BENCH apple_pass=\(index) ms=\(ms(start.duration(to: .now)))")
            session.cancel()
        }
    }

    func testNanoSinglePassRecognitionTiming() async throws {
        guard ProcessInfo.processInfo.environment["BLAAA_TEST_NANO_RUNTIME"] == "1" else { throw XCTSkip("Requires Nano weights") }
        let url = try fixture()
        do {
            let start = ContinuousClock.now
            let loaded = try await NanoSpeechRuntime.loadInstalled()
            let runtime = try XCTUnwrap(loaded)
            print("MODEL_BENCH nano_cold_load_ms=\(ms(start.duration(to: .now)))")
            let file = try AVAudioFile(forReading: url)
            let input = try NanoAudioInput(format: file.processingFormat)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            input.feed(buffer); input.end()
            var samples: [Float] = []
            for try await chunk in input.stream { samples += chunk }
            for index in 0..<7 {
                let start = ContinuousClock.now
                let result = try await runtime.decode(samples, final: true)
                XCTAssertFalse(result.isEmpty)
                print("MODEL_BENCH nano_pass=\(index) ms=\(ms(start.duration(to: .now)))")
            }
        }
    }

    private func fixture() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["BLAAA_TEST_SYNTHETIC_AUDIO"] else { throw XCTSkip("Requires synthetic fixture path") }
        return URL(fileURLWithPath: path)
    }
    private func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
    private func wait(seconds: Int = 15, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TalkError("Timed out waiting for model lifecycle") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
