import AppKit
import OptionTalkCore

struct TalkError: Error { init(_ message: String) {} }
enum L10n { static func text(_ key: String, _ arguments: CVarArg...) -> String { key } }
@MainActor final class PipelineDiagnostics {
    static let shared = PipelineDiagnostics()
    func record(_ event: String, fields: [String: String]) {}
}

@MainActor final class MemoryBoard: InsertionPasteboard {
    var changeCount = 0
    var pasteboardItems: [NSPasteboardItem]? = []
    var failures = 0
    var afterWrite: (() -> Void)?
    func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
        changeCount += 1; pasteboardItems = []; return changeCount
    }
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        if failures > 0 { failures -= 1; return false }
        pasteboardItems = objects.compactMap { $0 as? NSPasteboardItem }
        let callback = afterWrite; afterWrite = nil; callback?()
        return true
    }
    func seed(_ text: String) {
        _ = prepareForNewContents(with: [])
        let item = NSPasteboardItem(); item.setString(text, forType: .string)
        _ = writeObjects([item])
    }
    var text: String { pasteboardItems?.first?.string(forType: .string) ?? "" }
}

@MainActor final class PrivateMenuRecipient: NSObject {
    let editor = NSTextView(frame: .zero)
    let payload = "synthetic"
    @objc func fixturePaste(_ sender: Any?) {
        editor.insertText(payload, replacementRange: editor.selectedRange())
    }
}

