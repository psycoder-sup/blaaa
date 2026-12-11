import AppKit
import ApplicationServices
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
            let subrole = get(node, kAXSubroleAttribute) as? String ?? ""
            if subrole.localizedCaseInsensitiveContains("secure") || subrole.localizedCaseInsensitiveContains("password") { return true }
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

@MainActor final class InsertionTarget {
    let pid: pid_t
    let element: AXUIElement
    let window: AXUIElement
    let initial: TargetFingerprint
    private(set) var invalidated = false
    private var observer: AXObserver?
    private var watched: [(AXUIElement, String)] = []
    init(expectedPID: pid_t? = nil, requireCaretObservation: Bool = false) throws {
        guard AXIsProcessTrusted() else { throw TalkError("손쉬운 사용 권한이 필요합니다.") }
        guard let app = NSWorkspace.shared.frontmostApplication,
              expectedPID == nil || app.processIdentifier == expectedPID,
              let element = AX.focused(),
              let window = AX.element(element, kAXWindowAttribute) else { throw TalkError("입력할 텍스트 필드에 커서를 놓아 주세요.") }
        pid = app.processIdentifier; self.element = element; self.window = window
        var elementPID: pid_t = 0
        AXUIElementGetPid(element, &elementPID)
        guard elementPID == pid else { throw TalkError("입력 대상 앱이 일치하지 않습니다.") }
        initial = try Self.fingerprint(pid: pid, element: element)
        guard !initial.secure else { throw TalkError("Secure Input 또는 보안 필드라 입력하지 않습니다. \(AX.describe(element))") }
        guard initial.editable else { throw TalkError("편집 가능한 필드인지 확인하지 못했습니다. \(AX.describe(element))") }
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
        if requireCaretObservation {
            let required = [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
                            kAXSelectedTextChangedNotification, kAXValueChangedNotification]
            // PID-addressed paste is queued to an app. It cannot bind delivery to this AX element.
            guard initial.length == 0, !AX.isWebContent(element), AX.settable(element, kAXSelectedTextAttribute),
                  required.allSatisfy({ name in watched.contains { $0.1 == name } }), validate() else {
                stopObserving()
                throw TalkError("The companion needs an observable native text caret.")
            }
        }
    }
    private static func fingerprint(pid: pid_t, element: AXUIElement) throws -> TargetFingerprint {
        if AX.isSecure(element) { throw TalkError("Secure Input 또는 보안 필드라 입력하지 않습니다.") }
        let role = AX.get(element, kAXRoleAttribute) as? String ?? ""
        guard let range = AX.range(element), let value = AX.get(element, kAXValueAttribute) as? String else {
            throw TalkError("이 필드는 안전한 선택 범위 확인을 지원하지 않습니다.")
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
        guard !invalidated, AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focused = AX.focused(), CFEqual(focused, element),
              let currentWindow = AX.element(focused, kAXWindowAttribute), CFEqual(currentWindow, window),
              let current = try? Self.fingerprint(pid: pid, element: focused) else { invalidated = true; return false }
        let valid = InsertionPolicy.permits(original: initial, current: current, invalidated: invalidated, text: text)
        if !valid { invalidated = true }; return valid
    }
    func stopObserving() {
        if let observer {
            for (node, name) in watched { AXObserverRemoveNotification(observer, node, name as CFString) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil; watched = []
    }
    /// The companion issues one direct write to this element. It never posts events or uses the clipboard.
    func writeCompanionText(_ text: String) -> (() -> Bool)? {
        guard initial.length == 0, !AX.isWebContent(element), AX.settable(element, kAXSelectedTextAttribute),
              validate(text: text) else { return nil }
        let expected = NSMutableString(string: initial.value)
        expected.insert(text, at: initial.location)
        _ = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
        return { [element] in
            (AX.get(element, kAXValueAttribute) as? String)?.utf16.elementsEqual((expected as String).utf16) == true
        }
    }
    func insert(_ text: String, allowPaste: Bool, forceSelectedTextForFixture: Bool = false) async throws -> String {
        guard validate(text: text) else { throw TalkError("입력 대상이나 커서가 바뀌었습니다. 패널에서 텍스트를 복사해 주세요.") }
        let updatedValue = NSMutableString(string: initial.value)
        updatedValue.replaceCharacters(in: NSRange(location: initial.location, length: initial.length), with: text)
        let expected = updatedValue as String
        guard !expected.utf16.elementsEqual(initial.value.utf16) else { return "선택한 텍스트가 이미 인식 결과와 같습니다." }

        let web = AX.isWebContent(element)
        let selectedTextWritable = AX.settable(element, kAXSelectedTextAttribute)
        // Choose a route before writing. Some web editors acknowledge AXSelectedText without applying it.
        let pasteFirst = allowPaste && web && !forceSelectedTextForFixture
        if selectedTextWritable && !pasteFirst {
            guard validate(text: text), !Task.isCancelled else { throw TalkError("입력 대상이 바뀌어 중단했습니다.") }
            let result = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
            PipelineDiagnostics.shared.record("AX_INSERT_RESPONSE", fields: ["pid": String(pid), "code": String(result.rawValue), "web": String(web)])
            // Any issued write can be asynchronous. Read it back, but never send a second write.
            if (AX.get(element, kAXValueAttribute) as? String)?.utf16.elementsEqual(expected.utf16) != true {
                try await Task.sleep(nanoseconds: 180_000_000)
            }
            if verifyValue(expected, route: "ax", textLength: text.count) {
                return "대상 필드에 입력된 것을 확인했습니다."
            }
            let hint = web && !allowPaste ? " 다음 받아쓰기부터 설정의 웹 입력 호환을 켤 수 있습니다." : ""
            throw TalkError("직접 입력 후 대상 필드 반영을 확인하지 못했습니다. 패널에서 텍스트를 복사해 주세요." + hint)
        }
        guard allowPaste, !forceSelectedTextForFixture else {
            throw TalkError("이 필드는 직접 입력을 지원하지 않습니다. 패널의 텍스트를 복사하거나 설정에서 붙여넣기를 허용해 주세요.")
        }
        guard CGPreflightPostEventAccess() else { throw TalkError("이 앱의 붙여넣기 전송 권한을 확인할 수 없습니다. 패널에서 텍스트를 복사해 주세요.") }
        guard validate(text: text), !CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate),
              !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand),
              !CGEventSource.flagsState(.combinedSessionState).contains(.maskControl),
              !CGEventSource.flagsState(.combinedSessionState).contains(.maskShift) else {
            throw TalkError("커서나 보조 키 상태가 바뀌어 붙여넣기를 중단했습니다.")
        }
        let clipboard = NSPasteboard.general
        // Snapshot every advertised representation before clearing anything. Abort on lazy/unreadable data.
        let originalChange = clipboard.changeCount
        var saved: [[NSPasteboard.PasteboardType: Data]] = []
        for item in clipboard.pasteboardItems ?? [] {
            var record: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { throw TalkError("기존 클립보드를 안전하게 보존할 수 없습니다.") }
                record[type] = data
            }
            saved.append(record)
        }
        guard clipboard.changeCount == originalChange, validate(text: text),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else { throw TalkError("붙여넣기 전 안전 확인에 실패했습니다.") }
        clipboard.clearContents()
        guard clipboard.setString(text, forType: .string) else { restore(saved, to: clipboard); throw TalkError("클립보드 쓰기에 실패했습니다.") }
        let ownedChange = clipboard.changeCount
        guard clipboard.changeCount == ownedChange, validate(text: text), !Task.isCancelled else {
            if clipboard.changeCount == ownedChange { restore(saved, to: clipboard) }
            throw TalkError("대상 또는 클립보드 변경으로 붙여넣기를 취소했습니다.")
        }
        down.flags = .maskCommand; up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: 0x4F50544B)
        up.setIntegerValueField(.eventSourceUserData, value: 0x4F50544B)
        // PID-addressed events cannot be routed into another frontmost application.
        down.postToPid(pid); up.postToPid(pid)
        try? await Task.sleep(nanoseconds: 400_000_000)
        if InsertionPolicy.shouldRestoreClipboard(ownedChange: ownedChange, currentChange: clipboard.changeCount) { restore(saved, to: clipboard) }
        guard verifyValue(expected, route: "paste", textLength: text.count) else {
            throw TalkError("붙여넣기 후 대상 필드 반영을 확인하지 못했습니다. 입력란을 확인한 뒤 필요하면 패널에서 복사해 주세요.")
        }
        return "대상 필드에 붙여넣은 것을 확인했습니다."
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
    private func restore(_ saved: [[NSPasteboard.PasteboardType: Data]], to pasteboard: NSPasteboard) {
        let items = saved.map { data in
            let item = NSPasteboardItem(); for (type, bytes) in data { item.setData(bytes, forType: type) }; return item
        }
        pasteboard.clearContents(); if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
