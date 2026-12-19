import AppKit
import AVFoundation

/// Runs synthetic audio through the production recorder, hold/release controller and chip.
/// A nonzero PID enables the real AX write against the existing disposable editor.
@MainActor enum NanoFixtureCheck {
    static func run(pid: pid_t, report: URL, audio: [URL]) async -> Bool {
        do {
            if pid != 0 {
                guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "local.optiontalk.ax-fixture",
                      AXIsProcessTrusted() else { throw TalkError("Disposable editor identity or Accessibility permission unavailable.") }
            }
            let cold = ContinuousClock.now
            let runtime = try await NanoSpeechRuntime(directory: NanoSpeechRuntime.modelDirectory)
            print("NANO_LOAD_MS \(milliseconds(since: cold)) ax=\(pid != 0)")
            var file = audio[0].deletingLastPathComponent().appending(path: "missing-fixture.wav")
            var speed = 1.0
            let app = AppModel(sessionFixture: .init(pid: pid, allowPaste: false, makeSpeech: {
                NanoSpeechSession(runtime: runtime, fixture: (file, speed))
            }))
            app.armSessionFixture()
            let companion = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
            let panel = pid == 0 ? nil : OverlayPanel(
                model: app, companionControls: CompanionControls(receiver: companion, toggle: {}, showCode: {})
            )
            panel?.fitOnScreen()
            panel?.orderFrontRegardless()
            defer {
                panel?.orderOut(nil)
                app.shutdown()
            }

            func trigger(_ down: Bool) {
                let side = app.keys.side
                app.keys.receive(type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
            }

            var writes = 0
            var editorValue = "ab😀cd"
            if pid != 0 {
                try await wait { snapshot(report)?.first == "ready" && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
            }
            var screenshots: [Process] = []

            trigger(true)
            try await wait { !app.busy && app.error }
            trigger(false)
            guard app.preview.isEmpty, app.text.isEmpty else { throw TalkError("Failed input generated text.") }
            if pid != 0 { try checkEditor(pid: pid, report: report, value: editorValue, writes: writes, selection: (2, 2)) }
            print("NANO_INPUT_FAILURE_PASS")

            // Cancel during the hold, then immediately start the next session.
            file = audio.first(where: { $0.deletingPathExtension().lastPathComponent == "mixed" }) ?? audio[0]
            let firstColdAudio = ContinuousClock.now
            trigger(true)
            try await wait { !app.preview.isEmpty }
            print("NANO_FIRST_AFTER_LOAD_MS \(milliseconds(since: firstColdAudio))")
            app.keys.receive(type: .keyDown, code: 53, flags: 0)
            trigger(false)
            guard !app.busy, app.preview.isEmpty, app.text.isEmpty else { throw TalkError("Cancellation retained session text.") }
            if pid != 0 { try checkEditor(pid: pid, report: report, value: editorValue, writes: writes, selection: (2, 2)) }
            print("NANO_CANCEL_PASS")

            for (index, url) in audio.enumerated() {
                file = url
                let name = file.deletingPathExtension().lastPathComponent
                speed = name == "long" ? 3 : 1
                let input = try AVAudioFile(forReading: file)
                let duration = Double(input.length) / input.processingFormat.sampleRate / speed
                let expectedEmpty = name == "empty"
                let quiet = name == "quiet"
                let clipboard = pid == 0 ? nil : NSPasteboard.general.changeCount
                let start = ContinuousClock.now
                trigger(true)
                var first: Int?
                var variants: Set<String> = []
                var meterLevels: Set<Int> = []
                var last = ""
                while ContinuousClock.now < start + .seconds(duration + 0.09) {
                    guard app.busy, app.text.isEmpty else { throw TalkError("Session ended or exposed final text during hold: \(app.status)") }
                    app.refreshInputLevel()
                    meterLevels.insert(app.inputLevel)
                    if !app.preview.isEmpty {
                        first = first ?? milliseconds(since: start)
                        variants.insert(app.preview)
                        if app.preview != last {
                            last = app.preview
                            if index < 3 { print("NANO_PREVIEW \(name) \(milliseconds(since: start)) \(last)") }
                        }
                        if index < 3, variants.count == 2, screenshots.count <= index,
                           let panel, let root = ProcessInfo.processInfo.environment["BLAAA_FIXTURE_SCREENSHOTS"] {
                            let capture = Process()
                            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                            capture.arguments = ["-x", "-l", String(panel.windowNumber), "\(root)/\(name).png"]
                            try? capture.run()
                            screenshots.append(capture)
                        }
                    }
                    if pid != 0 {
                        try checkEditor(pid: pid, report: report, value: editorValue, writes: writes, selection: (2, writes == 0 ? 2 : 0))
                    }
                    if let clipboard, NSPasteboard.general.changeCount != clipboard {
                        throw TalkError("Clipboard changed during hold.")
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
                let release = ContinuousClock.now
                trigger(false)
                trigger(false)
                guard app.preview.isEmpty, app.inputLevel == 0 else { throw TalkError("Preview or meter survived release.") }
                if pid != 0, !expectedEmpty {
                    writes += 1
                    try await wait { snapshot(report)?.last == String(writes) }
                }
                try await wait { !app.busy }
                let completion = milliseconds(since: release)
                guard app.preview.isEmpty else { throw TalkError("Preview resumed after release.") }
                if let clipboard, NSPasteboard.general.changeCount != clipboard {
                    throw TalkError("Clipboard changed after release.")
                }
                if expectedEmpty {
                    guard variants.isEmpty, app.text.isEmpty, app.error else { throw TalkError("Silence generated a transcript.") }
                    guard meterLevels == [0] else { throw TalkError("Silence moved the input meter.") }
                } else {
                    guard quiet || (meterLevels.count > 1 && meterLevels.contains(where: { $0 > 0 })) else {
                        throw TalkError("The input meter did not respond to \(name).")
                    }
                    guard (quiet || variants.count >= 2), !app.text.isEmpty else {
                        throw TalkError("Missing preview updates or final transcript for \(name): \(app.status)")
                    }
                    let normalized = app.text.lowercased()
                    let phrases: [String: [String]] = [
                        "ko": ["안녕하세요", "오늘 회의", "시작합니다"],
                        "en": ["please keep the window open", "until the meeting ends"],
                        "mixed": ["오늘 프로젝트", "blue horizon", "다시 확인해 주세요"],
                        "long": ["오늘 프로젝트", "blue horizon", "다시 확인해 주세요"]
                    ]
                    let expectedPhrases = quiet ? phrases["ko"] : phrases[name]
                    guard (expectedPhrases ?? []).allSatisfy(normalized.contains) else {
                        throw TalkError("Unexpected final transcript for \(name): \(app.text)")
                    }
                    if name == "long" {
                        let phrase = "오늘 프로젝트 이름은 blue horizon. 내일 아침에 다시 확인해 주세요."
                        let repeats = normalized.components(separatedBy: phrase).count - 1
                        guard repeats == 9, variants.contains(where: { $0.hasPrefix("… ") }) else {
                            throw TalkError("Long stream lost or repeated audio at an overlap: \(repeats) / 9.")
                        }
                    }
                    if pid != 0 {
                        guard !app.error else { throw TalkError(app.status) }
                        let prefix = "ab"
                        let suffix = writes == 1 ? "cd" : String(editorValue.dropFirst(prefix.count))
                        editorValue = prefix + app.text + suffix
                        try checkEditor(pid: pid, report: report, value: editorValue, writes: writes, selection: nil)
                        // Reset the caret for the next test while retaining the independently counted writes.
                        try "return-caret".write(to: report.appendingPathExtension("command"), atomically: true, encoding: .utf8)
                        try await wait {
                            guard let field = AX.focused(), let range = AX.range(field) else { return false }
                            return range.location == 2 && range.length == 0
                        }
                        try "ready".write(to: report.appendingPathExtension("command"), atomically: true, encoding: .utf8)
                        try await wait { snapshot(report)?.first == "ready" }
                    }
                }
                print("NANO_RESULT \(name) first_ms=\(first ?? -1) release_ms=\(completion) previews=\(variants.count) meter=\(meterLevels.sorted()) speed=\(speed) writes=\(writes) route=\(pid == 0 ? "decode-only" : "ax") final=\(app.text)")
            }
            for capture in screenshots where capture.isRunning { capture.waitUntilExit() }
            return true
        } catch {
            print("NANO_FIXTURE_FAIL \(error.localizedDescription)")
            return false
        }
    }

    private static func checkEditor(pid: pid_t, report: URL, value: String, writes: Int, selection: (Int, Int)?) throws {
        guard let state = snapshot(report), state.count == 4,
              state[1] == value, state[2] == "ab😀cd", state[3] == String(writes),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, let field = AX.focused() else {
            throw TalkError("Disposable editor content, focus, or write count changed unexpectedly.")
        }
        if let (location, length) = selection {
            guard let range = AX.range(field), range.location == location, range.length == length else {
                throw TalkError("Disposable editor selection changed during hold.")
            }
        }
    }

    private static func snapshot(_ url: URL) -> [String]? {
        (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\t")
    }

    private static func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TalkError("Timed out waiting for fixture.") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let components = start.duration(to: .now).components
        return Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }
}
