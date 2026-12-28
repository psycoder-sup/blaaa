import AVFoundation
import OptionTalkCore
@testable import OptionTalk
import XCTest

final class RecordingFeedbackTests: XCTestCase {
    @MainActor func testCuesFollowActualCaptureAndNeverPlayForFailedPreparation() async throws {
        let speech = FeedbackFixtureSpeech()
        var played: [(RecordingCue, Bool)] = []
        let domain = "recording-feedback.\(UUID())"
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             preferences: preferences, useNano: false, saveNanoPreference: { _ in },
                             loadApple: { _, _, _, _ in .init(name: "controlled ready", available: true, speech: nil) },
                             recordingCue: { cue in if let cue { speech.events.append("cue:\(cue):capturing=\(speech.capturing)"); played.append((cue, speech.capturing)) } })
        defer { model.shutdown() }

        speech.startFails = true
        model.holdButton(true)
        try await wait { !model.busy }
        XCTAssertTrue(model.error)
        model.holdButton(false)
        XCTAssertTrue(played.isEmpty)

        speech.startFails = false
        speech.canStart = false
        model.holdButton(true)
        XCTAssertTrue(model.busy)
        model.holdButton(false)
        XCTAssertFalse(model.busy)
        XCTAssertTrue(played.isEmpty)
        speech.canStart = true

        for cancel in [false, true] {
            model.holdButton(true)
            model.holdButton(true)
            try await wait { model.recording }
            XCTAssertEqual(played.last?.0, .start)
            XCTAssertEqual(played.last?.1, true)
            if cancel { model.cancel() }
            model.holdButton(false)
            model.holdButton(false)
            XCTAssertEqual(played.last?.0, .stop)
            XCTAssertEqual(played.last?.1, false)
            try await wait { !model.busy }
        }
        XCTAssertEqual(played.map(\.0), [.start, .stop, .start, .stop])
        print("FEEDBACK_EVENTS", speech.events)
        XCTAssertEqual(speech.finishes, 1)
    }

    func testVisualMeterKeepsQuietSpeechVisibleAndLoudHeadroom() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        pcm.frameLength = 1024
        let data = try XCTUnwrap(pcm.floatChannelData?[0])
        func level(_ dB: Double) -> CGFloat {
            for frame in 0..<Int(pcm.frameLength) {
                data[frame] = Float(pow(10, dB / 20)) * (frame.isMultiple(of: 2) ? 1 : -1)
            }
            let level = AudioMeter.displayLevel(AudioMeter.level(of: pcm))
            XCTAssertEqual(data[0], Float(pow(10, dB / 20)))
            return level
        }
        XCTAssertEqual(level(-90), 0)
        let quiet = level(-52)
        let normal = level(-32)
        let loud = level(-16)
        XCTAssertGreaterThan(quiet, 0.2)
        XCTAssertGreaterThan(normal, quiet)
        XCTAssertGreaterThan(loud, normal)
        XCTAssertLessThan(loud, 1)
        XCTAssertEqual(level(-2), 1)
    }

    func testCueFilesHaveDistinctShortDurations() throws {
        let start = try AVAudioPlayer(data: RecordingCue.start.wave)
        let stop = try AVAudioPlayer(data: RecordingCue.stop.wave)
        XCTAssertEqual(start.duration, 0.054, accuracy: 0.001)
        XCTAssertEqual(stop.duration, 0.068, accuracy: 0.001)
    }

    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate())
    }
}

@MainActor private final class FeedbackFixtureSpeech: DictationSpeech {
    let inputLevel = 0
    var startFails = false
    var canStart = true
    var events: [String] = []
    private(set) var capturing = false
    private(set) var finishes = 0

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void,
               update: @escaping (String) -> Void) async throws {
        if startFails { throw TalkError("Synthetic capture failure") }
        while !canStart { try await Task.sleep(for: .milliseconds(10)) }
        capturing = true
        events.append("capture:start")
    }

    func endInput() { events.append("capture:end"); capturing = false }
    func cancel() { events.append("capture:cancel"); capturing = false }

    func finish() async throws -> String {
        finishes += 1
        return "Synthetic text"
    }
}
