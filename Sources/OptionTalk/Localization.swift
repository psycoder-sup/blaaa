import BlaaaLocalization
import Foundation
import OptionTalkCore

typealias L10n = AppStrings

extension AppStrings {
    static let accessibilityPermissionKey: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let deviceControl = PermissionState.usesDeviceControlAndDataAccess(major: version.majorVersion, minor: version.minorVersion)
        return deviceControl ? "permissions.deviceControl" : "permissions.accessibility"
    }()
}

extension OptionSide {
    var localizedLabel: String { L10n.text(self == .left ? "shortcut.left" : "shortcut.right") }
}
