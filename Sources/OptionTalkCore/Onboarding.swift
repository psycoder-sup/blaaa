import Foundation

public enum OnboardingStep: Int, CaseIterable {
    case welcome, permissions, language, playground, ready
}

public enum OnboardingPermission: CaseIterable {
    case microphone, inputMonitoring, accessibility

    public static func next(in state: PermissionState) -> Self? {
        if !state.microphone { return .microphone }
        if !state.inputMonitoring { return .inputMonitoring }
        if !state.accessibility { return .accessibility }
        return nil
    }

    public func settingsURL(major: Int) -> URL {
        let pane: String
        switch self {
        case .microphone: pane = "Privacy_Microphone"
        case .inputMonitoring: pane = "Privacy_ListenEvent"
        case .accessibility: pane = "Privacy_Accessibility"
        }
        let domain = major >= 13 ? "com.apple.settings.PrivacySecurity.extension" : "com.apple.preference.security"
        return URL(string: "x-apple.systempreferences:\(domain)?\(pane)")!
    }
}

public enum OnboardingLanguage: String, CaseIterable {
    case korean = "ko-KR"
    case english = "en-US"

    public static func preferred(in languages: [String]) -> Self {
        for language in languages {
            switch Locale.Language(identifier: language).languageCode?.identifier {
            case "ko": return .korean
            case "en": return .english
            default: continue
            }
        }
        return .english
    }
}

/// Persist only progress, never a cached assertion that an OS permission was granted.
public struct OnboardingProgress {
    public private(set) var step: OnboardingStep
    public private(set) var completed: Bool
    public init(step: Int = 0, completed: Bool = false) {
        self.step = OnboardingStep(rawValue: step) ?? .welcome
        self.completed = completed
    }
    public static func shouldPresent(started: Bool, completed: Bool, existingUser: Bool) -> Bool {
        !completed && (started || !existingUser)
    }
    public func canAdvance(permissions: Bool, model: Bool, transcript: Bool) -> Bool {
        switch step {
        case .permissions: return permissions
        case .language: return permissions && model
        case .playground: return permissions && model && transcript
        case .ready: return permissions && model
        case .welcome: return true
        }
    }
    public mutating func advance(permissions: Bool, model: Bool, transcript: Bool) {
        guard canAdvance(permissions: permissions, model: model, transcript: transcript) else { return }
        if step == .ready { completed = true }
        else if let next = OnboardingStep(rawValue: step.rawValue + 1) { step = next }
    }
    public mutating func back() {
        if let previous = OnboardingStep(rawValue: step.rawValue - 1) { step = previous }
    }

    public mutating func revalidate(permissions: Bool, model: Bool?) {
        guard !completed, step.rawValue > OnboardingStep.permissions.rawValue else { return }
        if !permissions { step = .permissions }
        else if model == false && step.rawValue > OnboardingStep.language.rawValue { step = .language }
    }
}
