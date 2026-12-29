import AppKit
import OptionTalkCore

struct TalkError: Error { init(_ message: String) {} }
enum L10n { static func text(_ key: String) -> String { key } }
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

@main struct Checks {
    @MainActor static func main() async throws {
        var checks = 0
        func expect(_ value: Bool, _ name: String) {
            guard value else { fatalError("FAIL \(name)") }
            checks += 1; print("PASS \(name)")
        }
        expect(InsertionPolicy.pasteFirst(allowed: true, web: false, bundleID: "com.openai.codex"), "ChatGPT native editor uses paste first")
        expect(!InsertionPolicy.pasteFirst(allowed: false, web: true, bundleID: "com.openai.codex"), "disabled paste remains disabled")
        expect(!InsertionPolicy.pasteFirst(allowed: true, web: false, bundleID: "other"), "other native apps retain direct route")
        expect(InsertionPolicy.confirms(expected: "prefix\ninsert\nsuffix", actual: "prefix\r\ninsert\r\nsuffix"), "exact edit with canonical line terminators")
        expect(!InsertionPolicy.confirms(expected: "prefix insert suffix", actual: "other prefix insert suffix"), "substring is not confirmation")
        expect(!InsertionPolicy.confirms(expected: "prefix insert suffix", actual: "prefix insert insert suffix"), "duplicate is not confirmation")
        expect(!InsertionPolicy.confirms(expected: "insert", actual: nil), "unreadable is not confirmation")
        let payload = "합성 final 😀"
        // This object models a known nonprotected current session, without any AX lookup.
        func setup() -> (MemoryBoard, ClipboardPaste.Recovery) {
            let board = MemoryBoard(); board.seed("old")
            return (board, .init(board: board, fallback: .init(changeAtRelease: board.changeCount) { true }))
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
