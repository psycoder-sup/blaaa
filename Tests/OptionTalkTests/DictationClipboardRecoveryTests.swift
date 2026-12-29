import AppKit
import Combine
@testable import OptionTalk
import XCTest

@MainActor final class DictationClipboardRecoveryTests: XCTestCase {
    func testConfirmedFallbackShowsAndDismissesNativeNoticeWithSettingsClosed() async throws {
        guard ProcessInfo.processInfo.environment["BLAAA_SHOW_NOTICE_FIXTURE"] == "1" else {
            throw XCTSkip("This fixture presents windows on the desktop.")
        }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        for dismissWithNextSession in [false, true] {
            let target = RecoveryTarget()
            let fixture = try RecoveryFixture(capture: { target })
            defer { fixture.close() }
            let panel = OverlayPanel(model: fixture.model, foregroundScreen: { screen },
                                     shouldReduceMotion: { dismissWithNextSession })
            panel.appearance = NSAppearance(named: .aqua)
            panel.fitOnScreen()
            XCTAssertFalse(panel.isVisible)
            try await fixture.release()
            fixture.speech.ready = true
            try await waitForRecovery { target.attempts == 1 }
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(fixture.recoveryEvents, 0)
            XCTAssertEqual(fixture.pasteboard.writes, 0)
            target.complete(.notDelivered("Insertion was refused before dispatch"))
            try await fixture.finish()
            try fixture.assertRecovered()
            XCTAssertEqual(fixture.recoveryEvents, 1)
            XCTAssertEqual(fixture.pasteboard.writes, 1)

            XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(panel.isKeyWindow)
            XCTAssertTrue(panel.ignoresMouseEvents)
            XCTAssertEqual(panel.frame.midX, screen.visibleFrame.midX, accuracy: 0.01)
            XCTAssertEqual(panel.frame.minY, screen.visibleFrame.minY + 18, accuracy: 0.01)
            XCTAssertEqual(panel.frame.height, 54)

            if !dismissWithNextSession, let path = ProcessInfo.processInfo.environment["BLAAA_NOTICE_EVIDENCE_DIR"] {
                let directory = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try await Task.sleep(for: .milliseconds(120))
                let host = try XCTUnwrap(panel.contentView)
                host.layoutSubtreeIfNeeded()
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                try XCTUnwrap(image.representation(using: .png, properties: [:]))
                    .write(to: directory.appendingPathComponent("clipboard-recovery.png"))
            }
            if dismissWithNextSession {
                fixture.model.holdButton(true)
                try await waitForRecovery { fixture.model.recording && panel.frame.height != 54 }
                XCTAssertTrue(panel.ignoresMouseEvents)
                fixture.model.cancel()
                fixture.model.holdButton(false)
                panel.fitOnScreen()
                XCTAssertFalse(panel.isVisible)
            } else {
                try await Task.sleep(for: .seconds(2))
                XCTAssertTrue(panel.isVisible)
                try await waitForRecovery { !panel.isVisible }
            }
            XCTAssertEqual(fixture.pasteboard.writes, 1)
        }
    }

    func testCaptureFailuresLeaveExactCorrectedTextReadyForManualPaste() async throws {
        for reason in ["No focused control", "Unsupported control", "Accessibility permission denied"] {
            let fixture = try RecoveryFixture(capture: { throw TalkError(reason) })
            defer { fixture.close() }
            try await fixture.release()
            XCTAssertEqual(fixture.board.string(forType: .string), "previous copy")
            XCTAssertEqual(fixture.pasteboard.writes, 0)
            try await fixture.finish()
            try fixture.assertRecovered()
            XCTAssertEqual(fixture.pasteboard.writes, 1)
        }
    }

    func testDelayedPreflightFailureRecoversOnceAndRejectsNewerCopy() async throws {
        for newerCopy in [false, true] {
            let target = RecoveryTarget()
            let fixture = try RecoveryFixture(capture: { target })
            defer { fixture.close() }
            try await fixture.release()
            fixture.speech.ready = true
            try await waitForRecovery { target.attempts == 1 }
            if newerCopy { fixture.seedNewCopy() }
            target.complete(.notDelivered("Focus changed before dispatch"))
            try await fixture.finish()
            XCTAssertEqual(target.attempts, 1)
            if newerCopy {
                fixture.assertPreserved("newer copy")
                XCTAssertTrue(fixture.model.error)
            } else {
                try fixture.assertRecovered()
                XCTAssertEqual(fixture.pasteboard.writes, 1)
            }
        }
    }

