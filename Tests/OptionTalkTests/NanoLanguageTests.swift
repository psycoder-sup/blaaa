import XCTest
import AVFoundation
import FluidAudio
@testable import OptionTalk

@MainActor final class NanoLanguageTests: XCTestCase {
    func testDefaultMigrationPersistenceAndAppleIsolation() {
        let name = "NanoLanguageTests.\(UUID())"
        let prefs = UserDefaults(suiteName: name)!
        defer { prefs.removePersistentDomain(forName: name) }
        prefs.set("en-US", forKey: "locale")
        let model = AppModel(preferences: prefs, useNano: false)
        XCTAssertEqual(model.nanoRecognitionLanguage, .automatic)
        model.nanoRecognitionLanguage = .korean
        XCTAssertEqual(model.locale, "en-US")
        XCTAssertEqual(AppModel(preferences: prefs, useNano: false).nanoRecognitionLanguage, .korean)
        model.nanoRecognitionLanguage = .automatic
        XCTAssertEqual(prefs.string(forKey: "nanoRecognitionLanguage"), "automatic")
        prefs.set("unknown-future-value", forKey: "nanoRecognitionLanguage")
        XCTAssertEqual(AppModel(preferences: prefs, useNano: false).nanoRecognitionLanguage, .automatic)
    }

    func testLanguageSearchAndLocalizedCatalogs() {
        XCTAssertTrue(SettingsSearchResult.find("한국어 고정", hasTranscript: false, hasCorrections: false).contains { $0.destination.group == .nano })
        XCTAssertTrue(SettingsSearchResult.find("multilingual", hasTranscript: false, hasCorrections: false).contains { $0.destination.group == .nano })
        for key in ["models.nanoLanguage", "models.nanoAutomatic", "models.nanoKorean", "models.nanoLanguage.detail", "models.nanoReadyKorean"] {
            XCTAssertNotEqual(L10n.text(key), key)
            XCTAssertFalse(L10n.searchText(key).isEmpty)
        }
    }

    func testDistinctNanoPrompts() throws {
        let auto = try CohereAsrConfig.Model.transcribe2Nano.promptSequence(language: NanoRecognitionLanguage.automatic.language)
        let korean = try CohereAsrConfig.Model.transcribe2Nano.promptSequence(language: NanoRecognitionLanguage.korean.language)
        XCTAssertEqual(Array(auto.dropLast()), Array(korean.dropLast()))
        XCTAssertEqual(auto.last, 21)
        XCTAssertEqual(korean.last, 110)
    }
    func testLocalNanoSessionLanguageSnapshot() async throws {
        guard let path = ProcessInfo.processInfo.environment["BLAAA_NANO_LANGUAGE_AUDIO"] else {
            throw XCTSkip("Opt-in local Nano fixture directory required")
        }
        let runtime = try await NanoSpeechRuntime(directory: NanoSpeechRuntime.modelDirectory)
        for name in ["short", "mixed", "english"] {
            let url = URL(fileURLWithPath: path).appendingPathComponent(name + ".aiff")
            let file = try AVAudioFile(forReading: url)
            let duration = Double(file.length) / file.processingFormat.sampleRate
            for mode in NanoRecognitionLanguage.allCases {
                let session = NanoSpeechSession(runtime: runtime, fixture: (url, 1), recognitionLanguage: mode)
                XCTAssertEqual(session.recognitionLanguage, mode)
                var previews: [String] = []
                try await session.start(locale: "en-US", preloaded: nil, onFailure: { XCTFail($0) }, update: { previews.append($0) })
                try await Task.sleep(for: .seconds(duration + 0.1))
                session.endInput()
                let start = ContinuousClock.now
                let text = try await session.finish()
                XCTAssertFalse(text.isEmpty)
                print("NANO_LANGUAGE_ACTUAL", name, mode.rawValue, "preview", previews, "final", text, "delay", start.duration(to: .now))
            }
        }
    }

}
