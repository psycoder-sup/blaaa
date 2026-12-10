import XCTest
@testable import OptionTalkCore

final class SessionTests: XCTestCase {
    func testRightOptionUsesDeviceBitNotAggregateOption() {
        var gate = OptionKeyGate(side: .right)
        XCTAssertNil(gate.flagsChanged(keyCode: 58, rawFlags: 0x80020))
        XCTAssertEqual(gate.flagsChanged(keyCode: 61, rawFlags: 0x80060), true)
        XCTAssertNil(gate.flagsChanged(keyCode: 61, rawFlags: 0x80060))
        XCTAssertEqual(gate.flagsChanged(keyCode: 61, rawFlags: 0x80020), false) // left stays held
        XCTAssertNil(gate.flagsChanged(keyCode: 58, rawFlags: 0))
    }
    func testReleaseBeforeAsyncPreparationRejectsLateReady() {
        var machine = SessionMachine()
        let old = machine.begin()!
        XCTAssertNil(machine.release())
        XCTAssertFalse(machine.ready(old))
        let next = machine.begin()!
        XCTAssertFalse(machine.finish(old))
        XCTAssertTrue(machine.ready(next))
    }
    func testRapidRepeatDoesNotOverlapProcessing() {
        var machine = SessionMachine()
        let id = machine.begin()!
        XCTAssertNil(machine.begin()); XCTAssertTrue(machine.ready(id))
        XCTAssertEqual(machine.release(), id)
        XCTAssertNil(machine.release()); XCTAssertNil(machine.begin())
        XCTAssertTrue(machine.finish(id)); XCTAssertNotNil(machine.begin())
    }
    func testCancelDiscardsStaleCompletion() {
        var machine = SessionMachine()
        let id = machine.begin()!; _ = machine.ready(id); _ = machine.release()
        machine.cancel(); XCTAssertFalse(machine.finish(id)); XCTAssertNil(machine.id)
    }
    func testKeyResetAllowsFreshPressAfterMissedRelease() {
        var gate = OptionKeyGate(side: .right)
        _ = gate.flagsChanged(keyCode: 61, rawFlags: 0x80040)
        gate.reset(); XCTAssertFalse(gate.held)
        XCTAssertEqual(gate.flagsChanged(keyCode: 61, rawFlags: 0x80040), true)
    }
    func testPartialReplacedAndOnlyFinalTextCommitted() {
        var t = Transcript()
        t.accept("안", isFinal: false); t.accept("안녕하세요", isFinal: false)
        XCTAssertEqual(t.display, "안녕하세요"); XCTAssertEqual(t.finalized, "")
        t.accept("안녕하세요.", isFinal: true); t.accept(" Hello", isFinal: false)
        XCTAssertEqual(t.display, "안녕하세요. Hello")
        t.accept(" Hello.", isFinal: true)
        XCTAssertEqual(t.finalized, "안녕하세요. Hello."); XCTAssertEqual(t.partial, "")
    }
    private func target(pid: Int32 = 100, element: String = "field", window: String = "window", value: String = "hello", location: Int = 5, length: Int = 0, secure: Bool = false, editable: Bool = true) -> TargetFingerprint {
        TargetFingerprint(pid: pid, element: element, window: window, value: value, location: location, length: length, secure: secure, editable: editable)
    }
    func testInsertionAllowsOnlyExactCapturedTarget() {
        let original = target()
        XCTAssertTrue(InsertionPolicy.permits(original: original, current: original, invalidated: false, text: "안녕"))
        for changed in [target(pid: 200), target(element: "other"), target(window: "other"), target(value: "hello!"), target(location: 2), target(length: 1), target(secure: true), target(editable: false)] {
            XCTAssertFalse(InsertionPolicy.permits(original: original, current: changed, invalidated: false, text: "안녕"))
        }
        XCTAssertFalse(InsertionPolicy.permits(original: original, current: original, invalidated: true, text: "안녕")) // away and back
    }
    func testSecureEmptyAndInvalidUTF16RangesRejected() {
        for invalid in [target(secure: true), target(location: -1), target(location: 6), target(location: 4, length: 2), target(editable: false)] {
            XCTAssertFalse(InsertionPolicy.permits(original: invalid, current: invalid, invalidated: false, text: "text"))
        }
        XCTAssertFalse(InsertionPolicy.permits(original: target(), current: target(), invalidated: false, text: " \n"))
        let emoji = target(value: "😀", location: 2)
        XCTAssertTrue(InsertionPolicy.permits(original: emoji, current: emoji, invalidated: false, text: "말"))
    }
    func testCanonicallyEquivalentValueChangeStillInvalidatesUTF16Selection() {
        let original = target(value: "é", location: 1)
        let current = target(value: "e\u{301}", location: 1)
        XCTAssertEqual(original.value, current.value)
        XCTAssertFalse(InsertionPolicy.permits(original: original, current: current, invalidated: false, text: "말"))
    }
    func testClipboardRestoreDoesNotClobberNewCopy() {
        XCTAssertTrue(InsertionPolicy.shouldRestoreClipboard(ownedChange: 12, currentChange: 12))
        XCTAssertFalse(InsertionPolicy.shouldRestoreClipboard(ownedChange: 12, currentChange: 13))
    }
}
