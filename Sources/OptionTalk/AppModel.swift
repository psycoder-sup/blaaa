import AppKit
import AVFoundation
import Combine
import Carbon
import Speech
import SwiftUI
import OptionTalkCore

enum OnboardingInput: Equatable {
    case closed, paused, practice(OnboardingLanguage)
}

@MainActor final class AppModel: ObservableObject {
    static let clipboardRecoveryStatus = L10n.text("dictation.clipboardRecovery")
    static let unconfirmedClipboardRecoveryStatus = L10n.text("recovery.unconfirmedReady")
    let clipboardRecovered = PassthroughSubject<Void, Never>()
    @Published var status = ""
    private let preferences: UserDefaults
    @Published var shortcut: OptionSide {
        didSet {
            preferences.set(shortcut.rawValue, forKey: "optionSide")
            cancel(L10n.text("dictation.changedShortcut")); keys.select(shortcut)
            status = L10n.text("dictation.holdShortcut", shortcut.localizedLabel); error = false
        }
    }
    @Published var keyDiagnostic = L10n.text("keys.waiting")
    @Published var sessionEvents: [String] = []
    @Published var keyReceipt = L10n.text("keys.noEvent")
    // A blocked press belongs to one preparation generation and is consumed once.
    private var pendingPress: (fromButton: Bool, generation: Int)?
    private var buttonHeld = false
    private var buttonSession = false
    private var diagnosticButtonTarget: InsertionTarget?
    @Published private(set) var preview = ""
    @Published private(set) var finalTranscript: FinalTranscript?
    var text: String { finalTranscript?.corrected ?? "" }
    @Published private(set) var machine = SessionMachine() {
        didSet {
            guard oldValue.phase != machine.phase, !practiceSession else { return }
            switch (oldValue.phase, machine.phase) {
            case (_, .preparing): recordingCue(nil)
            case (.preparing, .recording): recordingCue(.start)
            case (.recording, .processing), (.recording, .idle): recordingCue(error ? nil : .stop)
            default: break
            }
        }
    }
    var busy: Bool { machine.phase != .idle || runningAudioFixture }
    var recording: Bool {
        if case .recording = machine.phase { return true }
        return false
    }
    @Published private var runningAudioFixture = false
    @Published private(set) var inputLevel = 0
    @Published private(set) var inputBands = BandSnapshot.zero
    @Published var error = false
    var openSettings: ((SettingsSection) -> Void)?
    @Published var locale: String {
        didSet {
            guard locale != oldValue else { return }
            preferences.set(locale, forKey: "locale")
            cancel(L10n.text("dictation.changedLanguage"))
            appleGeneration += 1
            appleModelReady = false
            preloadedSpeech = nil
            modelStatus = L10n.text("models.checking")
            Task { await checkModel(download: false) }
        }
    }
    @Published var allowPaste: Bool {
        didSet { preferences.set(allowPaste, forKey: "allowPaste") }
    }
    @Published var nanoRecognitionLanguage: NanoRecognitionLanguage {
        didSet {
            preferences.set(nanoRecognitionLanguage.rawValue, forKey: "nanoRecognitionLanguage")
            if nano != nil { nanoStatus = L10n.text(nanoRecognitionLanguage == .korean ? "models.nanoReadyKorean" : "models.nanoReady") }
        }
    }
    @Published var useNano: Bool {
        didSet {
            guard useNano != oldValue else { return }
            pendingPress = nil
            saveNanoPreference(useNano)
            appleGeneration += 1
            preloadedSpeech = nil
            if !useNano { Task { await checkModel(download: false) } }
            updateNanoAvailability()
        }
    }
    @Published private(set) var nanoStatus = ""
    @Published private(set) var nano: NanoSpeechRuntime?
    private let saveNanoPreference: (Bool) -> Void
    private let loadNano: () async throws -> NanoSpeechRuntime?
    private var nanoLoad: Task<Void, Never>?
    private var nanoGeneration = 0
    private var appleGeneration = 0
    private let loadApple: (String, Bool, Bool, () -> Bool) async throws -> AppleSpeechPreparation
    private var shuttingDown = false
    var hasPreloadedAppleSpeech: Bool { preloadedSpeech != nil }
    @Published var modelStatus = L10n.text("models.checkingOnDevice")
    @Published private(set) var appleModelReady = false
    private var activeNano: NanoSpeechRuntime? { useNano ? nano : nil }
    var modelReady: Bool { activeNano != nil || appleModelReady }

