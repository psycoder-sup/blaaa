import AppKit
import BlaaaCompanionLink
import Carbon

/// The dedicated Blaaa test field owns both the release snapshot and the text mutation.
@MainActor final class CompanionTestEditor: NSTextView {
    private weak var pendingCaret: Caret?

    func captureCompanionCaret(applicationAllowsInsertion: @escaping @MainActor () -> Bool = {
        NSApp.isActive && !IsSecureEventInputEnabled()
    }) -> Caret? {
        pendingCaret?.invalidate()
        guard applicationAllowsInsertion(), let window, let (storage, range) = editableCaret(in: window),
              Range(range, in: storage.string) != nil else { return nil }
        let caret = Caret(editor: self, window: window, storage: storage, range: range,
                          applicationAllowsInsertion: applicationAllowsInsertion)
        pendingCaret = caret
        return caret
    }

    override func resignFirstResponder() -> Bool {
        pendingCaret?.invalidate()
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        pendingCaret?.invalidate()
        super.viewDidMoveToWindow()
    }

    private func editableCaret(in window: NSWindow) -> (NSTextStorage, NSRange)? {
        guard self.window === window, window.isKeyWindow, window.isVisible, window.attachedSheet == nil,
              window.firstResponder === self, isEditable, isSelectable, !hasMarkedText(),
              let storage = textStorage, selectedRanges.count == 1 else { return nil }
        let range = selectedRange()
        guard range.length == 0, range.location <= storage.length else { return nil }
        return (storage, range)
    }

    @MainActor final class Caret: NSObject {
        private weak var editor: CompanionTestEditor?
        private weak var window: NSWindow?
        private weak var storage: NSTextStorage?
        private let value: [UInt16]
        private let range: NSRange
        private let applicationAllowsInsertion: @MainActor () -> Bool
        private var available = true

        fileprivate init(editor: CompanionTestEditor, window: NSWindow, storage: NSTextStorage, range: NSRange,
                         applicationAllowsInsertion: @escaping @MainActor () -> Bool) {
            self.editor = editor
            self.window = window
            self.storage = storage
            value = Array(storage.string.utf16)
            self.range = range
            self.applicationAllowsInsertion = applicationAllowsInsertion
            super.init()
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(invalidateOnNotification(_:)), name: NSTextView.didChangeSelectionNotification, object: editor)
            center.addObserver(self, selector: #selector(textEdited(_:)), name: NSTextStorage.didProcessEditingNotification, object: storage)
            center.addObserver(self, selector: #selector(invalidateOnNotification(_:)), name: NSWindow.didResignKeyNotification, object: window)
            center.addObserver(self, selector: #selector(invalidateOnNotification(_:)), name: NSApplication.didResignActiveNotification, object: NSApp)
        }

        fileprivate func invalidate() {
            available = false
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func invalidateOnNotification(_ notification: Notification) { invalidate() }

        @objc private func textEdited(_ notification: Notification) {
            if storage?.editedMask.contains(.editedCharacters) == true { invalidate() }
        }

        func insert(_ text: String) -> Bool {
            guard available else { return false }
            invalidate()
            // Recheck in the owner on the same main-actor turn as the first mutation.
            guard CompanionProtocol.canInsert(text), applicationAllowsInsertion(), let editor, let window,
                  let (currentStorage, currentRange) = editor.editableCaret(in: window),
                  currentStorage === storage, currentRange == range,
                  currentStorage.string.utf16.elementsEqual(value) else { return false }
            currentStorage.replaceCharacters(in: range, with: text)
            editor.setSelectedRange(NSRange(location: range.location + text.utf16.count, length: 0))
            editor.didChangeText()
            return true
        }
    }
}
