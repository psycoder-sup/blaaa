import AppKit
import ApplicationServices
import BlaaaCompanionLink
import Carbon
import OptionTalkCore

@MainActor enum AX {
    static func get(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = get(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    static func focused() -> AXUIElement? { element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) }
    static func focused(in pid: pid_t) -> AXUIElement? {
        // Some providers expose focus on the app object even when the system-wide query returns no element.
        guard let focused = focused() ?? element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)
        else { return nil }
        var owner: pid_t = 0
        guard AXUIElementGetPid(focused, &owner) == .success, owner == pid else { return nil }
        return focused
    }
    static func containingWindow(of focused: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = focused
        for _ in 0..<24 {
            guard let node = current else { break }
            if let window = element(node, kAXWindowAttribute) { return window }
            if (get(node, kAXRoleAttribute) as? String) == kAXWindowRole { return node }
            if let topLevel = element(node, kAXTopLevelUIElementAttribute),
               (get(topLevel, kAXRoleAttribute) as? String) == kAXWindowRole { return topLevel }
            current = element(node, kAXParentAttribute)
        }
        return nil
    }
    static func allowsCompanionClipboardFallback() -> Bool {
        guard !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication, let focused = focused(in: app.processIdentifier),
              let role = get(focused, kAXRoleAttribute) as? String, !role.isEmpty, role != "AXUnknown" else {
            return false
        }
        return !isSecure(focused)
    }
    static func allowsDictationClipboardRecovery() -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        let focused = AX.focused() ?? NSWorkspace.shared.frontmostApplication.flatMap {
            element(AXUIElementCreateApplication($0.processIdentifier), kAXFocusedUIElementAttribute)
        }
        return focused.map { !isSecure($0) } ?? true
    }
    static func range(_ element: AXUIElement) -> CFRange? {
        guard let value = get(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }; return range
    }
    static func isSecure(_ element: AXUIElement) -> Bool {
        if IsSecureEventInputEnabled() { return true }
        var current: AXUIElement? = element
        for _ in 0..<12 {
            guard let node = current else { break }
            let identifiers = [kAXRoleAttribute, kAXSubroleAttribute].compactMap { get(node, $0) as? String }
            if identifiers.contains(where: {
                $0.localizedCaseInsensitiveContains("secure") || $0.localizedCaseInsensitiveContains("password")
            }) || (get(node, "AXProtectedContent") as? Bool == true) { return true }
            current = self.element(node, kAXParentAttribute)
        }
        return false
    }
    static func settable(_ element: AXUIElement, _ name: String) -> Bool {
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &result) == .success && result.boolValue
    }
    static func isWebContent(_ element: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        for _ in 0..<24 {
            guard let node = current else { return false }
            if get(node, kAXRoleAttribute) as? String == "AXWebArea" { return true }
            current = self.element(node, kAXParentAttribute)
        }
        return false
    }
    static func describe(_ element: AXUIElement) -> String {
        let role = get(element, kAXRoleAttribute) as? String ?? "nil"
        let subrole = get(element, kAXSubroleAttribute) as? String ?? "nil"
        let enabled = (get(element, kAXEnabledAttribute) as? Bool).map(String.init) ?? "nil"
        return "role=\(role), subrole=\(subrole), enabled=\(enabled), selectedTextSettable=\(settable(element, kAXSelectedTextAttribute)), valueSettable=\(settable(element, kAXValueAttribute)), range=\(range(element) != nil), secure=\(isSecure(element))"
    }
}

enum DictationDelivery {
    case inserted(String)
    case fallbackCopied
    case notDelivered(String)
    case unconfirmed(String)
    case protected
}

struct ProtectedInsertion: LocalizedError {
    var errorDescription: String? { L10n.text("insertion.secureInput") }
}

@MainActor protocol DictationInsertionTarget: AnyObject {
    func invalidate()
    func validate(text: String) -> Bool
    func stopObserving()
    func insert(_ text: String, allowPaste: Bool, recovery: ClipboardPaste.Recovery?,
                forceSelectedTextForFixture: Bool) async -> DictationDelivery
}

