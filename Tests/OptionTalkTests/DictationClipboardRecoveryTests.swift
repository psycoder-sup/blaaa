import AppKit
import Combine
@testable import OptionTalk
import XCTest

@MainActor final class DictationClipboardRecoveryTests: XCTestCase {
    func testConfirmedFallbackShowsAndDismissesNativeNoticeWithSettingsClosed() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        for dismissWithNextSession in [false, true] {
            let target = RecoveryTarget()
            let fixture = try RecoveryFixture(capture: { target })
            defer { fixture.close() }
            let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
            let panel = OverlayPanel(model: fixture.model,
                                     companionControls: .init(receiver: receiver, toggle: {}, showCode: {}),
                                     positionDefaults: nil, foregroundScreen: { screen },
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
            target.complete(.failure(TalkError("Insertion could not be confirmed")))
            try await fixture.finish()
            try fixture.assertRecovered()
            XCTAssertEqual(fixture.recoveryEvents, 1)
            XCTAssertEqual(fixture.pasteboard.writes, 1)
            XCTAssertFalse(fixture.model.expanded)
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
                XCTAssertFalse(panel.ignoresMouseEvents)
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

    func testDelayedInsertionFailureRecoversOnceAndRejectsNewerCopy() async throws {
        for newerCopy in [false, true] {
            let target = RecoveryTarget()
            let fixture = try RecoveryFixture(capture: { target })
            defer { fixture.close() }
            try await fixture.release()
            fixture.speech.ready = true
            try await waitForRecovery { target.attempts == 1 }
            if newerCopy { fixture.seedNewCopy() }
            target.complete(.failure(TalkError("Focus changed or the AX write was unconfirmed")))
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

    func testSuccessfulInsertionKeepsTheClipboard() async throws {
        let target = RecoveryTarget()
        let fixture = try RecoveryFixture(capture: { target })
        defer { fixture.close() }
        try await fixture.release()
        fixture.speech.ready = true
        try await waitForRecovery { target.attempts == 1 }
        target.complete(.success(.inserted("confirmed")))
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
        target.complete(.failure(TalkError("Late write could not be confirmed")))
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
        XCTAssertEqual(fixture.pasteboard.writes, 1)
        XCTAssertNotEqual(fixture.model.status, AppModel.clipboardRecoveryStatus)
        XCTAssertTrue(fixture.model.error)
        XCTAssertEqual(fixture.recoveryEvents, 0)
        XCTAssertNotEqual(fixture.board.string(forType: .string), RecoveryFixture.corrected)
    }

    func testUnverifiedTemporaryPasteLeavesOneCopyAfterDelayedCallback() async throws {
        for verified in [false, true] {
            let fixture = try RecoveryFixture(capture: { throw TalkError("No focused control") })
            defer { fixture.close() }
            let fallback = ClipboardPaste.Fallback(changeAtRelease: fixture.board.changeCount) { true }
            var posts = 0
            var inspected = false
            let outcome = try await ClipboardPaste.run(
                RecoveryFixture.corrected, on: fixture.pasteboard, fallback: fallback, verifyPaste: {
                    inspected = true
                    XCTAssertEqual(fixture.board.string(forType: .string), RecoveryFixture.corrected)
                    return verified
                }, canPost: { true }, post: { posts += 1 }
            )
            XCTAssertTrue(inspected)
            XCTAssertEqual(posts, 1)
            if verified {
                XCTAssertEqual(outcome, .posted)
                XCTAssertEqual(fixture.board.string(forType: .string), "previous copy")
                XCTAssertEqual(fixture.pasteboard.writes, 2)
            } else {
                XCTAssertEqual(outcome, .copied)
                try fixture.assertManualPaste()
                XCTAssertEqual(fixture.pasteboard.writes, 1)
            }
        }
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
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init(capture: @escaping @MainActor () throws -> DictationInsertionTarget) throws {
        let board = self.board
        pasteboard = TrackingPasteboard(board)
        let protection = self.protection
        model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { [speech] in speech },
                                               captureTarget: capture, clipboard: pasteboard,
                                               allowsClipboardRecovery: { protection.allowed }),
                         dictionaryURL: directory.appendingPathComponent("dictionary.json"))
        model.armSessionFixture()
        observation = model.clipboardRecovered.sink { [weak self] in self?.recoveryEvents += 1 }
        try model.dictionary.save(.init(spelling: "DemoKit", aliases: ["데모킷"]))
        board.clearContents()
        XCTAssertTrue(board.setString("previous copy", forType: .string))
    }

    func close() {
        model.shutdown()
        board.releaseGlobally()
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
        XCTAssertEqual(model.status, "클립보드에 복사했습니다. ⌘V로 붙여넣으세요.")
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
    private var callback: CheckedContinuation<DictationDelivery, Error>?
    private(set) var attempts = 0
    private(set) var stopped = false
    func invalidate() {}
    func validate(text: String) -> Bool { true }
    func stopObserving() { stopped = true }
    func insert(_ text: String, allowPaste: Bool, recovery: ClipboardPaste.Recovery?,
                forceSelectedTextForFixture: Bool) async throws -> DictationDelivery {
        attempts += 1
        XCTAssertEqual(text, RecoveryFixture.corrected)
        return try await withCheckedThrowingContinuation { callback = $0 }
    }
    func complete(_ result: Result<DictationDelivery, Error>) {
        callback?.resume(with: result)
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
