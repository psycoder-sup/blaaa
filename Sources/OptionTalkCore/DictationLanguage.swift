public enum DictationLanguage: String, CaseIterable {
    case korean = "ko-KR"
    case english = "en-US"

    public var label: String {
        switch self {
        case .korean: return "한국어"
        case .english: return "English"
        }
    }
}

public struct KeyboardInputSource {
    public let sourceID: String?
    public let modeID: String?

    public init(sourceID: String?, modeID: String?) {
        self.sourceID = sourceID
        self.modeID = modeID
    }

    public var dictationLanguage: DictationLanguage? {
        let twoSetKorean = "com.apple.inputmethod.Korean.2SetKorean"
        // An explicit mode takes precedence over the parent source.
        if let modeID { return modeID == twoSetKorean ? .korean : nil }
        switch sourceID {
        case twoSetKorean: return .korean
        case "com.apple.keylayout.ABC": return .english
        default: return nil
        }
    }
}