@MainActor final class InsertionTarget: DictationInsertionTarget {
    let pid: pid_t
    private let application: NSRunningApplication
    private let launchDate: Date?
    private let requiresFocusedWindow: Bool
    let element: AXUIElement
    let window: AXUIElement
    let initial: TargetFingerprint
    private(set) var invalidated = false
    private var observer: AXObserver?
    private var watched: [(AXUIElement, String)] = []
    init(expectedPID: pid_t? = nil, requireCollapsedCaret: Bool = false) throws {
        guard !IsSecureEventInputEnabled() else { throw ProtectedInsertion() }
        guard AXIsProcessTrusted() else { throw TalkError(L10n.text("insertion.requiresAX")) }
        guard let app = NSWorkspace.shared.frontmostApplication,
              expectedPID == nil || app.processIdentifier == expectedPID,
              let element = AX.focused(in: app.processIdentifier) else { throw TalkError(L10n.text("insertion.placeCursor")) }
        initial = try Self.fingerprint(pid: app.processIdentifier, element: element)
        guard let window = AX.containingWindow(of: element) else { throw TalkError(L10n.text("insertion.placeCursor")) }
        pid = app.processIdentifier; self.element = element; self.window = window
        application = app
        launchDate = app.launchDate
        requiresFocusedWindow = requireCollapsedCaret
        guard initial.editable else { throw TalkError(L10n.text("insertion.unknownEditable", AX.describe(element))) }
        if requireCollapsedCaret {
            let range = NSRange(location: initial.location, length: initial.length)
            guard launchDate != nil, initial.length == 0, Range(range, in: initial.value) != nil else {
                throw TalkError(L10n.text("insertion.editableCaretRequired"))
            }
        }
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            MainActor.assumeIsolated { Unmanaged<InsertionTarget>.fromOpaque(refcon).takeUnretainedValue().invalidated = true }
        }
        if AXObserverCreate(pid, callback, &observer) == .success, let observer {
            self.observer = observer
            let appElement = AXUIElementCreateApplication(pid)
            for (node, names) in [(appElement, [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification]),
                                  (element, [kAXSelectedTextChangedNotification, kAXValueChangedNotification, kAXUIElementDestroyedNotification])] {
                for name in names {
                    if AXObserverAddNotification(observer, node, name as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success { watched.append((node, name)) }
                }
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
    private static func fingerprint(pid: pid_t, element: AXUIElement) throws -> TargetFingerprint {
        if AX.isSecure(element) { throw ProtectedInsertion() }
        let role = AX.get(element, kAXRoleAttribute) as? String ?? ""
        guard let range = AX.range(element), let value = AX.get(element, kAXValueAttribute) as? String else {
            throw TalkError(L10n.text("insertion.unsafeSelection"))
        }
        let enabled = AX.get(element, kAXEnabledAttribute) as? Bool
        let writable = AX.settable(element, kAXSelectedTextAttribute) || AX.settable(element, kAXValueAttribute) || (AX.get(element, "AXEditable") as? Bool == true)
        // NSTextView may omit AXEnabled. Missing is not disabled; require affirmative writability instead.
        let editable = InsertionPolicy.editableField(enabled: enabled, textRole: [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role), writable: writable)
        // Reference equality is checked separately; stable labels keep the policy pure and testable.
        return TargetFingerprint(pid: pid, element: "captured", window: "captured", value: value, location: range.location, length: range.length, secure: false, editable: editable)
    }
    func invalidate() { invalidated = true }
    func validate(text: String = "check") -> Bool {
        guard !invalidated, AXIsProcessTrusted(), !application.isTerminated,
              let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
              front.launchDate == launchDate,
              let focused = AX.focused(in: pid), CFEqual(focused, element),
              let currentWindow = AX.containingWindow(of: focused), CFEqual(currentWindow, window),
              let current = try? Self.fingerprint(pid: pid, element: focused) else { invalidated = true; return false }
        if requiresFocusedWindow && !matchesFocusedWindow() { invalidated = true; return false }
        let valid = InsertionPolicy.permits(original: initial, current: current, invalidated: invalidated, text: text)
        if !valid { invalidated = true }; return valid
    }
    private func matchesFocusedWindow() -> Bool {
        guard let focusedWindow = AX.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return false }
        return CFEqual(focusedWindow, window)
    }
    func stopObserving() {
        if let observer {
            for (node, name) in watched { AXObserverRemoveNotification(observer, node, name as CFString) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil; watched = []
    }
    func insert(_ text: String, allowPaste: Bool, recovery: ClipboardPaste.Recovery? = nil,
                forceSelectedTextForFixture: Bool = false) async -> DictationDelivery {
        guard !Task.isCancelled, validate(text: text) else {
            if !Task.isCancelled, AX.isSecure(element) { return .protected }
            return .notDelivered(L10n.text("insertion.targetChanged"))
        }
        let updatedValue = NSMutableString(string: initial.value)
        updatedValue.replaceCharacters(in: NSRange(location: initial.location, length: initial.length), with: text)
        let expected = updatedValue as String
        guard !expected.utf16.elementsEqual(initial.value.utf16) else { return .inserted(L10n.text("insertion.alreadyMatches")) }

        let web = AX.isWebContent(element)
        let selectedTextWritable = AX.settable(element, kAXSelectedTextAttribute)
        // Choose a route before writing. Some web editors acknowledge AXSelectedText without applying it.
        let pasteFirst = allowPaste && web && !forceSelectedTextForFixture
        if selectedTextWritable && !pasteFirst {
            guard !Task.isCancelled, validate(text: text) else {
                if !Task.isCancelled, AX.isSecure(element) { return .protected }
                return .notDelivered(L10n.text("insertion.stoppedTargetChanged"))
            }
            let result = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
            PipelineDiagnostics.shared.record("AX_INSERT_RESPONSE", fields: ["pid": String(pid), "code": String(result.rawValue), "web": String(web)])
            // Any issued write can be asynchronous. Read it back, but never send a second write.
            if (AX.get(element, kAXValueAttribute) as? String)?.utf16.elementsEqual(expected.utf16) != true {
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            if !Task.isCancelled, verifyValue(expected, route: "ax", textLength: text.count) {
                return .inserted(L10n.text("insertion.confirmed"))
            }
            return .unconfirmed(L10n.text("insertion.unconfirmed"))
        }
        guard allowPaste, !forceSelectedTextForFixture else {
            return .notDelivered(L10n.text("insertion.directUnsupported"))
        }
        do {
            switch try await paste(text, expected: expected, forCompanion: false, recovery: recovery) {
            case .inserted: return .inserted(L10n.text("insertion.pasteConfirmed"))
            case .copiedToMacClipboard: return .fallbackCopied
            case .unconfirmed, .unsafe:
                return .unconfirmed(L10n.text("insertion.pasteUnconfirmed"))
            }
        } catch {
            // The paste transport only throws before posting Command–V.
            return .notDelivered(error.localizedDescription)
        }
    }

    func pasteCompanionText(_ text: String, isCurrent: () -> Bool,
                            fallback: ClipboardPaste.Fallback?) async throws -> Delivery {
        guard initial.length == 0, validate(text: text) else {
            throw TalkError(L10n.text("insertion.companionCaretChanged"))
        }
        let expected = NSMutableString(string: initial.value)
        expected.insert(text, at: initial.location)
        return try await paste(text, expected: expected as String, forCompanion: true,
                               isCurrent: isCurrent, fallback: fallback)
    }

    private func paste(_ text: String, expected: String, forCompanion: Bool,
                       isCurrent: () -> Bool = { true }, fallback: ClipboardPaste.Fallback? = nil,
                       recovery: ClipboardPaste.Recovery? = nil) async throws -> Delivery {
        guard CGPreflightPostEventAccess() else {
            throw TalkError(L10n.text("insertion.pastePermission"))
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else {
            throw TalkError(L10n.text("insertion.pasteSafety"))
        }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: 0x4F50544B)
        }
        let result = try await ClipboardPaste.run(text, on: recovery?.board ?? NSPasteboard.general,
                                                  fallback: recovery?.fallback ?? fallback,
                                                  expectedClipboardChange: recovery?.fallback.changeAtRelease,
                                                  verifyPaste: forCompanion ? nil : {
            self.verifyValue(expected, route: "paste", textLength: text.count)
        }, canPost: {
            self.validate(text: text) &&
                CGEventSource.flagsState(.combinedSessionState)
                    .intersection([.maskAlternate, .maskCommand, .maskControl, .maskShift]).isEmpty &&
                isCurrent()
        }, post: {
            // The process chooses its responder when it handles this queued Command–V.
            down.postToPid(self.pid)
            up.postToPid(self.pid)
        })
        switch result {
        case .copiedWithoutPosting: return .copiedToMacClipboard
        case .unconfirmed: return .unconfirmed
        case .posted: break
        }
        guard forCompanion else { return .inserted }
        guard !Task.isCancelled, !application.isTerminated, matchesFocusedWindow(),
              let focused = AX.focused(in: pid), CFEqual(focused, element),
              let currentWindow = AX.containingWindow(of: focused), CFEqual(currentWindow, window),
              !AX.isSecure(focused),
              (AX.get(element, kAXValueAttribute) as? String)?.utf16.elementsEqual(expected.utf16) == true
        else { return .unconfirmed }
        return .inserted
    }

    private func verifyValue(_ expected: String, route: String, textLength: Int) -> Bool {
        let actual = AX.get(element, kAXValueAttribute) as? String
        if actual?.utf16.elementsEqual(expected.utf16) == true {
            PipelineDiagnostics.shared.record("AX_INSERT_VERIFIED", fields: ["pid": String(pid), "characters": String(textLength), "route": route])
            return true
        }
        let state = actual == nil ? "unavailable" : actual == initial.value ? "unchanged" : "different"
        PipelineDiagnostics.shared.record("AX_INSERT_UNVERIFIED", fields: ["pid": String(pid), "route": route, "valueState": state])
        return false
    }
}

@MainActor protocol InsertionPasteboard {
    var changeCount: Int { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
    func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
}

extension NSPasteboard: InsertionPasteboard {}

/// Coordinates temporary clipboard ownership across the two Blaaa dictation paths.
@MainActor enum ClipboardPaste {
    private(set) static var busy = false

    struct Fallback {
        let changeAtRelease: Int
        let allowsCopy: @MainActor () -> Bool
    }

    @MainActor struct Recovery {
        let board: any InsertionPasteboard
        let fallback: Fallback

        func copy(_ text: String) -> Bool { ClipboardPaste.copy(text, on: board, fallback: fallback) }
    }

    enum Outcome { case posted, copiedWithoutPosting, unconfirmed }

    static func copy(_ text: String, on clipboard: any InsertionPasteboard = NSPasteboard.general, fallback: Fallback) -> Bool {
        guard !busy, !Task.isCancelled, clipboard.changeCount == fallback.changeAtRelease,
              fallback.allowsCopy() else { return false }
        // Unlike a temporary paste, this is deliberately the new user clipboard content.
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string), clipboard.changeCount == fallback.changeAtRelease else { return false }
        let ownedChange = clipboard.prepareForNewContents(with: .currentHostOnly)
        return clipboard.changeCount == ownedChange && clipboard.writeObjects([item]) && clipboard.changeCount == ownedChange
    }

    static func run(_ text: String, on clipboard: any InsertionPasteboard = NSPasteboard.general,
                    fallback: Fallback? = nil, expectedClipboardChange: Int? = nil, verifyPaste: (() -> Bool)? = nil,
                    canPost: () -> Bool, post: () -> Void) async throws -> Outcome {
        guard !busy, !Task.isCancelled, canPost() else {
            throw TalkError(L10n.text("insertion.pasteStateChanged"))
        }
        busy = true
        defer { busy = false }

        let originalChange = clipboard.changeCount
        if let expectedClipboardChange, originalChange != expectedClipboardChange {
            throw TalkError(L10n.text("insertion.clipboardChanged"))
        }
        let saved = try (clipboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw TalkError(L10n.text("insertion.clipboardPreserve"))
                }
            }
            return copy
        }
        let payload = NSPasteboardItem()
        guard payload.setString(text, forType: .string), canPost(), !Task.isCancelled,
              clipboard.changeCount == originalChange else {
            throw TalkError(L10n.text("insertion.pasteSafety"))
        }
        let ownedChange = clipboard.prepareForNewContents(with: .currentHostOnly)
        var keepFallback = false
        defer {
            if !keepFallback && InsertionPolicy.shouldRestoreClipboard(ownedChange: ownedChange, currentChange: clipboard.changeCount) {
                let restoredChange = clipboard.prepareForNewContents(with: .currentHostOnly)
                if !saved.isEmpty, clipboard.changeCount == restoredChange { _ = clipboard.writeObjects(saved) }
            }
        }
        guard clipboard.changeCount == ownedChange, clipboard.writeObjects([payload]) else {
            throw TalkError(L10n.text("insertion.clipboardWrite"))
        }
        guard canPost(), !Task.isCancelled, clipboard.changeCount == ownedChange else {
            if let fallback, originalChange == fallback.changeAtRelease, !Task.isCancelled,
               fallback.allowsCopy(), clipboard.changeCount == ownedChange {
                keepFallback = true
                return .copiedWithoutPosting
            }
            throw TalkError(L10n.text("insertion.targetOrClipboardChanged"))
        }
        post()
        // Keep the already queued event from reading the restored clipboard on cancellation.
        await Task.detached {
            try? await Task.sleep(for: .milliseconds(400))
        }.value
        if let verifyPaste, Task.isCancelled || !verifyPaste() {
            return .unconfirmed
        }
        return .posted
    }
}
