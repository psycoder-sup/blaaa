import AppKit
@testable import OptionTalk
import XCTest

@MainActor final class CompanionClipboardTests: XCTestCase {
    func testPasteRestoresRepresentationsAndCoordinatesAnotherBlaaaPaste() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = NSPasteboardItem()
        original.setString("prior copy", forType: .string)
        original.setData(Data("{\\rtf1\\ansi prior copy}".utf8), forType: .rtf)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([original]))
        let posted = expectation(description: "temporary clipboard available at post")
        let result = Task {
            try await ClipboardPaste.run("first", on: board, canPost: { true }) {
                XCTAssertEqual(board.string(forType: .string), "first")
                posted.fulfill()
            }
        }
        await fulfillment(of: [posted], timeout: 2)
        do {
            _ = try await ClipboardPaste.run("second", on: board, canPost: { true }) { XCTFail("Second paste posted") }
            XCTFail("Second paste acquired the clipboard")
        } catch {}
        result.cancel()
        let wasPosted = try await result.value
        XCTAssertEqual(wasPosted, .posted)
        XCTAssertEqual(board.string(forType: .string), "prior copy")
        XCTAssertEqual(board.data(forType: .rtf), Data("{\\rtf1\\ansi prior copy}".utf8))
    }

    func testNewerCopySurvivesCleanupAndBlocksFallback() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        let fallback = ClipboardPaste.Fallback(changeAtRelease: board.changeCount) { true }
        let posted = try await ClipboardPaste.run("dictated", on: board, fallback: fallback, canPost: { true }) {
            board.clearContents()
            board.setString("new independent copy", forType: .string)
        }
        XCTAssertEqual(posted, .posted)
        XCTAssertFalse(ClipboardPaste.copy("dictated", on: board, fallback: fallback))
        XCTAssertEqual(board.string(forType: .string), "new independent copy")
    }

    func testFinalGuardRefusalKeepsFallbackWithoutPosting() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        let fallback = ClipboardPaste.Fallback(changeAtRelease: board.changeCount) { true }
        let posted = try await ClipboardPaste.run("dictated", on: board, fallback: fallback, canPost: {
            board.string(forType: .string) == "original"
        }, post: { XCTFail("Paste posted after the last guard refused") })
        XCTAssertEqual(posted, .copiedWithoutPosting)
        XCTAssertEqual(board.string(forType: .string), "dictated")
    }
}