    func testUnconfirmedDirectWritePreparesManualCopyWithDelayedInsertionWarning() async throws {
        let target = RecoveryTarget()
        let fixture = try RecoveryFixture(capture: { target })
        defer { fixture.close() }
        let editor = NSTextView(frame: .zero)
        try await fixture.release()
        fixture.speech.ready = true
        try await waitForRecovery { target.attempts == 1 }
        editor.insertText(RecoveryFixture.corrected, replacementRange: NSRange(location: 0, length: 0))
        target.complete(.unconfirmed("Direct write could not be confirmed"))
        try await fixture.finish()
        XCTAssertEqual(Array(editor.string.utf16), Array(RecoveryFixture.corrected.utf16))

        XCTAssertEqual(fixture.board.string(forType: .string), RecoveryFixture.corrected)
        XCTAssertEqual(fixture.pasteboard.writes, 1)
        XCTAssertEqual(fixture.model.status, L10n.text("recovery.unconfirmedReady"))
        XCTAssertEqual(fixture.recoveryEvents, 0)
        XCTAssertEqual(fixture.model.text, RecoveryFixture.corrected)
    }

    func testNativePasteInsertsExactlyOnceAndRestoresClipboardRegardlessOfVerification() async throws {
        for valueIsReadable in [false, true] {
            let fixture = try RecoveryFixture(capture: { throw TalkError("No focused control") })
            defer { fixture.close() }
            let editor = NSTextView(frame: .zero)
            editor.isRichText = false
            let fallback = ClipboardPaste.Fallback(changeAtRelease: fixture.board.changeCount) { true }
            var posts = 0
            let outcome = try await ClipboardPaste.run(
                RecoveryFixture.corrected, on: fixture.pasteboard, fallback: fallback,
                verifyPaste: {
                    XCTAssertEqual(fixture.board.string(forType: .string), RecoveryFixture.corrected)
                    return valueIsReadable && editor.string == RecoveryFixture.corrected
                }, canPost: { true }, post: {
                    posts += 1
                    XCTAssertTrue(editor.readSelection(from: fixture.board, type: .string))
                }
            )
            XCTAssertEqual(Array(editor.string.utf16), Array(RecoveryFixture.corrected.utf16))
            XCTAssertEqual(outcome, valueIsReadable ? .posted : .unconfirmed)
            XCTAssertEqual(posts, 1)
            XCTAssertEqual(fixture.board.string(forType: .string), "previous copy")
            XCTAssertEqual(fixture.pasteboard.writes, 2)
        }
    }

    func testFocusChangeBeforePostingKeepsOneRecoveryCopyWithoutInserting() async throws {
        let target = RecoveryTarget()
        let fixture = try RecoveryFixture(capture: { target })
        defer { fixture.close() }
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: .zero)
        let editor = NSTextView(frame: .zero)
        let otherEditor = NSTextView(frame: .zero)
        content.addSubview(editor)
        content.addSubview(otherEditor)
        window.contentView = content
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(window.isVisible)

        let fallback = ClipboardPaste.Fallback(changeAtRelease: fixture.board.changeCount) { true }
        try await fixture.release()
        fixture.speech.ready = true
        try await waitForRecovery { target.attempts == 1 }
        let outcome = try await ClipboardPaste.run(RecoveryFixture.corrected, on: fixture.pasteboard, fallback: fallback,
                                                   canPost: {
            if fixture.board.string(forType: .string) == RecoveryFixture.corrected {
                XCTAssertTrue(window.makeFirstResponder(otherEditor))
            }
            return window.firstResponder === editor
        }, post: { XCTFail("Paste posted after focus moved") })
        XCTAssertEqual(outcome, .copiedWithoutPosting)
        XCTAssertEqual(fixture.recoveryEvents, 0)
        target.complete(.fallbackCopied)
        try await fixture.finish()
        try fixture.assertRecovered()

