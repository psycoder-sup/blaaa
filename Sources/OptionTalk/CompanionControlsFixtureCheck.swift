import AppKit
import ApplicationServices
import BlaaaCompanionLink

/// Drives this process’s visible controls over Accessibility using a loopback-only receiver.
@MainActor enum CompanionControlsFixtureCheck {
    static func run(_ app: AppDelegate) async -> Bool {
        defer { app.companion.stop() }
        guard AXIsProcessTrusted() else {
            print("Companion controls fixture needs the existing Accessibility grant")
            return false
        }
        do {
            app.showTest()
            guard let window = app.testWindow, let editor = app.testEditor else {
                throw TalkError("Dedicated test window did not open")
            }
            let caret = NSRange(location: 2, length: 0)
            editor.setSelectedRange(caret)
            let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            let test = try await visibleWindow(window.title, from: application)

            guard app.companion.status == L10n.text("companion.off"), !app.companion.enabled,
                  find("BlaaaCompanionShowCode", in: test) == nil else {
                throw TalkError("Receiver must start off")
            }

            try await press("BlaaaCompanionToggle", in: test)
            try await wait("pairing sheet opened and listener ready") {
                window.attachedSheet != nil && app.companion.status == L10n.text("companion.ready")
            }
            if PairingEnrollment.current.usesLocalPIN {
                guard let displayed = app.companion.pairingCode?.display,
                      displayed.utf8.count == 4, displayed.utf8.allSatisfy({ (48...57).contains($0) }) else {
                    throw TalkError("The provisioned test receiver did not prepare four numeric digits")
                }
            }
            try await press("BlaaaPairingDone", in: test)
            try await wait("pairing sheet closed and original caret restored") {
                window.attachedSheet == nil && window.firstResponder === editor && editor.selectedRange() == caret
            }

            try await press("BlaaaCompanionShowCode", in: test)
            try await wait("pairing sheet reopened") { window.attachedSheet != nil }
            try await press("BlaaaPairingDone", in: test)
            try await wait("caret restored after showing code again") {
                window.attachedSheet == nil && window.firstResponder === editor && editor.selectedRange() == caret
            }

            app.presentSettings(.companion)
            guard let settingsWindow = app.settingsWindow?.window else {
                throw TalkError("Settings did not open")
            }
            let settings = try await visibleWindow(settingsWindow.title, from: application)
            _ = try await visibleControl("BlaaaCompanionShowCode", in: settings)
            try await press("BlaaaCompanionToggle", in: settings)
            try await wait("both windows reflect off and the code is revoked") {
                app.companion.status == L10n.text("companion.off") && app.companion.pairingCode == nil &&
                    find("BlaaaCompanionShowCode", in: test) == nil &&
                    find("BlaaaCompanionShowCode", in: settings) == nil
            }
            try await press("BlaaaCompanionToggle", in: settings)
            try await wait("Settings opened its pairing sheet") {
                settingsWindow.attachedSheet != nil && app.companion.status == L10n.text("companion.ready")
            }
            try await press("BlaaaPairingDone", in: settings)
            try await wait("Settings pairing sheet dismissed") { settingsWindow.attachedSheet == nil }
            app.showTest()
            try await press("BlaaaCompanionToggle", in: test)
            try await wait("test window turned the receiver off") { app.companion.status == L10n.text("companion.off") }
            print("Companion controls fixture: PASS (Settings and test field, shared on/off, pairing dismissal, caret)")
            return true
        } catch {
            print("Companion controls fixture: \(error.localizedDescription)")
            return false
        }
    }

    private static func visibleWindow(_ title: String, from application: AXUIElement) async throws -> AXUIElement {
        var result: AXUIElement?
        try await wait("visible fixture window") {
            let windows = AX.get(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
            result = windows.first { AX.get($0, kAXTitleAttribute) as? String == title }
            return result != nil
        }
        guard let result else { throw TalkError("Fixture window inaccessible") }
        return result
    }

    private static func visibleControl(_ id: String, in root: AXUIElement) async throws -> AXUIElement {
        var control: AXUIElement?
        try await wait("control \(id)") {
            control = find(id, in: root)
            return control != nil
        }
        guard let control else { throw TalkError("Fixture control inaccessible") }
        return control
    }

    private static func press(_ id: String, in root: AXUIElement) async throws {
        let control = try await visibleControl(id, in: root)
        guard AXUIElementPerformAction(control, kAXPressAction as CFString) == .success else {
            throw TalkError("Accessibility press failed for \(id)")
        }
    }

    private static func find(_ identifier: String, in element: AXUIElement, depth: Int = 12) -> AXUIElement? {
        if AX.get(element, kAXIdentifierAttribute) as? String == identifier { return element }
        guard depth > 0 else { return nil }
        let children = AX.get(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        for child in children {
            if let hit = find(identifier, in: child, depth: depth - 1) { return hit }
        }
        return nil
    }

    private static func wait(_ phase: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw TalkError("Timed out waiting for \(phase)") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}
