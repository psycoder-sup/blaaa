import AppKit
@testable import OptionTalk
import XCTest

@MainActor final class ManualRecoveryIntegrationTests: XCTestCase {
    func testUnconfirmedDirectAndTemporaryPastePrepareFinalTextWithoutReissuing() async throws {
        for paste in [false, true] {
            let fixture = Fixture(paste: paste)
            defer { fixture.close() }
            try await fixture.run()
            XCTAssertEqual(fixture.board.text, Fixture.final)
            XCTAssertEqual(fixture.target.attempts, 1)
            XCTAssertEqual(fixture.target.posts, paste ? 1 : 0)
            XCTAssertEqual(fixture.model.status, L10n.text("recovery.unconfirmedReady"))
            XCTAssertEqual(fixture.model.text, Fixture.final)
        }
    }

    func testVerifiedDeliveryKeepsPriorClipboardAndNewCopyBlocksRecovery() async throws {
        for verified in [false, true] {
            let fixture = Fixture(paste: true)
            defer { fixture.close() }
            fixture.target.verified = verified
            fixture.target.newCopy = !verified
            try await fixture.run()
            XCTAssertEqual(fixture.board.text, verified ? "old" : "new")
            XCTAssertEqual(fixture.target.posts, 1)
            XCTAssertEqual(fixture.target.attempts, 1)
            if !verified { XCTAssertEqual(fixture.model.status, L10n.text("recovery.skipped")) }
        }
    }

    func testUnknownOrProtectedRecoveryContextDoesNotCopy() async throws {
        for protected in [false, true] {
            let fixture = Fixture(paste: false)
            defer { fixture.close() }
            fixture.allowed = false
            fixture.target.protected = protected
            try await fixture.run()
            XCTAssertEqual(fixture.board.text, "old")
            XCTAssertTrue(fixture.model.error)
        }
    }

    func testExplicitCopyReportsSuccessAndFailureWithoutLosingPreviousCopy() async throws {
        let fixture = Fixture(paste: false)
        defer { fixture.close() }
        fixture.target.verified = true
        try await fixture.run()
        fixture.model.copyFinalTranscript()
        XCTAssertEqual(fixture.board.text, Fixture.final)
        XCTAssertEqual(fixture.model.status, L10n.text("recovery.explicitReady"))
        fixture.board.seed("old")
        fixture.board.failures = 1
        fixture.model.copyFinalTranscript()
        XCTAssertEqual(fixture.board.text, "old")
        XCTAssertEqual(fixture.model.status, L10n.text("recovery.failed"))
        XCTAssertEqual(fixture.model.text, Fixture.final)
    }

    func testFailedAutomaticCopyAndRollbackRemainRecoverable() async throws {
        let fixture = Fixture(paste: false)
        defer { fixture.close() }
        fixture.board.failures = 2
        try await fixture.run()
        XCTAssertEqual(fixture.model.status, L10n.text("recovery.restoreFailed"))
        XCTAssertTrue(fixture.model.clipboardRestoreAvailable)
        fixture.model.restoreClipboard()
        XCTAssertEqual(fixture.board.text, "old")
        XCTAssertFalse(fixture.model.clipboardRestoreAvailable)
        fixture.model.copyFinalTranscript()
        XCTAssertEqual(fixture.board.text, Fixture.final)
    }

    func testReplacedSessionCannotCopyOldCompletion() async throws {
        let fixture = Fixture(paste: false)
        defer { fixture.close() }
        fixture.target.beforeReturn = {
            fixture.model.cancel("synthetic replacement")
            fixture.model.holdButton(true)
        }
        fixture.model.armSessionFixture()
        fixture.model.holdButton(true)
        try await fixture.wait { fixture.model.recording }
        fixture.model.holdButton(false)
        try await fixture.wait { fixture.target.attempts == 1 && fixture.model.recording }
        XCTAssertEqual(fixture.board.text, "old")
        XCTAssertTrue(fixture.model.text.isEmpty)
    }

    @MainActor private final class Fixture {
        static let final = "합성 hello 😀"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        private let preferencesName = "local.blaaa.tests." + UUID().uuidString
        private lazy var isolatedPreferences = UserDefaults(suiteName: preferencesName)!
        let board = Board()
        let target: Target
        let speech = Speech()
        var allowed = true
        lazy var model = AppModel(sessionFixture: .init(pid: 0, allowPaste: target.paste,
            makeSpeech: { [speech] in speech }, captureTarget: { [target] in target }, clipboard: board,
            allowsClipboardRecovery: { [weak self] in self?.allowed == true }),
            dictionaryURL: root.appendingPathComponent("dictionary.json"), preferences: isolatedPreferences, useNano: true,
            loadNano: { nil })
        init(paste: Bool) { target = Target(paste: paste, board: board) }
        func run() async throws {
            model.armSessionFixture(); model.holdButton(true)
            try await wait { self.model.recording }
            model.holdButton(false)
            try await wait { !self.model.busy }
        }
        func close() {
            board.failures = 0
            _ = ClipboardPaste.restorePending()
            model.shutdown()
            isolatedPreferences.removePersistentDomain(forName: preferencesName)
            try? FileManager.default.removeItem(at: root)
        }
        func wait(_ condition: () -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(3)
            while !condition() {
                guard ContinuousClock.now < end else { throw TalkError("Synthetic recovery timeout") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }
    @MainActor private final class Speech: DictationSpeech {
        let inputLevel = 0
        func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {}
        func endInput() {}
        func finish() async throws -> String { Fixture.final }
        func cancel() {}
    }
    @MainActor private final class Target: DictationInsertionTarget {
        let paste: Bool
        let board: Board
        var verified = false
        var newCopy = false
        var protected = false
        var attempts = 0
        var posts = 0
        var beforeReturn: (() -> Void)?
        init(paste: Bool, board: Board) { self.paste = paste; self.board = board }
        func invalidate() {}
        func validate(text: String) -> Bool { true }
        func stopObserving() {}
        func insert(_ text: String, allowPaste: Bool, recovery: ClipboardPaste.Recovery?, forceSelectedTextForFixture: Bool) async -> DictationDelivery {
            attempts += 1
            if protected { return .protected }
            if paste {
                _ = try? await ClipboardPaste.run(text, on: board, recovery: recovery,
                    expectedClipboardChange: recovery?.expectedChange,
                    verifyPaste: { self.verified }, canPost: { true }, post: {
                        self.posts += 1
                        if self.newCopy { self.board.seed("new") }
                    })
            }
            beforeReturn?()
            return verified ? .inserted("confirmed") : .unconfirmed("unconfirmed")
        }
    }
    @MainActor private final class Board: InsertionPasteboard {
        var changeCount = 0
        var pasteboardItems: [NSPasteboardItem]? = []
        var failures = 0
        init() { seed("old") }
        var text: String { pasteboardItems?.first?.string(forType: .string) ?? "" }
        func seed(_ text: String) {
            _ = prepareForNewContents(with: [])
            let item = NSPasteboardItem(); item.setString(text, forType: .string); _ = writeObjects([item])
        }
        func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int { changeCount += 1; pasteboardItems = []; return changeCount }
        func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
            if failures > 0 { failures -= 1; return false }
            pasteboardItems = objects.compactMap { $0 as? NSPasteboardItem }
            return true
        }
    }
}
