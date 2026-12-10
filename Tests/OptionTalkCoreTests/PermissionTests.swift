import XCTest
@testable import OptionTalkCore

final class PermissionTests: XCTestCase {
    func testEnabledSettingsMustNotOverrideFalseAXResult() {
        let actual = PermissionState(microphone: true, accessibility: false, inputMonitoring: true)
        XCTAssertFalse(actual.ready)
        XCTAssertEqual(actual.missing(accessibilityLabel: "Device Control and Data Access"), ["Device Control and Data Access"])
    }
    func testRefreshAcceptsGrantAndRevocation() {
        var current = PermissionState(microphone: true, accessibility: false, inputMonitoring: true)
        current = PermissionState(microphone: true, accessibility: true, inputMonitoring: true)
        XCTAssertTrue(current.ready); XCTAssertTrue(current.missing(accessibilityLabel: "AX").isEmpty)
        current = PermissionState(microphone: true, accessibility: false, inputMonitoring: true)
        XCTAssertFalse(current.ready)
    }
    func testVerifiedOSPermissionNames() {
        XCTAssertEqual(PermissionState.accessibilityLabel(major: 27, minor: 2), "Device Control and Data Access")
        XCTAssertEqual(PermissionState.accessibilityLabel(major: 27, minor: 3), "손쉬운 사용 (Accessibility)")
        XCTAssertEqual(PermissionState.accessibilityLabel(major: 28, minor: 0), "손쉬운 사용 (Accessibility)")
    }
}