    func makeDictationSpeech() -> DictationSpeech {
        if let activeNano { return NanoSpeechSession(runtime: activeNano, recognitionLanguage: nanoRecognitionLanguage) }
        return SpeechSession()
    }
    var showsLivePreview: Bool { recording && !preview.isEmpty }
    @Published var preparingModel = false
    @Published var microphone = false
    @Published var accessibility = false
    @Published var inputMonitoring = false
    private let recordingCue: (RecordingCue?) -> Void
    private var preloadedSpeech: PreparedSpeech?
    private var speech: DictationSpeech?
    private var target: DictationInsertionTarget?
    private var work: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var timer: Timer?
    private var meterTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private let sessionFixture: SessionFixtureConfiguration?
    let dictionary: DictionaryStore
    let pronunciation = PronunciationCapture()
    var dictionaryIsKey: (() -> Bool)?
    var replayOnboarding: (() -> Void)?
    var didChangePermissions: ((PermissionState) -> Void)?
    @Published private(set) var onboardingInput = OnboardingInput.closed
    var onboardingVisible: Bool { onboardingInput != .closed }
    var showsDictationIndicator: Bool { !onboardingVisible && machine.phase.showsDictationIndicator }
    private var practiceSession = false
    private var practiceSpeech: PreparedSpeech?
    @Published private(set) var practiceResult: String?
    var openDictionary: ((DictionaryRoute) -> Void)?
    let keys = GlobalKeys()
    init(
        sessionFixture: SessionFixtureConfiguration? = nil,
        dictionaryURL: URL? = nil,
        preferences: UserDefaults = .standard,
        firstOnboarding: Bool = false,
        useNano: Bool? = nil,
        saveNanoPreference: ((Bool) -> Void)? = nil,
        loadNano: @escaping () async throws -> NanoSpeechRuntime? = { try await NanoSpeechRuntime.loadInstalled() },
        loadApple: @escaping (String, Bool, Bool, () -> Bool) async throws -> AppleSpeechPreparation = { try await AppleSpeechPreparation.load(locale: $0, download: $1, preload: $2, isCurrent: $3) },
        recordingCue: ((RecordingCue?) -> Void)? = nil
    ) {
        self.sessionFixture = sessionFixture
        self.preferences = preferences
        nanoRecognitionLanguage = NanoRecognitionLanguage(rawValue: preferences.string(forKey: "nanoRecognitionLanguage") ?? "") ?? .automatic
        dictionary = DictionaryStore(url: dictionaryURL)
        shortcut = OptionSide(rawValue: preferences.string(forKey: "optionSide") ?? "left") ?? .left
        locale = preferences.string(forKey: "locale") ?? (firstOnboarding
            ? OnboardingLanguage.preferred(in: Locale.preferredLanguages).rawValue : "ko-KR")
        allowPaste = preferences.bool(forKey: "allowPaste")
        let nanoEnabled = useNano ?? (preferences.object(forKey: "useNano") as? Bool) ?? !firstOnboarding
        self.useNano = nanoEnabled
        self.saveNanoPreference = saveNanoPreference ?? { preferences.set($0, forKey: "useNano") }
        self.loadNano = loadNano
        self.loadApple = loadApple
        self.recordingCue = recordingCue ?? (sessionFixture == nil ? RecordingCuePlayer().update : { _ in })
        nanoStatus = nanoEnabled ? L10n.text("models.nanoChecking") : L10n.text("models.nanoOff")
        status = L10n.text("dictation.holdShortcut", shortcut.localizedLabel)
    }
    var showTestField: (() -> Void)?
    var accessibilityLabel: String { L10n.text(L10n.accessibilityPermissionKey) }
    var permissions: PermissionState { PermissionState(microphone: microphone, accessibility: accessibility, inputMonitoring: inputMonitoring) }
    var permissionDiagnostic: String {
        L10n.text("permissions.report", String(accessibility), String(microphone), String(inputMonitoring),
                  L10n.text(keys.connected ? "keys.connected" : "keys.disconnected"), shortcut.localizedLabel,
                  keyDiagnostic, PipelineDiagnostics.shared.url.path,
                  String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path)
    }
    private func trace(_ event: String) {
        sessionEvents.append(Date().formatted(date: .omitted, time: .standard) + " " + event)
        if sessionEvents.count > 6 { sessionEvents.removeFirst(sessionEvents.count - 6) }
    }
    func checkShortcut() {
        guard !busy else { return }
        let result = keys.selfCheck(); keys.select(shortcut)
        trace(result.message); status = result.message; error = !result.passed
    }
    func reportDedicatedCheck(_ report: String, passed: Bool) {
        trace(report); status = report; error = !passed
    }

