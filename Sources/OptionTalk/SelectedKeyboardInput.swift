import Carbon
import Foundation
import OptionTalkCore

@MainActor enum SelectedKeyboardInput {
    static var didChange: Notification.Name {
        Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
    }

    static func read() -> KeyboardInputSource? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }

        func stringProperty(_ key: CFString) -> String? {
            guard let property = TISGetInputSourceProperty(source, key) else { return nil }
            return Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
        }

        return KeyboardInputSource(
            sourceID: stringProperty(kTISPropertyInputSourceID),
            modeID: stringProperty(kTISPropertyInputModeID)
        )
    }
}
