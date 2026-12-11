import AppKit
import ApplicationServices
import BlaaaCompanionLink
import Network

/// A synthetic transcript sent over real TLS into a separately launched, PID-restricted fixture.
@MainActor enum CompanionFixtureCheck {
    private static let sample = "한🙂"

    static func run(pid: pid_t, report: URL, scenario: String) async -> Bool {
        do {
            guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "local.optiontalk.ax-fixture",
                  AXIsProcessTrusted() else { throw TalkError("Fixture identity or existing Accessibility grant is missing") }
            let web = scenario.hasPrefix("web")
            let secure = scenario == "secure" || scenario == "web-secure"
            try await wait("focused fixture") {
                guard snapshot(report)?.first == "ready",
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let focused = AX.focused() else { return false }
                if secure { return AX.isSecure(focused) }
                if web {
                    return AX.isWebContent(focused) && !AX.isSecure(focused) &&
                        AX.range(focused)?.location == 2 && AX.range(focused)?.length == 0
                }
                return true
            }
            if web && !secure {
                // Show that the same WebKit caret is eligible for the existing manual route.
                let manualTarget = try InsertionTarget(expectedPID: pid)
                defer { manualTarget.stopObserving() }
                guard manualTarget.validate() else { throw TalkError("WebKit caret failed manual-path validation") }
            }
            let clipboardChange = NSPasteboard.general.changeCount
            let code = try PairingCode.generate()
            let receiver = CompanionReceiver(expectedPID: pid) { true }
            try receiver.start(code: code, advertise: false)
            defer { receiver.stop() }
            try await wait("loopback listener") { receiver.status == "Ready to pair" && receiver.port != nil }
            guard let port = receiver.port else { return false }
            let channel = CompanionChannel(NWConnection(host: "127.0.0.1", port: port, using: code.parameters()))
            defer { channel.close() }
            var messages: [CompanionMessage] = []
            var closed = false
            channel.onMessage = { messages.append($0) }
            channel.onClose = { closed = true }
            channel.start()
            try await wait("authenticated channel") { messages.contains(.ready) || closed }
            guard messages.contains(.ready) else {
                throw TalkError("TLS connection closed before receiver ready. Receiver status: \(receiver.status)")
            }

            channel.send(.final(1, sample))
            channel.send(.stop(2))
            let captured = CompanionMessage.released(2, !secure && !web)
            try await wait("release-time caret captured or securely rejected") { messages.contains(captured) }

            if scenario == "move" || scenario == "roundtrip" {
                try await command("move", report: report)
            }
            if scenario == "roundtrip" {
                try await command("return-caret", report: report)
            }
            if scenario == "focus" || scenario == "web-focus" {
                try await command("focus", report: report)
            }
            if scenario == "recreate" || scenario == "web-recreate" {
                try await command("recreate", report: report)
            }
            if scenario == "web-move" {
                try await command("move", report: report)
            }
            let shouldInsert = scenario == "insert"
            channel.send(.stop(2)) // A duplicate stop cannot retarget the caret.
            channel.send(.final(2, sample))
            channel.send(.final(2, sample))
            let receipt = CompanionMessage.receipt(2, shouldInsert ? .inserted : .unsafe)
            try await wait("expected receipt") { messages.contains(receipt) }

            let expected = scenario == "secure" ? ["unchanged"] :
                [shouldInsert ? "ab한🙂😀cd" : "ab😀cd", "ab😀cd", shouldInsert ? "1" : "0"]
            try await wait("independent fixture value and write count") {
                snapshot(report).map { Array($0.dropFirst()) } == expected
            }
            try await Task.sleep(for: .milliseconds(180))
            guard messages.filter({ $0 == receipt }).count == 1,
                  snapshot(report).map({ Array($0.dropFirst()) }) == expected,
                  NSPasteboard.general.changeCount == clipboardChange else {
                throw TalkError("Duplicate delivery, unexpected fixture mutation, or clipboard changed")
            }
            print("Companion fixture \(scenario): PASS")
            return true
        } catch {
            print("Companion fixture \(scenario): \(error.localizedDescription)")
            return false
        }
    }

    private static func command(_ command: String, report: URL) async throws {
        try command.write(to: report.appendingPathExtension("command"), atomically: true, encoding: .utf8)
        try await wait("fixture mutation") { snapshot(report)?.first == command }
        // Allow AXObserver's run loop notification to be delivered before transmitting the final.
        try await Task.sleep(for: .milliseconds(100))
    }

    private static func snapshot(_ url: URL) -> [String]? {
        (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\t")
    }

    private static func wait(_ phase: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw TalkError("Timed out waiting for \(phase)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
