import BlaaaLocalization
import OptionTalkCore

typealias L10n = AppStrings

extension OptionSide {
    var localizedLabel: String { L10n.text(self == .left ? "shortcut.left" : "shortcut.right") }
}
