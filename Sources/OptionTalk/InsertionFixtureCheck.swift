import AppKit

/// Runs only against the separate, purpose-built fixture process, with a fixed test payload.
@MainActor enum InsertionFixtureCheck {
    static func run(pid: pid_t, mode: String) async -> Bool {
        do {
            guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "local.optiontalk.ax-fixture" else {
                throw TalkError("Fixture process identity mismatch")
            }
            let target: InsertionTarget
            do { target = try InsertionTarget(expectedPID: pid) }
            catch {
                if mode == "secure", NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                   let focused = AX.focused(), AX.isSecure(focused) {
                    print("secure target rejected: PASS")
                    return true
                }
                throw error
            }
            defer { target.stopObserving() }
            guard target.pid == pid, target.initial.value == "ab😀cd",
                  target.initial.location == 2, target.initial.length == 2 else {
                throw TalkError("Fixture target or selected range mismatch")
            }
            print("capture \(AX.describe(target.element)) web=\(AX.isWebContent(target.element))")
            if mode == "moved" { target.invalidate() }
            target.stopObserving()
            let delivery = await target.insert("한🙂", allowPaste: ["paste", "noop", "moved"].contains(mode),
                                               forceSelectedTextForFixture: mode == "baseline")
            let verified: Bool
            switch delivery {
            case .inserted: verified = true
            case .unconfirmed(let reason), .notDelivered(let reason):
                print("insertion: \(reason)")
                verified = false
            case .protected, .fallbackCopied: verified = false
            }
            try await Task.sleep(nanoseconds: 600_000_000)
            let observed = AX.get(target.element, kAXValueAttribute) as? String
            let expectsMutation = !["noop", "moved", "baseline"].contains(mode)
            let expected = expectsMutation ? "ab한🙂cd" : "ab😀cd"
            let match = observed == expected
            let result = match && verified == expectsMutation
            print("verified=\(verified) exactAfterDelay=\(match) unchanged=\(observed == "ab😀cd") result=\(result ? "PASS" : "FAIL")")
            return result
        } catch {
            print("capture failed: \(error.localizedDescription)")
            return false
        }
    }
}
