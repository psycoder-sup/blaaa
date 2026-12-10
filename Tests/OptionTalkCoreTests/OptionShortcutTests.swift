import XCTest
@testable import OptionTalkCore

final class OptionShortcutTests: XCTestCase {
    func testMissingAXEnabledIsNotDisabledButRequiresWritableTextField() {
        XCTAssertTrue(InsertionPolicy.editableField(enabled: nil, textRole: true, writable: true))
        XCTAssertFalse(InsertionPolicy.editableField(enabled: nil, textRole: true, writable: false))
        XCTAssertFalse(InsertionPolicy.editableField(enabled: false, textRole: true, writable: true))
        XCTAssertFalse(InsertionPolicy.editableField(enabled: true, textRole: false, writable: true))
    }
    func testDefaultLeftOptionAndOppositeKeyIgnored() {
        var gate = OptionKeyGate()
        XCTAssertEqual(gate.side, .left)
        XCTAssertNil(gate.flagsChanged(keyCode: 61, rawFlags: 0x80040))
        XCTAssertEqual(gate.flagsChanged(keyCode: 58, rawFlags: 0x80020), true)
        XCTAssertNil(gate.flagsChanged(keyCode: 58, rawFlags: 0x80020))
        XCTAssertEqual(gate.flagsChanged(keyCode: 58, rawFlags: 0), false)
    }
    func testEitherSelectedSideReleasesWhileOppositeOptionRemainsHeld() {
        for side in OptionSide.allCases {
            let other: OptionSide = side == .left ? .right : .left
            var gate = OptionKeyGate(side: side)
            XCTAssertEqual(gate.flagsChanged(keyCode: side.keyCode, rawFlags: 0x80000 | side.deviceMask), true)
            XCTAssertNil(gate.flagsChanged(keyCode: other.keyCode, rawFlags: 0x80060))
            XCTAssertTrue(gate.held)
            XCTAssertEqual(gate.flagsChanged(keyCode: side.keyCode, rawFlags: 0x80000 | other.deviceMask), false)
            XCTAssertNil(gate.flagsChanged(keyCode: other.keyCode, rawFlags: 0))
        }
    }
    func testSelectedKeyAggregateFallbackForEventSourcesWithoutSideBits() {
        for side in OptionSide.allCases {
            var gate = OptionKeyGate(side: side)
            XCTAssertEqual(gate.flagsChanged(keyCode: side.keyCode, rawFlags: 0x80000), true)
            XCTAssertEqual(gate.flagsChanged(keyCode: side.keyCode, rawFlags: 0), false)
        }
    }
    func testWatchdogDoesNotImmediatelyCancelNewPressOnStaleKeyState() {
        var watchdog = OptionReleaseWatchdog()
        watchdog.pressed(at: 10)
        for time in [10.01, 10.12, 10.24, 10.34] {
            XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0, side: .left, time: time))
        }
        XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0, side: .left, time: 10.4))
        XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0x80020, side: .left, time: 10.5))
        XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0, side: .left, time: 10.6))
    }
    func testWatchdogRequiresBothSignalsMissingThreeConsecutiveSamples() {
        for side in OptionSide.allCases {
            var watchdog = OptionReleaseWatchdog(); watchdog.pressed(at: 0)
            for i in 1...5 {
                XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0x80000 | side.deviceMask, side: side, time: Double(i)))
                XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: true, rawFlags: 0, side: side, time: Double(i)))
            }
            XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0, side: side, time: 6))
            XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0, side: side, time: 7))
            XCTAssertTrue(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0, side: side, time: 8))
        }
    }
    func testPermanentlyUnavailablePollingCannotCancelPhysicalHold() {
        var watchdog = OptionReleaseWatchdog(); watchdog.pressed(at: 0)
        for i in 1...100 {
            XCTAssertFalse(watchdog.shouldCancel(held: true, keyDown: false, rawFlags: 0, side: .left, time: Double(i)))
        }
    }
    func testPreparationReturnsExplicitReasonWithoutEnteringRecording() {
        var machine = SessionMachine(); let id = machine.begin()!
        XCTAssertEqual(machine.completePreparation(id, keyHeld: false, targetValid: true), .keyReleased)
        XCTAssertEqual(machine.phase, .preparing(id))
        XCTAssertEqual(machine.completePreparation(id, keyHeld: true, targetValid: false), .targetChanged)
        XCTAssertEqual(machine.phase, .preparing(id))
        XCTAssertEqual(machine.completePreparation(id, keyHeld: true, targetValid: true), .ready)
        XCTAssertEqual(machine.phase, .recording(id))
    }
    func testRapidReleaseAndNewPressCannotAdoptOldMicrophoneStart() {
        var machine = SessionMachine(); let old = machine.begin()!
        XCTAssertNil(machine.release()); let current = machine.begin()!
        XCTAssertEqual(machine.completePreparation(old, keyHeld: true, targetValid: true), .stale)
        XCTAssertEqual(machine.phase, .preparing(current))
        XCTAssertEqual(machine.completePreparation(current, keyHeld: true, targetValid: true), .ready)
        machine.cancel()
        XCTAssertEqual(machine.completePreparation(current, keyHeld: true, targetValid: true), .stale)
    }
}
