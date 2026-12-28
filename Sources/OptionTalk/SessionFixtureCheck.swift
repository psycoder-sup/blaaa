import AppKit

struct SessionFixtureConfiguration {
    let pid: pid_t
    let allowPaste: Bool
    let makeSpeech: @MainActor () -> DictationSpeech
    var captureTarget: (@MainActor () throws -> DictationInsertionTarget)? = nil
    var clipboard: (any InsertionPasteboard)? = nil
    var allowsClipboardRecovery: (@MainActor () -> Bool)? = nil
}

@MainActor private final class FixtureSpeech: DictationSpeech {
    static let transcript = "한🙂"
    var finalized = false
    private(set) var finishCount = 0
    private(set) var inputEnded = false
    let inputLevel = 0
    private var update: ((String) -> Void)?

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {
        self.update = update
        update("한")
    }

    func endInput() { inputEnded = true }

    func finish() async throws -> String {
        guard inputEnded else { throw TalkError("Finalization began while input was open") }
        finishCount += 1
        update?("늦은 미리보기")
        while !finalized { try await Task.sleep(for: .milliseconds(20)) }
        return Self.transcript
    }

    func cancel() {}
}

/// Exercises the real hold/release controller and AX writer against the separate fixture process.
@MainActor enum SessionFixtureCheck {
    static func run(pid: pid_t, report: URL, scenario: String, web: Bool) async -> Bool {
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "local.optiontalk.ax-fixture",
              AXIsProcessTrusted() else {
            print("Session fixture identity or Accessibility permission unavailable")
            return false
        }
        let speech = FixtureSpeech()
        let model = AppModel(sessionFixture: SessionFixtureConfiguration(pid: pid, allowPaste: web, makeSpeech: { speech }))
        model.armSessionFixture()
        defer { model.shutdown() }
        let button = scenario.hasPrefix("button-")
        let change = button ? String(scenario.dropFirst("button-".count)) : scenario
        guard ["normal", "move", "recreate", "after-focus", "after-move", "after-value", "cancel", "missed-release"].contains(change),
              !(button && change == "missed-release") else {
            print("Unknown session fixture scenario: \(scenario)")
            return false
        }
        let baseline = "ab😀cd"
        let beforeRelease = ["move", "recreate"].contains(change) ? change : nil
        let duringFinalization = change.hasPrefix("after-") ? String(change.dropFirst("after-".count)) : nil
        let shouldInsert = duringFinalization == nil && !["cancel", "missed-release"].contains(change)
        let expectedValue: String
        if shouldInsert {
            expectedValue = change == "move" ? baseline + FixtureSpeech.transcript : "ab한🙂cd"
        } else {
            expectedValue = change == "after-value" ? baseline + "!" : baseline
        }

        func trigger(_ down: Bool) {
            if button { model.holdButton(down) }
            else {
                let key = model.keys.side
                model.keys.receive(type: .flagsChanged, code: key.keyCode, flags: down ? 0x80000 | key.deviceMask : 0)
            }
        }

        func mutate(_ command: String) async throws {
            try command.write(to: report.appendingPathExtension("command"), atomically: true, encoding: .utf8)
            try await wait("fixture mutation \(command)") { snapshot(report)?.first == command }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw TalkError("Fixture lost focus") }
        }

        do {
            try await wait("fixture ready") {
                snapshot(report)?.first == "ready" && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            }
            trigger(true)
            try await wait("recording") { model.recording && model.preview == "한" && model.text.isEmpty }
            if let beforeRelease { try await mutate(beforeRelease) }
            guard model.recording, !speech.inputEnded else { throw TalkError("Recording did not survive the hold") }
            if change == "missed-release" { model.keys.onMissedRelease?() }
            else { trigger(false) }
            guard speech.inputEnded else { throw TalkError("Input did not end on release") }
            try await wait("finalization") { speech.finishCount == 1 }
            guard model.preview.isEmpty, model.text.isEmpty else { throw TalkError("Late partial escaped the recording phase") }
            if let duringFinalization { try await mutate(duringFinalization) }
            if change == "cancel" { model.keys.receive(type: .keyDown, code: 53, flags: 0) }
            speech.finalized = true
            try await wait("session completion") { !model.busy }
            trigger(false)
            try await Task.sleep(for: .milliseconds(550))
            guard let state = snapshot(report), state.count == 4,
                  state[1] == expectedValue, state[2] == baseline,
                  state[3] == (shouldInsert ? "1" : "0"),
                  model.text == (change == "cancel" ? "" : FixtureSpeech.transcript),
                  model.error == !shouldInsert, speech.finishCount == 1 else {
                throw TalkError("Unexpected editor, transcript or write count. Fixture state: \(snapshot(report) ?? []) · \(model.status)")
            }
            print("\(scenario): PASS (writes=\(state[3]), transcript=\(model.text.isEmpty ? "cancelled" : "retained"))")
            return true
        } catch {
            print("\(scenario): FAIL (\(error.localizedDescription))")
            return false
        }
    }

    private static func wait(_ description: String, until condition: () -> Bool) async throws {
        let timeout = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < timeout else { throw TalkError("Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func snapshot(_ url: URL) -> [String]? {
        (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\t")
    }
}
