import AppKit
import ApplicationServices
import BlaaaCompanionLink
import Network

/// Tests the copy response over real TLS while a separate synthetic editor monitors writes.
@MainActor enum CompanionFixtureCheck {
    private static let sample = "한🙂"

    static func run(pid: pid_t, report: URL, scenario: String) async -> Bool {
        do {
            try await wait("synthetic fixture") {
                NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "local.optiontalk.ax-fixture" &&
                    snapshot(report)?.first == "ready"
            }
            let clipboardChange = NSPasteboard.general.changeCount
            let realPaste = scenario.hasPrefix("paste-")
            let stable = scenario == "paste-native" || scenario == "paste-web"
            let readyCaret = stable || (realPaste && scenario.hasSuffix("-move"))
            if readyCaret && (!AXIsProcessTrusted() || !CGPreflightPostEventAccess()) {
                throw TalkError("The candidate needs Accessibility and Post Event access for this foreground synthetic test.")
            }
            if realPaste {
                try await command("activate", report: report)
                try await wait("synthetic app becomes foreground") {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                }
            }
            let code = try PairingCode.generate()
            var captureFailure = ""
            let receiver = CompanionReceiver(captureCompatibilityCaret: {
                guard realPaste,
                      NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "local.optiontalk.ax-fixture"
                else { return nil }
                do {
                    let target = try InsertionTarget(expectedPID: pid, requireCollapsedCaret: true)
                    if target.validate() { return target }
                    captureFailure = "Caret or focused window changed during capture."
                    target.stopObserving()
                } catch {
                    captureFailure = error.localizedDescription
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                        captureFailure += " The synthetic process is not foreground."
                    } else if let field = AX.focused(in: pid) {
                        captureFailure += " \(AX.describe(field)), containingWindow=\(AX.containingWindow(of: field) != nil)"
                    } else {
                        captureFailure += " The synthetic process does not own AX focus."
                        for (scope, node) in [("system", AXUIElementCreateSystemWide()),
                                              ("app", AXUIElementCreateApplication(pid))] {
                            var value: CFTypeRef?
                            let error = AXUIElementCopyAttributeValue(node, kAXFocusedUIElementAttribute as CFString, &value)
                            if let candidate = AX.element(node, kAXFocusedUIElementAttribute) {
                                var owner: pid_t = 0
                                AXUIElementGetPid(candidate, &owner)
                                captureFailure += " \(scope): \(AX.describe(candidate)), samePID=\(owner == pid)"
                            } else {
                                captureFailure += " \(scope): AX focus error \(error.rawValue)"
                            }
                        }
                    }
                }
                return nil
            }, store: FixtureStore()) { true }
            try receiver.start(code: code, advertise: false)
            defer { receiver.stop() }
            try await wait("loopback listener") { receiver.status == L10n.text("companion.ready") && receiver.port != nil }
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
            channel.send(.stop(2, compatibilityPaste: realPaste ? true : nil))
            try await wait("release response") {
                messages.contains(.released(2, true)) || messages.contains(.released(2, false))
            }
            guard messages.last == .released(2, readyCaret) else {
                throw TalkError("Unexpected synthetic caret eligibility. \(captureFailure)")
            }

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
            if scenario == "web-move" || scenario == "paste-web-move" || scenario == "paste-native-move" {
                try await command("move", report: report)
            }
            channel.send(.stop(2)) // A duplicate stop cannot retarget the caret.
            channel.send(.final(2, sample))
            channel.send(.final(2, sample))
            let receipt = CompanionMessage.receipt(2, stable ? .inserted : .unsafe)
            try await wait("expected receipt") { messages.contains(receipt) }

            let expected: [String]
            if scenario == "secure" || scenario == "paste-secure" { expected = ["unchanged"] }
            else if stable { expected = ["ab한🙂😀cd", "ab😀cd", "1"] }
            else { expected = ["ab😀cd", "ab😀cd", "0"] }
            try await wait("independent fixture value and write count") {
                snapshot(report).map { Array($0.dropFirst()) } == expected
            }
            try await Task.sleep(for: .milliseconds(180))
            guard messages == [.ready, .released(2, readyCaret), receipt],
                  snapshot(report).map({ Array($0.dropFirst()) }) == expected,
                  stable || NSPasteboard.general.changeCount == clipboardChange else {
                throw TalkError("Duplicate delivery, unexpected fixture mutation, or clipboard changed")
            }
            print("Companion fixture \(scenario): PASS")
            return true
        } catch {
            print("Companion fixture \(scenario): \(error.localizedDescription)")
            return false
        }
    }

    private final class FixtureStore: RememberedDeviceStore {
        func load() throws -> RememberedDevice? { nil }
        func save(_ device: RememberedDevice) throws {}
        func remove() throws {}
    }

    private static func command(_ command: String, report: URL) async throws {
        try command.write(to: report.appendingPathExtension("command"), atomically: true, encoding: .utf8)
        try await wait("fixture mutation") { snapshot(report)?.first == command }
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
