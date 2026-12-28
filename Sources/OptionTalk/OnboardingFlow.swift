import AVFoundation
import Combine
import Foundation
import OptionTalkCore
import ServiceManagement

enum OnboardingPreferences {
    static let step = "onboarding.step"
    static let completed = "onboarding.completed"
    static let language = "onboarding.language"
    static let replayStep = "onboarding.replay.step"
    static let replayLanguage = "onboarding.replay.language"

    static func shouldPresent(_ defaults: UserDefaults, domain: String, priorAppData: Bool,
                              permissions: PermissionState) -> Bool {
        let persisted = defaults.persistentDomain(forName: domain) ?? [:]
        let existingPreference = ["locale", "optionSide", "useNano", "allowPaste",
                                  "SUEnableAutomaticChecks", "SULastCheckTime", "SUHasLaunchedBefore"]
            .contains { persisted[$0] != nil }
        return OnboardingProgress.shouldPresent(started: persisted[step] != nil,
                                                completed: persisted[completed] as? Bool == true,
                                                existingUser: priorAppData || existingPreference ||
                                                    permissions.microphone || permissions.inputMonitoring || permissions.accessibility)
    }
}

enum OnboardingMicrophone {
    case undetermined, denied, authorized

    static var current: Self {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: return .undetermined
        case .authorized: return .authorized
        default: return .denied
        }
    }
}

enum OnboardingModelState: Equatable {
    case unchecked, checking, notInstalled, downloading, ready, failed

    var working: Bool { self == .checking || self == .downloading }
}

enum OnboardingLoginState {
    case off, enabled, approval, failed
}

enum WelcomeOptionDemo: Equatable {
    case idle, held(since: Double), released

    var isHeld: Bool {
        if case .held = self { return true }
        return false
    }

    func levels(at time: Double, reduceMotion: Bool) -> [Double] {
        guard case .held(let since) = self else { return Array(repeating: 0, count: 7) }
        let envelope = [0.32, 0.55, 0.80, 1, 0.76, 0.54, 0.31]
        let age = max(0, time - since)
        return envelope.enumerated().map { index, peak in
            if reduceMotion { return peak * 0.58 }
            let lane = Double(index)
            return peak * (0.57 + 0.26 * sin(age * 8 + lane * 0.84) + 0.17 * sin(age * 13 - lane * 1.2))
        }
    }
}

@MainActor final class OnboardingFlow: ObservableObject {
    typealias ModelLoader = (OnboardingLanguage, Bool, () -> Bool, (Progress) -> Void) async throws -> AppleSpeechPreparation

    let model: AppModel
    private let defaults: UserDefaults
    private let readPermissions: () -> PermissionState
    private let readMicrophone: () -> OnboardingMicrophone
    private let requestMicrophone: () async -> Void
    private let prepareSpeech: ModelLoader
    private let getLogin: () -> OnboardingLoginState
    private let registerLogin: () throws -> Void

    @Published private(set) var progress = OnboardingProgress()
    @Published private(set) var permissions = PermissionState(microphone: false, accessibility: false, inputMonitoring: false)
    @Published private(set) var microphone = OnboardingMicrophone.undetermined
    @Published private(set) var requestingMicrophone = false
    @Published private(set) var language = OnboardingLanguage.english
    @Published private(set) var modelState = OnboardingModelState.unchecked
    @Published private(set) var download: Progress?
    @Published private(set) var login = OnboardingLoginState.off
    @Published private(set) var manual = false
    @Published private(set) var guiding: OnboardingPermission?
    @Published private(set) var rechecked = false
    @Published private(set) var welcomeDemo = WelcomeOptionDemo.idle
    @Published private(set) var isWindowPresented = false
    @Published private(set) var artworkPausedAt: Double? = 0

    private(set) var isOpen = false
    private var replay = false
    private var key = false
    private var welcomeKey = OptionKeyGate()
    private var modelTask: Task<Void, Never>?
    private var generation = 0

    var openPermission: ((OnboardingPermission) -> Void)?
    var canContinueGuide: (() -> Bool)?
    var stopGuide: (() -> Void)?
    var returnToWindow: (() -> Void)?
    var didFinish: (() -> Void)?