        XCTAssertEqual(fixture.pasteboard.writes, 1)
        XCTAssertTrue(editor.string.isEmpty)
        XCTAssertTrue(otherEditor.string.isEmpty)
    }

    func testPostedPasteWithDelayedEditorUpdatePreparesManualCopyWithoutReposting() async throws {
        for editorAcceptsPaste in [false, true] {
            let target = RecoveryTarget()
            let fixture = try RecoveryFixture(capture: { target })
            defer { fixture.close() }
            let editor = NSTextView(frame: .zero)
            let fallback = ClipboardPaste.Fallback(changeAtRelease: fixture.board.changeCount) { true }
            var queuedPayload: String?
            var posts = 0
            try await fixture.release()
            fixture.speech.ready = true
            try await waitForRecovery { target.attempts == 1 }
            let outcome = try await ClipboardPaste.run(RecoveryFixture.corrected, on: fixture.pasteboard, fallback: fallback, recovery: target.recovery,
                                                       verifyPaste: { !editor.string.isEmpty }, canPost: { true }, post: {
                posts += 1
                if editorAcceptsPaste { queuedPayload = fixture.board.string(forType: .string) }
            })
            XCTAssertEqual(outcome, .unconfirmed)
            target.complete(.unconfirmed("Posted paste could not be confirmed"))
            try await fixture.finish()
            XCTAssertEqual(fixture.model.text, RecoveryFixture.corrected)
            XCTAssertEqual(fixture.recoveryEvents, 0)

            XCTAssertEqual(fixture.board.string(forType: .string), RecoveryFixture.corrected)
            XCTAssertEqual(fixture.pasteboard.writes, 3)
            if let queuedPayload {
                editor.insertText(queuedPayload, replacementRange: NSRange(location: 0, length: 0))
            }
            let expected = editorAcceptsPaste ? RecoveryFixture.corrected : ""
            XCTAssertEqual(Array(editor.string.utf16), Array(expected.utf16))
            XCTAssertEqual(posts, 1)
            XCTAssertEqual(target.attempts, 1)
            XCTAssertEqual(fixture.recoveryEvents, 0)
        }
    }

    func testSuccessfulInsertionKeepsTheClipboard() async throws {
        let target = RecoveryTarget()
        let fixture = try RecoveryFixture(capture: { target })
        defer { fixture.close() }
        try await fixture.release()
        fixture.speech.ready = true
        try await waitForRecovery { target.attempts == 1 }
        target.complete(.inserted("confirmed"))
        try await fixture.finish()
        fixture.assertPreserved("previous copy")
        XCTAssertEqual(fixture.model.status, "confirmed")
        XCTAssertFalse(fixture.model.error)
    }

    func testKnownProtectedReleaseAndProtectionAtCompletionKeepTheClipboard() async throws {
        for protectedAtRelease in [false, true] {
            let fixture = try RecoveryFixture(capture: {
                if protectedAtRelease { throw ProtectedInsertion() }
                throw TalkError("No focused control")
            })
            defer { fixture.close() }
            try await fixture.release()
            fixture.allowsRecovery = protectedAtRelease
            try await fixture.finish()
            fixture.assertPreserved("previous copy")
            XCTAssertTrue(fixture.model.error)
        }
    }

    func testEmptyAndCanceledFinalsKeepTheClipboard() async throws {
        for canceled in [false, true] {
            let fixture = try RecoveryFixture(capture: { throw TalkError("No focused control") })
            defer { fixture.close() }
            if !canceled { fixture.speech.final = " \n" }
            try await fixture.release()
            if canceled { fixture.model.cancel("canceled") }
            try await fixture.finish()
            fixture.assertPreserved("previous copy")
            if canceled { XCTAssertEqual(fixture.model.status, "canceled") }
            XCTAssertTrue(fixture.model.text.isEmpty)
        }
    }

    func testCanceledInsertionCallbackCannotCopyDuringAnotherSession() async throws {
        let target = RecoveryTarget()
        let fixture = try RecoveryFixture(capture: { target })
        defer { fixture.close() }
        try await fixture.release()
        fixture.speech.ready = true
        try await waitForRecovery { target.attempts == 1 }
        fixture.model.cancel("canceled")
        fixture.model.holdButton(true)
        try await waitForRecovery { fixture.model.recording }
        target.complete(.unconfirmed("Late write could not be confirmed"))
        try await waitForRecovery { target.stopped }
        fixture.assertPreserved("previous copy")
        XCTAssertTrue(fixture.model.recording)
        XCTAssertTrue(fixture.model.text.isEmpty)
    }

    func testWriteFailureDoesNotReportCopiedOrRetry() async throws {
        let fixture = try RecoveryFixture(capture: { throw TalkError("No focused control") })
        defer { fixture.close() }
        fixture.pasteboard.rejectWrites = true
        try await fixture.release()
        try await fixture.finish()
        XCTAssertEqual(fixture.pasteboard.writes, 2)
        XCTAssertNotEqual(fixture.model.status, AppModel.clipboardRecoveryStatus)
        XCTAssertTrue(fixture.model.error)
        XCTAssertEqual(fixture.recoveryEvents, 0)
        XCTAssertNotEqual(fixture.board.string(forType: .string), RecoveryFixture.corrected)
    }

    func testPasteCannotBorrowClipboardAfterAnIndependentCopy() async throws {
        let fixture = try RecoveryFixture(capture: { throw TalkError("No focused control") })
        defer { fixture.close() }
        let changeAtRelease = fixture.board.changeCount
        fixture.seedNewCopy()
        do {
            _ = try await ClipboardPaste.run(RecoveryFixture.corrected, on: fixture.pasteboard,
                                             expectedClipboardChange: changeAtRelease, canPost: { true },
                                             post: { XCTFail("Paste posted using a newer clipboard") })
            XCTFail("Paste should end before borrowing the clipboard")
        } catch {}
        fixture.assertPreserved("newer copy")
    }

    func testDelayedTemporaryPasteDoesNotOverwriteNewCopyOrLeaveProtectedText() async throws {
        for newerCopy in [false, true] {
            let fixture = try RecoveryFixture(capture: { throw TalkError("No focused control") })
            defer { fixture.close() }
            let fallback = ClipboardPaste.Fallback(changeAtRelease: fixture.board.changeCount) { fixture.allowsRecovery }
            let posted = expectation(description: "initial paste posted")
            let pending = Task {
                try await ClipboardPaste.run(RecoveryFixture.corrected, on: fixture.pasteboard,
                                             fallback: fallback, verifyPaste: { false },
                                             canPost: { true }, post: { posted.fulfill() })
            }
            await fulfillment(of: [posted], timeout: 2)
            if newerCopy { fixture.seedNewCopy() }
            else { fixture.allowsRecovery = false }
            let outcome = try await pending.value
            XCTAssertEqual(outcome, .unconfirmed)
            XCTAssertEqual(fixture.board.string(forType: .string), newerCopy ? "newer copy" : "previous copy")
            XCTAssertEqual(fixture.pasteboard.writes, newerCopy ? 1 : 2)
        }
    }
}

