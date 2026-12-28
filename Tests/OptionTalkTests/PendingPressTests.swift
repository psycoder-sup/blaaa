import AppKit
import XCTest

@testable import OptionTalk

@MainActor final class PendingPressTests: XCTestCase {
  func testReleaseCancelAndErrorRestartsDuringPreparation() async throws {
    for path in ["release", "cancel", "error"] {
      var ready: CheckedContinuation<AppleSpeechPreparation, Error>?
      let speech = PendingSpeech()
      let model = AppModel(
        sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
        preferences: PendingPreferences(), useNano: false, saveNanoPreference: { _ in },
        loadApple: { _, _, _, _ in try await withCheckedThrowingContinuation { ready = $0 } },
        recordingCue: { _ in })
      let panel = ProcessInfo.processInfo.environment["BLAAA_NATIVE_PENDING"] == "1" ? OverlayPanel(model: model, shouldReduceMotion: { true }) : nil
      defer { model.shutdown(); panel?.orderOut(nil) }
      model.armSessionFixture()
      let side = model.keys.side
      func key(_ down: Bool) {
        model.keys.receive(
          type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
      }
      key(true)
      for _ in 0..<100 { await Task.yield() }
      XCTAssertTrue(model.recording, path)
      if path == "cancel" { model.cancel() }
      if path == "error" { speech.failure?("fixture failure") }
      key(false)
      for _ in 0..<100 {
        if ready != nil { break }
        await Task.yield()
      }
      XCTAssertNotNil(ready, path)
      try await Task.sleep(for: .milliseconds(12))
      key(true)
      key(true)
      XCTAssertEqual(speech.starts, 1, path)
      ready?.resume(returning: .init(name: "fixture", available: true, speech: nil))
      ready = nil
      for _ in 0..<100 { await Task.yield() }
      XCTAssertTrue(model.recording, path)
      XCTAssertEqual(speech.starts, 2, path)
      model.cancel()
      key(false)
    }
  }
  func testRepressDuringFinalizationWaitsForCompletionAndHonorsReleaseAndCancel() async throws {
    for outcome in ["held", "released", "canceled"] {
      var loads = 0
      var refresh: CheckedContinuation<AppleSpeechPreparation, Error>?
      let speech = PendingSpeech()
      speech.holdFinish = true
      let model = AppModel(
        sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
        preferences: PendingPreferences(), useNano: false, saveNanoPreference: { _ in },
        loadApple: { _, _, _, _ in
          loads += 1
          if loads > 1 { return try await withCheckedThrowingContinuation { refresh = $0 } }
          return .init(name: "ready", available: true, speech: nil)
        },
        recordingCue: { _ in })
      let panel = ProcessInfo.processInfo.environment["BLAAA_NATIVE_PENDING"] == "1" ? OverlayPanel(model: model, shouldReduceMotion: { true }) : nil
      defer { model.shutdown(); refresh?.resume(returning: .init(name: "unavailable", available: false, speech: nil)); panel?.orderOut(nil) }
      model.armSessionFixture()
      await model.checkModel(download: false)
      let side = model.keys.side
      func key(_ down: Bool) {
        model.keys.receive(
          type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
      }
      key(true)
      for _ in 0..<100 { await Task.yield() }
      XCTAssertTrue(model.recording)
      key(false)
      for _ in 0..<100 {
        if speech.finishPending != nil { break }
        await Task.yield()
      }
      XCTAssertNotNil(speech.finishPending)
      XCTAssertTrue(model.busy)
      XCTAssertFalse(model.recording)
      key(true)
      key(true)
      XCTAssertEqual(speech.starts, 1)
      if outcome == "released" { key(false) }
      if outcome == "canceled" { model.cancel() }
      speech.finishPending?.resume(returning: "fixture")
      speech.finishPending = nil
      for _ in 0..<100 { await Task.yield() }
      XCTAssertEqual(speech.starts, outcome == "held" ? 2 : 1, outcome)
      model.cancel()
      key(false)
    }
  }
  func testHeldPressResumesExactlyOnceAndReleasedPressDoesNotResume() async throws {
    for outcome in [
      "held", "repressed", "failed", "released", "canceled", "unavailable", "shortcut", "model",
      "shutdown",
    ] {
      let releaseBeforeReady = outcome == "released"
      var ready: CheckedContinuation<AppleSpeechPreparation, Error>?
      let speech = PendingSpeech()
      let model = AppModel(
        sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
        preferences: PendingPreferences(), useNano: false, saveNanoPreference: { _ in },
        loadApple: { _, _, _, _ in try await withCheckedThrowingContinuation { ready = $0 } },
        recordingCue: { _ in })
      let panel = ProcessInfo.processInfo.environment["BLAAA_NATIVE_PENDING"] == "1" ? OverlayPanel(model: model, shouldReduceMotion: { true }) : nil
      defer { model.shutdown(); panel?.orderOut(nil) }
      model.armSessionFixture()
      let preparation = Task { await model.checkModel(download: false) }
      while ready == nil { await Task.yield() }
      let side = model.keys.side
      func key(_ down: Bool) {
        model.keys.receive(
          type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
      }
      key(true)
      XCTAssertEqual(speech.starts, 0)
      if releaseBeforeReady { key(false) }
      if outcome == "repressed" {
        key(false)
        key(true)
        key(true)
      }
      if outcome == "canceled" { model.cancel() }
      if outcome == "shortcut" { model.shortcut = .right }
      if outcome == "model" { model.useNano = true }
      if outcome == "shutdown" { model.shutdown() }
      try await Task.sleep(for: .milliseconds(100))
      if outcome == "failed" {
        ready?.resume(throwing: TalkError("fixture unavailable"))
      } else {
        ready?.resume(
          returning: .init(name: "fixture", available: outcome != "unavailable", speech: nil))
      }
      await preparation.value
      for _ in 0..<20 { await Task.yield() }
      XCTAssertEqual(speech.starts, ["held", "repressed"].contains(outcome) ? 1 : 0, outcome)
      if let panel { panel.fitOnScreen(); XCTAssertEqual(panel.isVisible, model.recording, outcome); print("NATIVE_PENDING", outcome, "recording", model.recording, "visible", panel.isVisible, "starts", speech.starts) }
      if releaseBeforeReady {
        key(true)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(speech.starts, 1)
      }
      model.cancel()
      key(false)
    }
  }
}
private final class PendingPreferences: UserDefaults, @unchecked Sendable {
  override func object(forKey: String) -> Any? { nil }
  override func string(forKey: String) -> String? { nil }
  override func bool(forKey: String) -> Bool { false }
  override func set(_ value: Any?, forKey: String) {}
}
@MainActor private final class PendingSpeech: DictationSpeech {
  var holdFinish = false
  var finishPending: CheckedContinuation<String, Never>?
  var failure: ((String) -> Void)?
  var starts = 0
  var inputLevel = 0
  var inputBands = BandSnapshot.zero
  func start(
    locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void,
    update: @escaping (String) -> Void
  ) async throws {
    starts += 1
    failure = onFailure
  }
  func endInput() {}
  func finish() async throws -> String {
    if holdFinish { return await withCheckedContinuation { finishPending = $0 } }
    return "fixture"
  }
  func cancel() {}
}