    func launch() {
        PipelineDiagnostics.shared.record("APP_START", fields: ["shortcut": shortcut.rawValue])
        keys.onDiagnostic = { [weak self] event in self?.keyDiagnostic = event }
        keys.onLiveOption = { [weak self] count, code in
            guard let self else { return }
            let received: OptionSide = code == 58 ? .left : .right
            self.keyReceipt = L10n.text("keys.receipt", received.localizedLabel, Int64(count), Date().formatted(date: .omitted, time: .standard))
            if code != self.shortcut.keyCode && !self.busy && self.onboardingInput != .paused {
                self.status = L10n.text("keys.otherOption", self.shortcut.localizedLabel, received.localizedLabel)
            }
        }
        keys.onPointerRelease = { [weak self] in if self?.buttonHeld == true { self?.holdButton(false) } }
        keys.select(shortcut)
        status = L10n.text("dictation.holdShortcut", shortcut.localizedLabel)
        refreshPermissions()
        configureKeyActions()
        if !keys.start() { status = L10n.text("keys.accessFailure"); error = true }
        timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshPermissions(); self.keys.reconcile()
                if self.pronunciation.state == .recording, !self.microphone { self.pronunciation.cancel() }
                switch self.machine.phase {
                case .preparing, .recording:
                    if !self.microphone || (!self.buttonSession && !self.inputMonitoring) { self.cancel(L10n.text("dictation.permissionsChanged")) }
                case .processing:
                    _ = self.target?.validate(text: "check")
                case .idle: break
                }
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.target?.invalidate() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.pronunciation.cancel()
                self?.cancel(L10n.text("dictation.sleep"))
            }
        }
        if !onboardingVisible {
            Task { await checkModel(download: false) }
            updateNanoAvailability()
        }
    }

    func updateNanoAvailability() {
        guard !shuttingDown else { return }
        nanoGeneration += 1
        let generation = nanoGeneration
        nanoLoad?.cancel()
        guard useNano else {
            nanoLoad?.cancel()
            nano = nil
            nanoStatus = L10n.text("models.nanoOff")
            return
        }
        nanoStatus = L10n.text("models.nanoLoading")
        let previous = nanoLoad
        nanoLoad = Task { [weak self, loadNano] in
            // A cancelled Core ML load can still be running. Let it finish before loading again.
            await previous?.value
            guard !Task.isCancelled else { return }
            defer {
                if let self, self.nanoGeneration == generation { self.nanoLoad = nil }
            }
            do {
                let loaded = try await loadNano()
                guard !Task.isCancelled, let self, self.nanoGeneration == generation, self.useNano, !self.shuttingDown else { return }
                nano = loaded
                nanoStatus = loaded == nil ? L10n.text("models.nanoMissing") : L10n.text(nanoRecognitionLanguage == .korean ? "models.nanoReadyKorean" : "models.nanoReady")
                if loaded != nil { PipelineDiagnostics.shared.record("NANO_MODEL_READY") }
            } catch {
                guard !Task.isCancelled, let self, self.nanoGeneration == generation, self.useNano, !self.shuttingDown else { return }
                nanoStatus = L10n.text("models.nanoFailed")
                PipelineDiagnostics.shared.record("NANO_MODEL_FAILED")
            }
        }
    }

    func refreshInputLevel() {
        let bands = recording ? speech?.inputBands ?? .zero : .zero
        if inputBands != bands { inputBands = bands }
        let level = recording ? speech?.inputLevel ?? 0 : 0
        if inputLevel != level { inputLevel = level }
    }
    private func configureKeyActions() {
        keys.onHold = { [weak self] down in
            guard let self, self.onboardingInput != .paused, !self.buttonSession else { return }
            if self.machine.id == nil, self.pronunciation.isActive || self.dictionaryIsKey?() == true { return }
            if down { self.begin() } else { self.release(captureTarget: self.sessionFixture?.pid != 0) }
        }
        keys.onMissedRelease = { [weak self] in
            guard let self, !self.buttonSession else { return }
            // Polling finds the release late, when the release-time caret may already be gone.
            self.release(captureTarget: false)
        }
        keys.onInterruption = { [weak self] reason in self?.cancel(reason) }
        keys.onEditorInteraction = { [weak self] in self?.target?.invalidate() }
    }
    nonisolated static func systemPermissions() -> PermissionState {
        PermissionState(microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                        accessibility: AXIsProcessTrusted(), inputMonitoring: CGPreflightListenEventAccess())
    }

    func refreshPermissions() {
        let live = Self.systemPermissions()
        let old = permissions
        let (mic, ax, input) = (live.microphone, live.accessibility, live.inputMonitoring)
        if microphone != mic || accessibility != ax || inputMonitoring != input {
            PipelineDiagnostics.shared.record("PERMISSIONS", fields: ["microphone": String(mic), "ax": String(ax), "input": String(input)])
        }
        if microphone != mic { microphone = mic }
        if accessibility != ax { accessibility = ax }
        if inputMonitoring != input {
            inputMonitoring = input
            if input { _ = keys.start() }
        }
        if old != live { didChangePermissions?(live) }
    }
    func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in Task { @MainActor in self?.refreshPermissions() } }
    }
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options); openPrivacy("Privacy_Accessibility")
    }
    func requestInput() { _ = CGRequestListenEventAccess(); openPrivacy("Privacy_ListenEvent") }
    func openPrivacy(_ pane: String) { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) } }
    func reconnect() {
        cancel(L10n.text("keys.reconnectCanceled"))
        refreshPermissions(); keys.stop()
        let connected = keys.start()
        let missing = permissions.missing(accessibilityLabel: accessibilityLabel,
                                          microphoneLabel: L10n.text("permissions.microphone"),
                                          inputMonitoringLabel: L10n.text("permissions.inputMonitoring"))
        status = !missing.isEmpty ? L10n.text("permissions.missing", missing.joined(separator: " · ")) : connected ? L10n.text("permissions.ready", shortcut.localizedLabel) : L10n.text("keys.restart")
        error = !missing.isEmpty || !connected
    }
    func checkModel(download: Bool) async {
        guard !shuttingDown, !onboardingVisible, !preparingModel, !busy else { return }
        let generation = appleGeneration
        preparingModel = true
        defer {
            preparingModel = false
            if let pending = pendingPress, pending.generation == generation {
                pendingPress = nil
                if !shuttingDown, pending.generation == appleGeneration,
                   pending.fromButton ? buttonHeld : keys.held {
                    if modelReady { begin(fromButton: pending.fromButton) }
                    else { status = modelStatus; error = true }
                }
            }
        }
        let requested = locale
        var retryLatest = false
        defer { if !shuttingDown && (retryLatest || generation != appleGeneration) { Task { await checkModel(download: false) } } }
        do {
            let preload = !useNano
            modelStatus = L10n.text(download ? "models.downloading" : "models.preload", requested)
            if preload { PipelineDiagnostics.shared.record("MODEL_PRELOAD_BEGIN", fields: ["locale": requested]) }
            let prepared = try await loadApple(requested, download, preload) { [weak self] in
                guard let self else { return false }
                return !self.shuttingDown && !self.useNano && self.appleGeneration == generation
            }
            guard !shuttingDown, requested == locale, generation == appleGeneration else { retryLatest = true; return }
            preloadedSpeech = useNano ? nil : prepared.speech
            appleModelReady = prepared.available
            modelStatus = L10n.text(prepared.available ? "models.ready" : "models.downloadNeeded", prepared.name)
            if preloadedSpeech != nil { PipelineDiagnostics.shared.record("MODEL_PRELOAD_READY", fields: ["locale": requested]) }
        } catch {
            guard !shuttingDown, requested == locale, generation == appleGeneration else { retryLatest = true; return }
            preloadedSpeech = nil
            appleModelReady = false
            modelStatus = L10n.text("models.failed", error.localizedDescription)
            PipelineDiagnostics.shared.record("MODEL_PRELOAD_FAILED", fields: ["locale": requested])
        }
    }

    func setOnboardingInput(_ input: OnboardingInput) {
        guard input != onboardingInput else { return }
        let wasVisible = onboardingVisible
        onboardingInput = input
        cancel()
        if !wasVisible {
            pronunciation.cancel()
            buttonHeld = false
            recordingCue(nil)
        }
        if input == .closed {
            resetPractice()
            practiceSpeech = nil
            updateNanoAvailability()
            Task { await checkModel(download: false) }
        }
    }

    func setPracticeSpeech(_ prepared: PreparedSpeech?) { practiceSpeech = prepared }

    func resetPractice() {
        if practiceSession { cancel() }
        practiceResult = nil
        status = L10n.text("dictation.holdShortcut", shortcut.localizedLabel)
        error = false
    }

    func saveFirstRunLanguage(_ language: OnboardingLanguage) {
        preferences.set(language.rawValue, forKey: "locale")
        preferences.set(false, forKey: "useNano")
        locale = language.rawValue
        useNano = false
    }

    func holdButton(_ down: Bool) {
        guard !onboardingVisible else { return }
        guard down != buttonHeld else { return }
        buttonHeld = down
        PipelineDiagnostics.shared.record(down ? "BUTTON_DOWN" : "BUTTON_UP")
        if CommandLine.arguments.contains("--button-check") {
            do {
                if down {
                    let captured = try InsertionTarget()
                    guard captured.pid == ProcessInfo.processInfo.processIdentifier,
                          AX.get(captured.element, kAXIdentifierAttribute) as? String == "OptionTalkDedicatedTestField" else { captured.stopObserving(); throw TalkError(L10n.text("testField.notDedicated")) }
                    diagnosticButtonTarget = captured
                    status = L10n.text("testField.buttonDown")
                } else {
                    guard let captured = diagnosticButtonTarget, captured.validate() else { throw TalkError(L10n.text("testField.buttonMoved")) }
                    captured.stopObserving(); diagnosticButtonTarget = nil
                    status = L10n.text("testField.buttonPassed")
                    PipelineDiagnostics.shared.record("BUTTON_TARGET_CHECK_PASS")
                }
                error = false
            } catch { diagnosticButtonTarget?.stopObserving(); diagnosticButtonTarget = nil; status = error.localizedDescription; self.error = true; PipelineDiagnostics.shared.record("BUTTON_TARGET_CHECK_FAILED") }
            return
        }
        if !down { pendingPress = nil }
        if down { begin(fromButton: true) } else if buttonSession { release() }
    }
    private func begin(fromButton: Bool = false) {
        guard !shuttingDown, !pronunciation.isActive, dictionaryIsKey?() != true else { return }
        let practiceLanguage: OnboardingLanguage?
        switch onboardingInput {
        case .paused: return
        case .practice(let language):
            guard !fromButton, !busy else { return }
            practiceLanguage = language
        case .closed: practiceLanguage = nil
        }
        PipelineDiagnostics.shared.record("SESSION_BEGIN", fields: ["trigger": fromButton ? "button" : "global", "side": shortcut.rawValue])
        trace(L10n.text("keys.pressed", shortcut.localizedLabel))
        if case .processing = machine.phase {
            pendingPress = (fromButton, appleGeneration)
            PipelineDiagnostics.shared.record("PENDING_FINALIZATION_PRESS")
            return
        }
        guard !busy else { trace(L10n.text("dictation.ignoredRepeat")); PipelineDiagnostics.shared.record("BLOCKED_BUSY"); return }
        guard practiceLanguage != nil || !preparingModel || activeNano != nil || appleModelReady else { pendingPress = (fromButton, appleGeneration); status = L10n.text("models.stillLoading"); error = true; trace(status); PipelineDiagnostics.shared.record("BLOCKED_MODEL_LOADING"); return }
        let speech: DictationSpeech
        if let sessionFixture {
            speech = sessionFixture.makeSpeech()
        } else {
            refreshPermissions()
            if practiceLanguage != nil {
                guard permissions.ready else {
                    status = L10n.text("dictation.permissionsChanged"); error = true
                    return
                }
                speech = SpeechSession()
            } else {
                guard microphone && (fromButton || inputMonitoring) else {
                    let missing = [(!microphone, L10n.text("permissions.microphone")), (!fromButton && !inputMonitoring, L10n.text("permissions.inputMonitoring"))].compactMap { $0.0 ? $0.1 : nil }
                    status = L10n.text("permissions.missing", missing.joined(separator: " · ")); error = true; trace(status); PipelineDiagnostics.shared.record("BLOCKED_PERMISSION")
                    openSettings?(.permissions)
                    return
                }
                guard modelReady else {
                    status = L10n.text("models.prepareInSettings"); error = true; trace(status)
                    openSettings?(.models)
                    return
                }
                speech = makeDictationSpeech()
            }
        }
        practiceSession = practiceLanguage != nil
        guard let id = machine.begin() else { return }
        buttonSession = fromButton
        if practiceSession { practiceResult = nil } else { finalTranscript = nil }
        preview = ""; error = false; status = L10n.text("dictation.preparingMic")
        self.speech = speech
        timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel(L10n.text("dictation.preparationTimeout")) } }
        work = Task { [self] in
            do {
                guard machine.id == id, !Task.isCancelled else { speech.cancel(); return }
                let preloaded = practiceLanguage == nil ? preloadedSpeech : practiceSpeech
                if practiceLanguage != nil { practiceSpeech = nil }
                else if speech is SpeechSession { preloadedSpeech = nil }
                try await speech.start(locale: practiceLanguage?.rawValue ?? locale, preloaded: preloaded, onFailure: { [weak self] message in
                    guard self?.machine.id == id else { return }; self?.fail(message, id: id)
                }) { [weak self] partial in
                    guard let self, machine.phase == .recording(id) || machine.phase == .preparing(id) else { return }
                    preview = partial
                }
                switch machine.completePreparation(id, keyHeld: buttonSession ? buttonHeld : keys.held) {
                case .stale: speech.cancel(); return // A previous cancellation owns its displayed reason.
                case .keyReleased: fail(L10n.text("dictation.keyReleasedPreparing", shortcut.localizedLabel), id: id); return
                case .ready: break
                }
                timeout?.cancel(); trace(L10n.text("dictation.micStarted"))
                PipelineDiagnostics.shared.record("SESSION_RECORDING")
                status = L10n.text(practiceLanguage == nil ? "dictation.listening" : "onboarding.practice.listening")
                if sessionFixture == nil { startMeter() }
                timeout = Task { try? await Task.sleep(nanoseconds: 120_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel(L10n.text("dictation.recordingLimit")) } }
            } catch { if machine.id == id { fail(error.localizedDescription, id: id) } }
        }
    }
    private func release(captureTarget: Bool = true) {
        pendingPress = nil
        PipelineDiagnostics.shared.record("SESSION_RELEASE")
        trace(L10n.text("keys.released", shortcut.localizedLabel))
        let wasPreparing: Bool
        if case .preparing = machine.phase { wasPreparing = true } else { wasPreparing = false }
        if wasPreparing {
            PipelineDiagnostics.shared.record("RELEASE_BEFORE_AUDIO_READY")
            _ = machine.release()
            cancelResources()
            status = L10n.text("dictation.releasedEarly"); error = true; trace(status)
            return
        }
        guard recording, let speech else { return }
        speech.endInput()
        guard let id = machine.release() else { return }
        if practiceSession {
            finishPractice(speech, id: id)
            return
        }
        let releasedBundleID = sessionFixture == nil ? NSWorkspace.shared.frontmostApplication?.bundleIdentifier : "local.blaaa.fixture"
        let clipboard = sessionFixture == nil ? NSPasteboard.general : sessionFixture?.clipboard
        let clipboardChange = clipboard?.changeCount
        // The trigger release chooses the only candidate destination, before speech finalization suspends.
        var captureFailure: Error?
        if captureTarget {
            do {
                if let capture = sessionFixture?.captureTarget {
                    target = try capture()
                } else {
                    target = try InsertionTarget(expectedPID: sessionFixture?.pid)
                }
                PipelineDiagnostics.shared.record("RELEASE_TARGET_CAPTURED")
            } catch {
                captureFailure = error
                PipelineDiagnostics.shared.record("RELEASE_TARGET_CAPTURE_FAILED")
            }
        } else {
            captureFailure = TalkError(L10n.text("dictation.releaseTarget"))
        }
        let request = InsertionRequest(bundleID: target?.targetBundleID ?? releasedBundleID)
        request.captured(target != nil)
        let isCurrent = { [weak self] in self?.machine.id == id && !Task.isCancelled }
        let allowsRecovery = sessionFixture?.allowsClipboardRecovery ?? AX.allowsDictationClipboardRecovery
        let recovery: ClipboardPaste.Recovery?
        if let clipboard, let clipboardChange {
            let safeAtRelease = !(captureFailure is ProtectedInsertion) && allowsRecovery()
            recovery = .init(board: clipboard, fallback: .init(changeAtRelease: clipboardChange) {
                safeAtRelease && isCurrent() && allowsRecovery()
            }, request: request)
        } else {
            recovery = nil
        }
        beginFinalization(id)
        work = Task {
            do {
                let final = try await speech.finish()
                guard isCurrent() else { return }
                guard !final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    fail(L10n.text("dictation.noSpeech"), id: id)
                    return
                }
                let transcript = publishFinalTranscript(final)
                transcriptRequest = request
                guard isCurrent() else { return }
                guard !transcript.corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    fail(L10n.text("dictation.noSpeech"), id: id)
                    return
                }
                var result: DictationDelivery
                if let target {
                    self.target = nil
                    defer { target.stopObserving() }
                    timeout?.cancel()
                    result = await target.insert(transcript.corrected, allowPaste: sessionFixture?.allowPaste ?? allowPaste,
                                                 recovery: recovery, forceSelectedTextForFixture: false)
                    PipelineDiagnostics.shared.record("INSERT_REQUEST_COMPLETED")
                } else if captureFailure is ProtectedInsertion {
                    result = .protected
                } else {
                    result = .notDelivered(captureFailure?.localizedDescription ?? L10n.text("dictation.noTarget"))
                }
                guard isCurrent() else { request.ended(.stale); return }
                switch result {
                case .inserted: request.ended(.verified)
                case .unconfirmed: request.ended(.unconfirmed)
                case .notDelivered, .fallbackCopied: request.ended(.notDelivered)
                case .protected: request.ended(.protected)
                }
                let copyOutcome: ClipboardPaste.CopyOutcome?
                switch result {
                case .notDelivered, .unconfirmed:
                    copyOutcome = recovery?.copyResult(transcript.corrected) ?? .skipped
                default: copyOutcome = nil
                }
                if recovery == nil, let copyOutcome { request.recovery(copyOutcome) }
                if case .fallbackCopied = result, copyOutcome == nil { request.recovery(.ready) }
                clipboardRestoreAvailable = ClipboardPaste.hasPendingRestore
                if case .notDelivered = result, copyOutcome == .ready { result = .fallbackCopied }
                let message: String
                switch result {
                case .inserted(let details):
                    message = clipboardRestoreAvailable ? L10n.text("recovery.restoreFailed") : details
                case .unconfirmed:
                    message = L10n.text(copyOutcome == .ready ? "recovery.unconfirmedReady" :
                        copyOutcome == .restoreFailed ? "recovery.restoreFailed" :
                        copyOutcome == .failed ? "recovery.failed" : "recovery.skipped")
                case .fallbackCopied:
                    PipelineDiagnostics.shared.record("FINAL_COPIED_TO_CLIPBOARD")
                    message = Self.clipboardRecoveryStatus
                case .notDelivered(let failure):
                    let copyMessage = L10n.text(copyOutcome == .restoreFailed ? "recovery.restoreFailed" : copyOutcome == .failed ? "recovery.failed" : "recovery.skipped")
                    fail(failure + " " + copyMessage, id: id)
                    return
                case .protected:
                    fail(ProtectedInsertion().localizedDescription, id: id)
                    return
                }
                _ = machine.finish(id); cancelResources(); status = message; error = clipboardRestoreAvailable || (copyOutcome != nil && copyOutcome != .ready)
                if case .fallbackCopied = result { clipboardRecovered.send() }
                // An issued write can still arrive: keep recovery available without urging a duplicate paste.
            } catch { if machine.id == id { fail(error.localizedDescription, id: id) } }
        }
    }
    private func beginFinalization(_ id: UUID) {
        stopMeter(); preview = ""; status = L10n.text("dictation.finalizing"); timeout?.cancel()
        timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel(L10n.text("dictation.processingTimeout")) } }
    }

    private func finishPractice(_ speech: DictationSpeech, id: UUID) {
        beginFinalization(id)
        work = Task {
            guard !Task.isCancelled, machine.id == id else { return }
            do {
                let result = try await speech.finish().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !Task.isCancelled, machine.id == id else { return }
                guard !result.isEmpty else { fail(L10n.text("dictation.noSpeech"), id: id); return }
                practiceResult = result
                _ = machine.finish(id)
                cancelResources()
                status = L10n.text("onboarding.result")
                error = false
            } catch { if machine.id == id { fail(error.localizedDescription, id: id) } }
        }
    }
    private func fail(_ message: String, id: UUID) {
        guard machine.id == id else { return }
        PipelineDiagnostics.shared.record("SESSION_FAILED")
        status = message; error = true; trace(message)
        _ = machine.finish(id)
        cancelResources()
    }
    func cancel(_ reason: String = L10n.text("dictation.canceled")) {
        pendingPress = nil
        guard machine.id != nil else { return }
        PipelineDiagnostics.shared.record("SESSION_CANCELLED")
        if practiceSession { practiceResult = nil } else { finalTranscript = nil }
        // Stop microphone capture before the state observer emits stop feedback.
        if recording { speech?.endInput() }
        machine.cancel(); cancelResources(); status = reason; error = true; trace(reason)
    }
    func armSessionFixture() {
        precondition(sessionFixture != nil)
        configureKeyActions()
    }
    @discardableResult func publishFinalTranscript(_ raw: String) -> FinalTranscript {
        let transcript = dictionary.index.apply(to: raw)
        finalTranscript = transcript
        return transcript
    }

    func startPronunciation() {
        guard !onboardingVisible else { return }
        pronunciation.start(locale: locale) {
            guard !busy else { throw TalkError(L10n.text("dictionary.waitForDictation")) }
            guard let activeNano else { throw TalkError(L10n.text("dictionary.nanoRequired")) }
            recordingCue(nil)
            return NanoSpeechSession(runtime: activeNano, previewsEnabled: false, recognitionLanguage: nanoRecognitionLanguage)
        }
    }
    private func startMeter() {
        refreshInputLevel()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshInputLevel() }
        }
        meterTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func stopMeter() {
        meterTimer?.invalidate(); meterTimer = nil
        if inputLevel != 0 { inputLevel = 0 }
        inputBands = .zero
    }
    private func cancelResources() {
        work?.cancel(); work = nil; timeout?.cancel(); timeout = nil
        speech?.cancel(); speech = nil; target?.stopObserving(); target = nil
        stopMeter(); preview = ""
        buttonSession = false
        let wasPractice = practiceSession
        practiceSession = false
        guard !wasPractice, !onboardingVisible else { return }
        Task {
            guard !shuttingDown else { return }
            // A usable runtime can serve a held re-press before an optional refresh.
            if let pending = pendingPress, !busy, !preparingModel, modelReady,
               pending.generation == appleGeneration {
                pendingPress = nil
                if pending.fromButton ? buttonHeld : keys.held { begin(fromButton: pending.fromButton) }
            }
            if !useNano, preloadedSpeech == nil { await checkModel(download: false) }
        }
    }
    func runAudioFixture(_ url: URL) async {
        guard !busy else { return }
        runningAudioFixture = true; defer { runningAudioFixture = false }
        do {
            let fixtureLocale = "ko-KR"
            let cold = CommandLine.arguments.contains("--fixture-cold")
            let preloaded: PreparedSpeech? = cold ? nil : try await PreparedSpeech.make(module: LocalModule.select(fixtureLocale), preload: true)
            for index in 1...2 {
                let initial = index == 1 ? preloaded : nil
                let session = SpeechSession()
                let limit = Task { try? await Task.sleep(nanoseconds: 20_000_000_000); if !Task.isCancelled { session.cancel() } }
                defer { limit.cancel() }
                do {
                    let result = try await session.runFixture(locale: fixtureLocale, preloaded: initial, url: url, firstInputDelay: index == 1 ? .milliseconds(250) : .zero)
                    guard !result.isEmpty, result.contains("안녕") || result.contains("테스트") else { throw TalkError(L10n.text("fixture.phraseMissing")) }
                    PipelineDiagnostics.shared.record("FIXTURE_PASS", fields: ["session": String(index), "characters": String(result.count), "preloaded": String(initial != nil)])
                } catch { session.cancel(); throw error }
            }
            for quickRelease in [false, true] {
                let emptySession = SpeechSession()
                defer { emptySession.cancel() }
                try await emptySession.checkEmptyInput(locale: fixtureLocale, quickRelease: quickRelease)
            }
            status = L10n.text("fixture.speechPassed"); error = false
        } catch { status = L10n.text("fixture.speechFailed", error.localizedDescription); self.error = true; PipelineDiagnostics.shared.record("FIXTURE_FAILED") }
        trace(status)
    }
    @Published private(set) var clipboardRestoreAvailable = false
    private var transcriptRequest: InsertionRequest?
    func copyFinalTranscript() {
        guard !busy, let finalTranscript else { return }
        let board = sessionFixture?.clipboard ?? NSPasteboard.general
        let permitsCopy = sessionFixture?.allowsClipboardRecovery ?? { !IsSecureEventInputEnabled() }
        let result = ClipboardPaste.copyResult(finalTranscript.corrected, on: board,
            fallback: .init(changeAtRelease: board.changeCount) { [weak self] in
                self?.busy == false && self?.finalTranscript?.id == finalTranscript.id && permitsCopy()
            })
        transcriptRequest?.recovery(result)
        status = L10n.text(result == .ready ? "recovery.explicitReady" : result == .restoreFailed ? "recovery.restoreFailed" : result == .failed ? "recovery.failed" : "recovery.skipped")
        error = result != .ready
        clipboardRestoreAvailable = ClipboardPaste.hasPendingRestore
    }
    func restoreClipboard() {
        let result = ClipboardPaste.restorePending()
        status = L10n.text(result == .ready ? "recovery.restored" : result == .skipped ? "recovery.skipped" : "recovery.restoreFailed")
        error = result != .ready
        clipboardRestoreAvailable = ClipboardPaste.hasPendingRestore
    }

    func shutdown() {
        shuttingDown = true
        appleGeneration += 1
        nanoGeneration += 1
        preloadedSpeech = nil
        pronunciation.cancel()
        nanoLoad?.cancel()
        nano = nil
        cancel()
        recordingCue(nil)
        keys.stop()
        timer?.invalidate()
    }
}
