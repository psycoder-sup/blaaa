import AppKit
import OptionTalkCore

@MainActor protocol InsertionPasteboard: AnyObject {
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

    @MainActor final class Recovery {
        let board: any InsertionPasteboard
        let fallback: Fallback

        let request: InsertionRequest?
        private(set) var expectedChange: Int
        private var borrowedChange: Int?
        func borrowed(from original: Int, to owned: Int) {
            guard original == expectedChange, board.changeCount == owned else { return }
            borrowedChange = owned
        }
        init(board: any InsertionPasteboard, fallback: Fallback, request: InsertionRequest? = nil) {
            self.board = board; self.fallback = fallback; self.request = request
            expectedChange = fallback.changeAtRelease
        }
        func restored(from owned: Int, to restored: Int) {
            // Only a restoration of this transaction can advance the release receipt.
            guard borrowedChange == owned, board.changeCount == restored else { return }
            borrowedChange = nil
            expectedChange = restored
        }
        func copyResult(_ text: String) -> CopyOutcome {
            if let pending = ClipboardPaste.pendingRestore, pending.board === board,
               pending.board.changeCount == pending.change {
                request?.recovery(.restoreFailed)
                return .restoreFailed
            }
            let result = ClipboardPaste.copyResult(text, on: board, fallback: .init(changeAtRelease: expectedChange, allowsCopy: fallback.allowsCopy))
            request?.recovery(result)
            return result
        }
        func copy(_ text: String) -> Bool { copyResult(text) == .ready }
    }

    enum Outcome { case posted, copiedWithoutPosting, unconfirmed }

    enum CopyOutcome: String { case ready, skipped, failed, restoreFailed }
    private struct PendingRestore {
        let board: any InsertionPasteboard
        let saved: [NSPasteboardItem]
        let change: Int
    }
    private static var pendingRestore: PendingRestore?
    static var hasPendingRestore: Bool { pendingRestore != nil }

    private static func snapshot(_ board: any InsertionPasteboard) throws -> [NSPasteboardItem] {
        try (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw TalkError(L10n.text("insertion.clipboardPreserve"))
                }
            }
            return copy
        }
    }
    @discardableResult private static func restore(_ saved: [NSPasteboardItem], on board: any InsertionPasteboard,
                                                  owned: Int) -> Int? {
        guard board.changeCount == owned else { return nil }
        let change = board.prepareForNewContents(with: .currentHostOnly)
        guard board.changeCount == change else { return nil }
        if saved.isEmpty || board.writeObjects(saved) {
            guard board.changeCount == change else { return nil }
            return change
        }
        // Preserve rollback representations in memory when the service rejects restoration too.
        if board.changeCount == change { pendingRestore = .init(board: board, saved: saved, change: change) }
        return nil
    }
    static func restorePending() -> CopyOutcome {
        guard !busy, let pending = pendingRestore else { return .skipped }
        guard pending.board.changeCount == pending.change else { pendingRestore = nil; return .skipped }
        pendingRestore = nil
        if restore(pending.saved, on: pending.board, owned: pending.change) != nil { return .ready }
        return pendingRestore == nil ? .skipped : .restoreFailed
    }
    static func copy(_ text: String, on clipboard: any InsertionPasteboard = NSPasteboard.general, fallback: Fallback) -> Bool {
        copyResult(text, on: clipboard, fallback: fallback) == .ready
    }
    static func copyResult(_ text: String, on clipboard: any InsertionPasteboard, fallback: Fallback) -> CopyOutcome {
        guard !busy, !Task.isCancelled, clipboard.changeCount == fallback.changeAtRelease,
              fallback.allowsCopy() else { return .skipped }
        // Resolve a retained rollback before replacing the same board again.
        if let pending = pendingRestore {
            guard pending.board === clipboard else { return .skipped }
            let restored = restorePending()
            if restored == .restoreFailed { return restored }
            // A successful restore changes ownership; let the caller explicitly try again.
            if restored == .ready { return .skipped }
        }
        busy = true
        defer { busy = false }
        let saved: [NSPasteboardItem]
        do { saved = try snapshot(clipboard) } catch { return .failed }
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return .failed }
        guard !Task.isCancelled, fallback.allowsCopy(), clipboard.changeCount == fallback.changeAtRelease else { return .skipped }
        let owned = clipboard.prepareForNewContents(with: .currentHostOnly)
        guard clipboard.changeCount == owned else { return .skipped }
        let written = clipboard.writeObjects([item])
        guard clipboard.changeCount == owned else { return .skipped }
        if written, !Task.isCancelled, fallback.allowsCopy(), clipboard.changeCount == owned { return .ready }
        guard clipboard.changeCount == owned else { return .skipped }
        if written {
            if restore(saved, on: clipboard, owned: owned) != nil { return .skipped }
            return pendingRestore == nil ? .skipped : .restoreFailed
        }
        if restore(saved, on: clipboard, owned: owned) != nil { return .failed }
        return pendingRestore == nil ? .skipped : .restoreFailed
    }

    static func run(_ text: String, on clipboard: any InsertionPasteboard = NSPasteboard.general,
                    fallback: Fallback? = nil, recovery: Recovery? = nil, expectedClipboardChange: Int? = nil, verifyPaste: (() async -> Bool)? = nil,
                    canPost: () -> Bool, post: () throws -> Void = {}, dispatch: ((Int) throws -> Void)? = nil) async throws -> Outcome {
        if let pending = pendingRestore, pending.board.changeCount != pending.change { pendingRestore = nil }
        guard !busy, pendingRestore == nil, !Task.isCancelled, canPost() else {
            recovery?.request?.clipboard(.rejected)
            throw TalkError(L10n.text("insertion.pasteStateChanged"))
        }
        busy = true
        defer { busy = false }

        let originalChange = clipboard.changeCount
        if let expectedClipboardChange, originalChange != expectedClipboardChange {
            recovery?.request?.clipboard(.newerCopy)
            throw TalkError(L10n.text("insertion.clipboardChanged"))
        }
        let saved = try snapshot(clipboard)
        let payload = NSPasteboardItem()
        guard payload.setString(text, forType: .string), canPost(), !Task.isCancelled,
              clipboard.changeCount == originalChange else {
            throw TalkError(L10n.text("insertion.pasteSafety"))
        }
        let ownedChange = clipboard.prepareForNewContents(with: .currentHostOnly)
        var keepFallback = false
        defer {
            if !keepFallback && InsertionPolicy.shouldRestoreClipboard(ownedChange: ownedChange, currentChange: clipboard.changeCount) {
                if let restored = restore(saved, on: clipboard, owned: ownedChange) {
                    recovery?.restored(from: ownedChange, to: restored)
                    recovery?.request?.clipboard(.restored)
                } else { recovery?.request?.clipboard(pendingRestore == nil ? .newerCopy : .restoreFailed) }
            } else if !keepFallback {
                recovery?.request?.clipboard(.newerCopy)
            }
        }
        recovery?.borrowed(from: originalChange, to: ownedChange)
        recovery?.request?.clipboard(.borrowed)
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
        if let dispatch { try dispatch(ownedChange) } else { try post() }
        recovery?.request?.clipboard(.posted)
        // Keep the already queued event from reading the restored clipboard on cancellation.
        await Task.detached {
            try? await Task.sleep(for: .milliseconds(400))
        }.value
        if let verifyPaste {
            guard !Task.isCancelled else { return .unconfirmed }
            guard await verifyPaste() else { return .unconfirmed }
        }
        return .posted
    }
}