@main struct Checks {
    @MainActor static func main() async throws {
        var checks = 0
        func expect(_ value: Bool, _ name: String) {
            guard value else { fatalError("FAIL \(name)") }
            checks += 1; print("PASS \(name)")
        }
        expect(InsertionPolicy.pasteFirst(allowed: true, web: false, bundleID: "com.openai.codex"), "ChatGPT native editor uses paste first")
        expect(!InsertionPolicy.pasteFirst(allowed: false, web: true, bundleID: "com.openai.codex"), "disabled paste remains disabled")
        expect(InsertionPolicy.pasteFirst(allowed: true, web: false, bundleID: "other"), "all permitted native targets prefer menu transaction")
        expect(InsertionPolicy.confirms(expected: "prefix\ninsert\nsuffix", actual: "prefix\r\ninsert\r\nsuffix"), "exact edit with canonical line terminators")
        expect(!InsertionPolicy.confirms(expected: "prefix insert suffix", actual: "other prefix insert suffix"), "substring is not confirmation")
        expect(!InsertionPolicy.confirms(expected: "prefix insert suffix", actual: "prefix insert insert suffix"), "duplicate is not confirmation")
        expect(!InsertionPolicy.confirms(expected: "insert", actual: nil), "unreadable is not confirmation")
        for title in ["Paste", "붙여넣기", "Coller"] {
            expect(InsertionPolicy.standardPasteMenu(title: title, identifier: nil, key: "v", modifiers: 0, enabled: true, inEdit: true, localizedPaste: "Coller"), "localized exact standard paste \(title)")
        }
        expect(InsertionPolicy.standardPasteMenu(title: "Paste", identifier: "paste:", key: "v", modifiers: 0, enabled: true, inEdit: true, localizedPaste: "Paste"), "accept standard paste identifier")
        expect(!InsertionPolicy.standardPasteMenu(title: "Paste", identifier: "paste-special", key: "v", modifiers: 0, enabled: true, inEdit: true, localizedPaste: "Paste"), "reject conflicting action identifier")
        for title in ["Paste and Match Style", "Paste Special", "붙여넣기 및 스타일 일치"] {
            expect(!InsertionPolicy.standardPasteMenu(title: title, identifier: nil, key: "v", modifiers: 0, enabled: true, inEdit: true, localizedPaste: "Paste"), "reject similar action \(title)")
        }
        for (enabled, edit, flags) in [(false, true, 0), (true, false, 0), (true, true, 1)] {
            expect(!InsertionPolicy.standardPasteMenu(title: "Paste", identifier: nil, key: "v", modifiers: flags, enabled: enabled, inEdit: edit, localizedPaste: "Paste"), "reject disabled wrong parent or modifiers")
        }
        do {
            let recipient = PrivateMenuRecipient()
            let menu = NSMenu(title: "Edit"); menu.autoenablesItems = false
            let item = NSMenuItem(title: "Paste", action: #selector(PrivateMenuRecipient.fixturePaste(_:)), keyEquivalent: "v")
            item.target = recipient; menu.addItem(item)
            recipient.editor.string = "abcd"; recipient.editor.setSelectedRange(NSRange(location: 2, length: 0))
            menu.performActionForItem(at: 0)
            expect(recipient.editor.string == "absyntheticcd" && recipient.editor.window == nil, "AppKit menu action inserts at offscreen caret using private payload")
            recipient.editor.string = "abXXcd"; recipient.editor.setSelectedRange(NSRange(location: 2, length: 2))
            menu.performActionForItem(at: 0)
            expect(recipient.editor.string == "absyntheticcd", "AppKit menu action replaces offscreen selection")
        }
        for scenario in ["menu", "missing", "ambiguous", "cancelled", "changedTarget", "newCopy", "timeout", "error", "late", "noEffect", "wrongModifiers", "nestedSimilar", "budget"] {
            typealias A = MenuPasteTransport.Attributes<Int>
            var tree: [Int: A] = [0: .init(role: "AXMenuBar", title: "", children: [1]),
                1: .init(role: "AXMenuBarItem", title: "편집", children: [2]),
                2: .init(role: "AXMenu", title: "", children: [3]),
                3: .init(role: "AXMenuItem", title: "붙여넣기", key: "v", modifiers: 0, enabled: true)]
            if scenario == "missing" { tree[2] = .init(role: "AXMenu", title: "") }
            if scenario == "ambiguous" { tree[2] = .init(role: "AXMenu", title: "", children: [3, 4]); tree[4] = tree[3] }
            if scenario == "wrongModifiers" { tree[3] = .init(role: "AXMenuItem", title: "붙여넣기", key: "v", modifiers: 1, enabled: true) }
            if scenario == "nestedSimilar" {
                tree[2] = .init(role: "AXMenu", title: "", children: [4])
                tree[4] = .init(role: "AXMenuItem", title: "Paste Special", children: [5])
                tree[5] = .init(role: "AXMenu", title: "", children: [3])
            }
            var valid = scenario != "cancelled", owned = true, presses = 0, keys = 0, reads = 0
            let result = MenuPasteTransport.issue(discover: {
                let found = MenuPasteTransport.find(root: 0, editNames: ["Edit", "편집"], localizedPaste: "Paste",
                    safe: { valid }, withinBudget: { scenario != "budget" }, read: { node in reads += 1; return tree[node]! })
                if scenario == "changedTarget" { valid = false }
                if scenario == "newCopy" { owned = false }
                return found
            }, safe: { valid }, ownsClipboard: { owned }, canKey: { true }, press: { _ in
                presses += 1; return !["timeout", "error"].contains(scenario)
            }, key: { keys += 1 })
            let stopped = ["ambiguous", "cancelled", "changedTarget", "newCopy", "budget"].contains(scenario)
            let fallback = ["missing", "wrongModifiers", "nestedSimilar"].contains(scenario)
            expect(presses == (stopped || fallback ? 0 : 1) && keys == (fallback ? 1 : 0), "production discovery+issuance counters \(scenario)")
            if stopped { expect(result == .stopped, "production safety stop \(scenario)") }
            if ["timeout", "error"].contains(scenario) { expect(result == .menuUncertain && keys == 0, "ambiguous AXPress cannot fall through \(scenario)") }
            if scenario == "cancelled" { expect(reads == 0, "cancel before AX boundary") }
        }
        let payload = "합성 final 😀"
        // This object models a known nonprotected current session, without any AX lookup.
        func setup() -> (MemoryBoard, ClipboardPaste.Recovery) {
            let board = MemoryBoard(); board.seed("old")
            return (board, .init(board: board, fallback: .init(changeAtRelease: board.changeCount) { true }))
        }
        for scenario in ["late", "timeoutLate", "noEffect"] {
            let (board, recovery) = setup(); var presses = 0, keys = 0
            let outcome = try await ClipboardPaste.run(payload, on: board, recovery: recovery,
                verifyPaste: {
                    try? await Task.sleep(for: .milliseconds(80))
                    return scenario != "noEffect"
                }, canPost: { true }, dispatch: { owned in
                    let state = MenuPasteTransport.issue(discover: { .candidate(0) }, safe: { true },
                        ownsClipboard: { board.changeCount == owned }, canKey: { true },
                        press: { _ in presses += 1; return scenario != "timeoutLate" }, key: { keys += 1 })
                    expect(state != .stopped, "production transaction issued \(scenario)")
                })
            expect(presses == 1 && keys == 0 && board.text == "old", "production transaction delayed result never retransmits \(scenario)")
            expect(outcome == (scenario == "noEffect" ? .unconfirmed : .posted), "delivery confirmation separate from issuance \(scenario)")
        }
        do {
            let (board, recovery) = setup(); var issues = 0
            let outcome = try await ClipboardPaste.run(payload, on: board, recovery: recovery,
                verifyPaste: { false }, canPost: { true }, dispatch: { owned in
                    expect(board.changeCount == owned, "dispatch receives ownership receipt")
                    issues += 1 // Model an AX timeout: delivery unknown, never throw/repost.
                })
            expect(outcome == .unconfirmed && issues == 1 && board.text == "old", "unknown menu delivery never reposts and restores board")
        }
        do {
            let (board, recovery) = setup()
            do {
                _ = try await ClipboardPaste.run(payload, on: board, recovery: recovery,
                    canPost: { true }, dispatch: { _ in throw TalkError("pre-dispatch safety stop") })
                expect(false, "safety rejection must throw")
            } catch { expect(board.text == "old", "pre-dispatch rejection restores board") }
        }
        do {
            let (board, recovery) = setup(); var posts = 0
            var editor = ""
            let result = try await ClipboardPaste.run(payload, on: board, recovery: recovery,
                verifyPaste: {
                    try? await Task.sleep(for: .milliseconds(80))
                    editor = payload
                    return InsertionPolicy.confirms(expected: payload, actual: editor)
                }, canPost: { true }, post: { posts += 1 })
            expect(result == .posted && posts == 1 && board.text == "old", "late read-only confirmation avoids recovery and restores board")
        }
        do {
            let (board, recovery) = setup()
            expect(recovery.copyResult(payload) == .ready && board.text == payload, "direct unconfirmed manual payload")
            // No input is reissued by copying. A delayed original write is still possible.
            let editor = NSTextView(frame: .zero)
            editor.insertText(payload, replacementRange: NSRange(location: 0, length: 0))
            expect(editor.string == payload && editor.window == nil, "late original edit occurs once offscreen")
            editor.insertText(board.text, replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
            expect(editor.string == payload + payload, "manual paste can duplicate delayed original; warning required")
        }
        for confirmed in [true, false] {
            let (board, recovery) = setup(); var posts = 0
            let result = try await ClipboardPaste.run(payload, on: board, fallback: recovery.fallback, recovery: recovery,
                expectedClipboardChange: recovery.expectedChange, verifyPaste: { confirmed }, canPost: { true }, post: { posts += 1 })
            expect(posts == 1 && board.text == "old", "paste posts once and restores old board \(confirmed)")
            if !confirmed {
                expect(result == .unconfirmed && recovery.copyResult(payload) == .ready && board.text == payload,
                       "own restoration receipt permits manual recovery")
            } else { expect(result == .posted && board.text == "old", "verified success keeps clipboard behavior") }
        }
        do {
            let (board, recovery) = setup()
            _ = try await ClipboardPaste.run(payload, on: board, recovery: recovery, verifyPaste: { false }, canPost: { true }, post: { board.seed("new") })
            expect(recovery.copyResult(payload) == .skipped && board.text == "new", "newer copy survives paste and recovery")
        }
        for reason in ["protected", "unknown", "replacedSession"] {
            let board = MemoryBoard(); board.seed("old"); var allowed = true
            let recovery = ClipboardPaste.Recovery(board: board, fallback: .init(changeAtRelease: board.changeCount) { allowed })
            allowed = false
            expect(recovery.copyResult(payload) == .skipped && board.text == "old", "reject \(reason)")
        }
        do {
            let (board, recovery) = setup(); board.failures = 1
            expect(recovery.copyResult(payload) == .failed && board.text == "old", "failed copy restores previous representations")
        }
        do {
            let (board, recovery) = setup(); board.failures = 1
            board.afterWrite = { board.seed("new") }
            expect(recovery.copyResult(payload) == .skipped && board.text == "new" && !ClipboardPaste.hasPendingRestore,
                   "new copy racing rollback is skipped, not misreported as restoration failure")
        }
        do {
            let (board, recovery) = setup(); board.failures = 2
            expect(recovery.copyResult(payload) == .restoreFailed && ClipboardPaste.hasPendingRestore, "persistent failure retains rollback in memory")
            expect(ClipboardPaste.restorePending() == .ready && board.text == "old", "explicit rollback retry restores old board")
        }
        do {
            let (board, recovery) = setup(); board.failures = 2
            _ = recovery.copyResult(payload); board.seed("new")
            expect(ClipboardPaste.restorePending() == .skipped && board.text == "new", "rollback cannot overwrite newer copy")
        }
        do {
            let board = MemoryBoard(); board.seed("old"); var current = true
            let recovery = ClipboardPaste.Recovery(board: board, fallback: .init(changeAtRelease: board.changeCount) { current })
            board.afterWrite = { current = false }
            expect(recovery.copyResult(payload) == .skipped && board.text == "old", "session replacement inside write rolls back")
        }
        do {
            let (board, recovery) = setup(); board.afterWrite = { board.seed("new") }
            expect(recovery.copyResult(payload) == .skipped && board.text == "new", "clipboard race inside write preserves newer copy")
        }
        do {
            let (board, recovery) = setup()
            let task = Task { () -> ClipboardPaste.CopyOutcome in
                withUnsafeCurrentTask { $0?.cancel() }
                return recovery.copyResult(payload)
            }
            expect(await task.value == .skipped && board.text == "old", "cancelled recovery cannot copy")
        }
        do {
            var records: [[String: String]] = []
            let request = InsertionRequest(bundleID: "com.example.synthetic", build: "18", sink: { _, fields in records.append(fields) })
            request.captured(true); request.route(.direct, allowPaste: true, web: false)
            request.response(0); request.verification(.unchanged, route: .direct)
            request.clipboard(.restored); request.recovery(.ready)
            expect(Set(records.compactMap { $0["request"] }).count == 1 && records.allSatisfy { $0["build"] == "18" && $0["app"] == "com.example.synthetic" }, "request identity connects all diagnostic phases")
            let allowed: Set<String> = ["request", "build", "app", "captured", "route", "allowPaste", "web", "code", "state", "outcome"]
            expect(records.allSatisfy { Set($0.keys).isSubset(of: allowed) && !$0.values.contains(payload) }, "diagnostics contain only metadata")
            let unsafe = InsertionRequest(bundleID: "bad\nforged", build: "18\nforged", sink: { _, fields in records.append(fields) })
            unsafe.captured(false)
            expect(records.last?["app"] == "unknown" && records.last?["build"] == "development", "diagnostics reject log injection")
        }
        print("PASS total=\(checks); no real clipboard, focus, AX transport or input events used")
    }
}