    init(model: AppModel, defaults: UserDefaults = .standard,
         readPermissions: @escaping () -> PermissionState = { AppModel.systemPermissions() },
         readMicrophone: @escaping () -> OnboardingMicrophone = { .current },
         requestMicrophone: @escaping () async -> Void = { _ = await AVCaptureDevice.requestAccess(for: .audio) },
         prepareSpeech: @escaping ModelLoader = { language, download, current, report in
             try await AppleSpeechPreparation.load(locale: language.rawValue, download: download, preload: true,
                                                   isCurrent: current, reportDownload: report)
         },
         getLogin: @escaping () -> OnboardingLoginState = {
             switch SMAppService.mainApp.status {
             case .enabled: return .enabled
             case .requiresApproval: return .approval
             default: return .off
             }
         },
         registerLogin: @escaping () throws -> Void = { try SMAppService.mainApp.register() }) {
        self.model = model
        self.defaults = defaults
        self.readPermissions = readPermissions
        self.readMicrophone = readMicrophone
        self.requestMicrophone = requestMicrophone
        self.prepareSpeech = prepareSpeech
        self.getLogin = getLogin
        self.registerLogin = registerLogin
    }

    var step: OnboardingStep { progress.step }
    var nextPermission: OnboardingPermission? { .next(in: permissions) }
    var canAdvance: Bool {
        progress.canAdvance(permissions: permissions.ready, model: modelState == .ready,
                            transcript: model.practiceResult != nil && !model.busy)
    }

    func open(replay: Bool) {
        guard !isOpen else { return }
        isOpen = true
        self.replay = replay
        model.setOnboardingInput(.paused)
        model.resetPractice()
        let preferred = OnboardingLanguage.preferred(in: Locale.preferredLanguages)
        let saved = defaults.string(forKey: languageKey).flatMap(OnboardingLanguage.init(rawValue:))
        language = saved ?? (replay ? OnboardingLanguage(rawValue: model.locale) : nil) ?? preferred
        progress = OnboardingProgress(step: defaults.integer(forKey: stepKey))
        saveStep()
        refresh()
        enteredStep()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        setWindowPresented(false)
        resetWelcomeDemo()
        cancelModel()
        clearGuide()
        model.setOnboardingInput(.closed)
    }

    func setKey(_ key: Bool) {
        self.key = key
        if key {
            if artworkPausedAt != nil { artworkPausedAt = nil }
        } else if artworkPausedAt == nil {
            artworkPausedAt = OnboardingClock.now
        }
        if !key {
            welcomeKey.reset()
            if welcomeDemo.isHeld { welcomeDemo = .idle }
        }
        updateInput()
    }

    func setWindowPresented(_ presented: Bool) {
        if presented != isWindowPresented { isWindowPresented = presented }
        if !presented { setKey(false) }
    }

    func welcomeFlagsChanged(code: Int, flags: UInt64, at time: Double) {
        guard isOpen, key, step == .welcome else { return }
        if welcomeKey.side != model.shortcut { welcomeKey = OptionKeyGate(side: model.shortcut) }
        guard let down = welcomeKey.flagsChanged(keyCode: code, rawFlags: flags) else { return }
        welcomeDemo = down ? .held(since: time) : .released
    }

    func toggleWelcomeDemo(at time: Double) {
        guard isOpen, key, step == .welcome, !welcomeKey.held else { return }
        welcomeDemo = welcomeDemo.isHeld ? .released : .held(since: time)
    }

    private func resetWelcomeDemo() {
        welcomeKey.reset()
        if welcomeDemo != .idle { welcomeDemo = .idle }
    }

    func refresh(_ knownPermissions: PermissionState? = nil) {
        guard isOpen else { return }
        let latest = knownPermissions ?? readPermissions()
        let oldPermission = nextPermission
        if permissions != latest { permissions = latest }
        let mic = latest.microphone ? OnboardingMicrophone.authorized : readMicrophone()
        if microphone != mic { microphone = mic }
        if step == .ready, login != .failed { login = getLogin() }

        var revalidated = progress
        revalidated.revalidate(permissions: permissions.ready, model: nil)
        if revalidated.step != step { change(to: revalidated) }

        guard step == .permissions else { return }
        if permissions.ready {
            let wasGuiding = guiding != nil || manual
            advance()
            if wasGuiding { returnToWindow?() }
        } else if oldPermission != nextPermission && (guiding != nil || manual) {
            let continueGuide = guiding == .inputMonitoring && !manual && nextPermission == .accessibility &&
                canContinueGuide?() == true
            clearGuide()
            if continueGuide { allow(.accessibility) }
            else { returnToWindow?() }
        }
    }

    func allow(_ permission: OnboardingPermission) {
        guard step == .permissions, nextPermission == permission, !requestingMicrophone else { return }
        rechecked = false
        if permission == .microphone && microphone == .undetermined {
            requestingMicrophone = true
            Task { [weak self, requestMicrophone] in
                await requestMicrophone()
                guard let self else { return }
                self.requestingMicrophone = false
                self.refresh()
            }
        } else {
            guiding = permission
            manual = manual || permission == .microphone
            openPermission?(permission)
        }
    }

