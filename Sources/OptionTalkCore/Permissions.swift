import Foundation

public struct PermissionState: Equatable {
    public let microphone: Bool
    public let accessibility: Bool
    public let inputMonitoring: Bool
    public init(microphone: Bool, accessibility: Bool, inputMonitoring: Bool) {
        self.microphone = microphone; self.accessibility = accessibility; self.inputMonitoring = inputMonitoring
    }
    public var ready: Bool { microphone && accessibility && inputMonitoring }
    public func missing(accessibilityLabel: String, microphoneLabel: String = "마이크",
                        inputMonitoringLabel: String = "입력 모니터링") -> [String] {
        [(microphone, microphoneLabel), (accessibility, accessibilityLabel), (inputMonitoring, inputMonitoringLabel)]
            .compactMap { $0.0 ? nil : $0.1 }
    }
    public static func accessibilityLabel(major: Int, minor: Int) -> String {
        usesDeviceControlAndDataAccess(major: major, minor: minor)
            ? "Device Control and Data Access" : "손쉬운 사용 (Accessibility)"
    }
    public static func usesDeviceControlAndDataAccess(major: Int, minor: Int) -> Bool {
        // Verified on macOS 27.2.1; Apple split this setting again starting in 27.3.
        major == 27 && minor < 3
    }
}
