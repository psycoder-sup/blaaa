import AppKit
@testable import OptionTalk
import XCTest

final class CompanionTestEditorTests: XCTestCase {
    @MainActor func testSelectionChangeAfterCaptureCannotOverwriteText() throws {
        let (window, editor) = try makeEditor()
        defer { window.close() }
        var beforeCommit: () -> Void = {}
        let release = try XCTUnwrap(editor.captureCompanionCaret {
            beforeCommit()
            return true
        })

        // Change the selection after capture, in the commit turn. The token is already
        // consumed when this runs, so rejection must come from checking the actual editor.
        let newSelection = NSRange(location: 2, length: 2)
        beforeCommit = { editor.setSelectedRange(newSelection) }
        XCTAssertFalse(release.insert("한🙂"))
        XCTAssertEqual(editor.string, "ab😀cd")
        XCTAssertEqual(editor.selectedRange(), newSelection)

        editor.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertFalse(release.insert("한🙂"))
        XCTAssertEqual(editor.string, "ab😀cd")
    }

    @MainActor func testUnchangedCaretInsertsExactlyOnce() throws {
        let (window, editor) = try makeEditor()
        defer { window.close() }
        let release = try XCTUnwrap(editor.captureCompanionCaret { true })
        XCTAssertTrue(release.insert("한🙂"))
        XCTAssertEqual(editor.string, "ab한🙂😀cd")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 5, length: 0))
        XCTAssertFalse(release.insert("한🙂"))
        XCTAssertEqual(editor.string, "ab한🙂😀cd")
    }

    @MainActor func testChangedValueOrLostFocusCannotWrite() throws {
        let (window, editor) = try makeEditor()
        defer { window.close() }
        let afterEdit = try XCTUnwrap(editor.captureCompanionCaret { true })
        editor.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 1), with: "A")
        XCTAssertFalse(afterEdit.insert("한🙂"))
        XCTAssertEqual(editor.string, "Ab😀cd")

        let afterCaretMove = try XCTUnwrap(editor.captureCompanionCaret { true })
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertFalse(afterCaretMove.insert("한🙂"))

        let afterFocus = try XCTUnwrap(editor.captureCompanionCaret { true })
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(afterFocus.insert("한🙂"))
        XCTAssertEqual(editor.string, "Ab😀cd")
    }

    @MainActor func testUnavailableOrSelectedEditorCannotWrite() throws {
        let (window, editor) = try makeEditor()
        defer { window.close() }
        var allowed = true
        let release = try XCTUnwrap(editor.captureCompanionCaret { allowed })
        allowed = false
        XCTAssertFalse(release.insert("한🙂"))
        XCTAssertNil(editor.captureCompanionCaret { allowed })

        let readOnlyRelease = try XCTUnwrap(editor.captureCompanionCaret { true })
        editor.isEditable = false
        XCTAssertFalse(readOnlyRelease.insert("한🙂"))
        editor.isEditable = true

        editor.setSelectedRange(NSRange(location: 2, length: 2))
        XCTAssertNil(editor.captureCompanionCaret { true })
        XCTAssertEqual(editor.string, "ab😀cd")
    }

    // Keep the real NSTextView and responder chain without activating or showing a window.
    private final class FixtureWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
    }

    @MainActor private func makeEditor() throws -> (NSWindow, CompanionTestEditor) {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        let window = FixtureWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let editor = CompanionTestEditor(frame: frame)
        editor.isRichText = false
        editor.string = "ab😀cd"
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        return (window, editor)
    }
}