    func checkAgain() {
        refresh()
        if step == .permissions {
            rechecked = true
            showManual()
        }
    }

    func showManual() {
        guard step == .permissions else { return }
        manual = true
        stopGuide?()
    }

    func leaveGuide() {
        showManual()
        returnToWindow?()
    }

    func chooseLanguage(_ value: OnboardingLanguage) {
        guard step == .language, value != language else { return }
        cancelModel()
        language = value
        defaults.set(value.rawValue, forKey: languageKey)
        prepare(download: false)
    }

    func prepare(download shouldDownload: Bool) {
        guard isOpen, step.rawValue >= OnboardingStep.language.rawValue, !modelState.working else { return }
        let token = generation
        let language = language
        modelState = shouldDownload ? .downloading : .checking
        modelTask = Task { [weak self, prepareSpeech] in
            let current = { [weak self] in
                self?.isOpen == true && self?.generation == token && !Task.isCancelled
            }
            guard current() else { return }
            let result: OnboardingModelState
            do {
                let prepared = try await prepareSpeech(language, shouldDownload, current) { [weak self] progress in
                    if current() { self?.download = progress }
                }
                guard current(), let self else { return }
                self.model.setPracticeSpeech(prepared.speech)
                result = prepared.available ? .ready : .notInstalled
            } catch {
                guard current() else { return }
                result = .failed
            }
            guard let self, current() else { return }
            self.download = nil
            self.modelTask = nil
            self.modelState = result
            var revalidated = self.progress
            revalidated.revalidate(permissions: self.permissions.ready, model: result == .ready)
            if revalidated.step != self.step { self.change(to: revalidated) }
            self.updateInput()
        }
    }

    func next() {
        let previous = step
        refresh()
        guard isOpen, step == previous else { return }
        advance()
    }

    func back() {
        guard isOpen, step != .welcome else { return }
        var next = progress
        // Grants that have already been verified do not need a second walkthrough.
        repeat { next.back() } while next.step == .permissions && permissions.ready
        change(to: next)
    }

    func startAtLogin() {
        guard isOpen, step == .ready, login != .enabled, login != .approval else { return }
        do {
            try registerLogin()
            let result = getLogin()
            login = result == .off ? .failed : result
        } catch { login = .failed }
    }

    private func advance() {
        guard canAdvance else { return }
        var next = progress
        next.advance(permissions: permissions.ready, model: modelState == .ready,
                     transcript: model.practiceResult != nil)
        if next.completed {
            if !replay {
                model.saveFirstRunLanguage(language)
                defaults.set(true, forKey: OnboardingPreferences.completed)
            } else {
                defaults.removeObject(forKey: OnboardingPreferences.replayStep)
                defaults.removeObject(forKey: OnboardingPreferences.replayLanguage)
            }
            progress = next
            close()
            didFinish?()
        } else { change(to: next) }
    }

    private func change(to next: OnboardingProgress) {
        let leavingPractice = step == .playground && next.step != .playground
        if step == .welcome { resetWelcomeDemo() }
        progress = next
        saveStep()
        if next.step.rawValue < OnboardingStep.language.rawValue { cancelModel() }
        if next.step != .permissions { clearGuide() }
        if leavingPractice { model.resetPractice() }
        enteredStep()
    }

    private func enteredStep() {
        if step.rawValue >= OnboardingStep.language.rawValue, modelState == .unchecked { prepare(download: false) }
        if step == .playground { model.resetPractice() }
        if step == .ready { login = getLogin() }
        updateInput()
    }

    private func updateInput() {
        guard isOpen else { return }
        let active = key && step == .playground && permissions.ready && modelState == .ready
        model.setOnboardingInput(active ? .practice(language) : .paused)
    }

    private var stepKey: String { replay ? OnboardingPreferences.replayStep : OnboardingPreferences.step }
    private var languageKey: String { replay ? OnboardingPreferences.replayLanguage : OnboardingPreferences.language }
    private func saveStep() { defaults.set(step.rawValue, forKey: stepKey) }

    private func cancelModel() {
        generation += 1
        modelTask?.cancel()
        modelTask = nil
        download = nil
        modelState = .unchecked
        model.setPracticeSpeech(nil)
    }

    private func clearGuide() {
        if guiding != nil || manual { stopGuide?() }
        guiding = nil
        manual = false
        rechecked = false
    }
}