@MainActor private final class RecoveryFixture {
    static let corrected = "🚀 DemoKit에서 e\u{301}\n한🙂"
    let board = NSPasteboard.withUniqueName()
    let pasteboard: TrackingPasteboard
    let speech = RecoverySpeech()
    let model: AppModel
    private(set) var recoveryEvents = 0
    private var observation: AnyCancellable?
    private let protection = RecoveryProtection()
    var allowsRecovery: Bool {
        get { protection.allowed }
        set { protection.allowed = newValue }
    }
    private let preferencesName = "local.blaaa.tests." + UUID().uuidString
    private lazy var isolatedPreferences = UserDefaults(suiteName: preferencesName)!
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init(capture: @escaping @MainActor () throws -> DictationInsertionTarget) throws {
        let board = self.board
        pasteboard = TrackingPasteboard(board)
        let protection = self.protection
        model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { [speech] in speech },
                                               captureTarget: capture, clipboard: pasteboard,
                                               allowsClipboardRecovery: { protection.allowed }),
                         dictionaryURL: directory.appendingPathComponent("dictionary.json"),
                         preferences: UserDefaults(suiteName: preferencesName)!)
        model.armSessionFixture()
        observation = model.clipboardRecovered.sink { [weak self] in self?.recoveryEvents += 1 }
        try model.dictionary.save(.init(spelling: "DemoKit", aliases: ["데모킷"]))
        board.clearContents()
        XCTAssertTrue(board.setString("previous copy", forType: .string))
    }

    func close() {
        pasteboard.rejectWrites = false
        _ = ClipboardPaste.restorePending()
        model.shutdown()
        board.releaseGlobally()
        isolatedPreferences.removePersistentDomain(forName: preferencesName)
        try? FileManager.default.removeItem(at: directory)
    }

    func release() async throws {
        model.holdButton(true)
        try await waitForRecovery { model.recording }
        model.holdButton(false)
        try await waitForRecovery { speech.finishes == 1 }
        XCTAssertTrue(model.preview.isEmpty)
        XCTAssertTrue(model.text.isEmpty)
    }

    func finish() async throws {
        speech.ready = true
        try await waitForRecovery { !model.busy }
        XCTAssertEqual(speech.finishes, 1)
    }

    func seedNewCopy() {
        board.clearContents()
        XCTAssertTrue(board.setString("newer copy", forType: .string))
    }

    func assertManualPaste() throws {
        let contents = try XCTUnwrap(board.string(forType: .string))
        XCTAssertEqual(Array(contents.utf16), Array(Self.corrected.utf16))
        _ = NSApplication.shared
        let editor = NSTextView(frame: .zero)
        editor.isRichText = false
        XCTAssertTrue(editor.readSelection(from: board, type: .string))
        XCTAssertEqual(Array(editor.string.utf16), Array(Self.corrected.utf16))
    }

    func assertRecovered() throws {
        XCTAssertFalse(model.error)
        XCTAssertEqual(recoveryEvents, 1)
        XCTAssertEqual(model.status, L10n.text("dictation.clipboardRecovery"))
        try assertManualPaste()
    }

    func assertPreserved(_ text: String) {
        XCTAssertNotEqual(model.status, AppModel.clipboardRecoveryStatus)
        XCTAssertEqual(recoveryEvents, 0)
        XCTAssertEqual(board.string(forType: .string), text)
        XCTAssertEqual(pasteboard.writes, 0)
    }
}

@MainActor private final class RecoveryProtection {
    var allowed = true
}

@MainActor private final class TrackingPasteboard: InsertionPasteboard {
    let board: NSPasteboard
    var rejectWrites = false
    private(set) var writes = 0
    init(_ board: NSPasteboard) { self.board = board }
    var changeCount: Int { board.changeCount }
    var pasteboardItems: [NSPasteboardItem]? { board.pasteboardItems }
    func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
        board.prepareForNewContents(with: options)
    }
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        writes += 1
        return !rejectWrites && board.writeObjects(objects)
    }
}

@MainActor private final class RecoverySpeech: DictationSpeech {
    let inputLevel = 0
    var ready = false
    var final = "🚀 데모킷에서 e\u{301}\n한🙂"
    private(set) var finishes = 0
    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void,
               update: @escaping (String) -> Void) async throws { update("partial") }
    func endInput() {}
    func finish() async throws -> String {
        finishes += 1
        while !ready { try await Task.sleep(for: .milliseconds(5)) }
        return final
    }
    func cancel() {}
}

@MainActor private final class RecoveryTarget: DictationInsertionTarget {
    private var callback: CheckedContinuation<DictationDelivery, Never>?
    private(set) var attempts = 0
    private(set) var recovery: ClipboardPaste.Recovery?
    private(set) var stopped = false
    func invalidate() {}
    func validate(text: String) -> Bool { true }
    func stopObserving() { stopped = true }
    func insert(_ text: String, allowPaste: Bool, recovery: ClipboardPaste.Recovery?,
                forceSelectedTextForFixture: Bool) async -> DictationDelivery {
        attempts += 1
        self.recovery = recovery
        XCTAssertEqual(text, RecoveryFixture.corrected)
        return await withCheckedContinuation { callback = $0 }
    }
    func complete(_ result: DictationDelivery) {
        callback?.resume(returning: result)
        callback = nil
    }
}

@MainActor private func waitForRecovery(until condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TalkError("Timed out waiting for the dictation fixture") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
