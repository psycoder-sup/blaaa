import AppKit
import AVFoundation
import SwiftUI
import OptionTalkCore

@MainActor final class AppModel: ObservableObject {
    @Published var status = "왼쪽 Option을 누른 채 말하세요"
    @Published var shortcut = OptionSide(rawValue: UserDefaults.standard.string(forKey: "optionSide") ?? "left") ?? .left {
        didSet {
            UserDefaults.standard.set(shortcut.rawValue, forKey: "optionSide")
            cancel("단축키 변경으로 취소했습니다."); keys.select(shortcut)
            status = "\(shortcut.label)을 누른 채 말하세요"; error = false
        }
    }
    @Published var keyDiagnostic = "키 이벤트 대기 중"
    @Published var sessionEvents: [String] = []
    @Published var keyReceipt = "실제 Option 이벤트: 아직 수신 없음"
    private var buttonHeld = false
    private var buttonSession = false
    private var diagnosticButtonTarget: InsertionTarget?
    @Published var text = ""
    @Published var busy = false
    @Published var recording = false
    @Published var error = false
    @Published var expanded = false
    @Published var manualLanguage: DictationLanguage {
        didSet {
            guard manualLanguage != oldValue else { return }
            languageDefaults.set(manualLanguage.rawValue, forKey: "locale")
            refreshLanguage()
        }
    }
    @Published var followKeyboard: Bool {
        didSet {
            guard followKeyboard != oldValue else { return }
            languageDefaults.set(followKeyboard, forKey: "followKeyboard")
            refreshLanguage()
        }
    }
    @Published var allowPaste = UserDefaults.standard.bool(forKey: "allowPaste") {
        didSet { UserDefaults.standard.set(allowPaste, forKey: "allowPaste") }
    }
    @Published private var nextLanguage: DictationLanguage
    @Published private var activeLanguage: DictationLanguage?
    @Published private var languageModels: [DictationLanguage: LanguageModelState] = [:]
    @Published private var preparingLanguage: DictationLanguage?
    @Published private var downloadingModel = false
    @Published var microphone = false
    @Published var accessibility = false
    @Published var inputMonitoring = false
    private var machine = SessionMachine()
    private var modelWork: Task<Void, Never>?
    private var speech: DictationSpeech?
    private var target: InsertionTarget?
    private var work: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var timer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var keyboardObserver: NSObjectProtocol?
    private let languageDefaults: UserDefaults
    private let readKeyboard: @MainActor () -> KeyboardInputSource?
    private let prepareSpeech: @MainActor (DictationLanguage, Bool) async -> LanguageModelState
    private let sessionFixture: SessionFixtureConfiguration?
    private let modelBlockedMessage = "설정에서 인식 언어의 모델 상태를 확인해 주세요."
    let keys = GlobalKeys()
    init(
        sessionFixture: SessionFixtureConfiguration? = nil,
        languageDefaults: UserDefaults = .standard,
        readKeyboard: @escaping @MainActor () -> KeyboardInputSource? = { SelectedKeyboardInput.read() },
        prepareSpeech: (@MainActor (DictationLanguage, Bool) async -> LanguageModelState)? = nil
    ) {
        self.sessionFixture = sessionFixture
        self.languageDefaults = languageDefaults
        self.readKeyboard = readKeyboard
        self.prepareSpeech = prepareSpeech ?? { language, download in
            if sessionFixture != nil { return .ready(nil) }
            return await LanguageModel.prepare(language, download: download)
        }
        let manual = languageDefaults.string(forKey: "locale").flatMap(DictationLanguage.init(rawValue:)) ?? .korean
        let follow = languageDefaults.bool(forKey: "followKeyboard")
        manualLanguage = manual
        followKeyboard = follow
        nextLanguage = (follow ? readKeyboard()?.dictationLanguage : nil) ?? manual
    }

    private var displayedLanguage: DictationLanguage { activeLanguage ?? nextLanguage }
    var preparingModel: Bool { preparingLanguage == displayedLanguage || languageModels[displayedLanguage] == nil }
    var modelReady: Bool {
        if case .ready = languageModels[displayedLanguage] { return true }
        return false
    }
    var canPrepareModel: Bool {
        guard !busy, modelWork == nil else { return false }
        switch languageModels[nextLanguage] {
        case .needsDownload, .failed: return true
        default: return false
        }
    }
    var modelStatus: String {
        let language = displayedLanguage
        let detail: String
        if preparingLanguage == language {
            detail = downloadingModel ? "Apple 모델 다운로드 준비 중…" : "온디바이스 모델 확인 중…"
        } else {
            switch languageModels[language] {
            case nil: detail = "온디바이스 모델 확인 대기 중…"
            case .needsDownload: detail = "모델 설치 필요 · ‘모델 준비’를 눌러 주세요."
            case .unsupported: detail = "이 기기에서 온디바이스 모델을 지원하지 않습니다."
            case .failed(let message): detail = "모델 준비 실패 · \(message)"
            case .ready(let prepared): detail = prepared.map { "\($0.name) · 준비 완료" } ?? "온디바이스 모델 준비 완료"
            }
        }
        return "\(language.label) · \(detail)"
    }
    var showTestField: (() -> Void)?
    var accessibilityLabel: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return PermissionState.accessibilityLabel(major: version.majorVersion, minor: version.minorVersion)
    }
    var permissions: PermissionState { PermissionState(microphone: microphone, accessibility: accessibility, inputMonitoring: inputMonitoring) }
    var permissionDiagnostic: String {
        "AXIsProcessTrusted(): \(accessibility)\n마이크: \(microphone) · 입력 모니터링: \(inputMonitoring)\n이벤트 탭: \(keys.connected ? "연결됨" : "연결 안 됨") · \(shortcut.label)\n\(keyDiagnostic)\n로그: \(PipelineDiagnostics.shared.url.path)\nPID: \(ProcessInfo.processInfo.processIdentifier)\n실행 앱: \(Bundle.main.bundleURL.path)"
    }
    private func trace(_ event: String) {
        sessionEvents.append(Date().formatted(date: .omitted, time: .standard) + " " + event)
        if sessionEvents.count > 6 { sessionEvents.removeFirst(sessionEvents.count - 6) }
    }
    func checkShortcut() {
        guard !busy else { return }
        let result = keys.selfCheck(); keys.select(shortcut)
        trace(result); status = result; error = !result.contains("통과")
    }
    func reportDedicatedCheck(_ report: String, passed: Bool) {
        trace(report); status = report; error = !passed
    }

    func launch() {
        PipelineDiagnostics.shared.record("APP_START", fields: ["shortcut": shortcut.rawValue])
        keys.onDiagnostic = { [weak self] event in self?.keyDiagnostic = event }
        keys.onLiveOption = { [weak self] count, code in
            guard let self else { return }
            let label = code == 58 ? "왼쪽" : "오른쪽"
            self.keyReceipt = "실제 \(label) Option 수신 \(count)회 · " + Date().formatted(date: .omitted, time: .standard)
            if code != self.shortcut.keyCode && !self.busy {
                self.status = "현재 \(self.shortcut.label)이 선택됐습니다. 받은 \(label) 키는 녹음을 시작하지 않습니다."
            }
        }
        keys.onPointerRelease = { [weak self] in if self?.buttonHeld == true { self?.holdButton(false) } }
        keys.select(shortcut)
        status = "\(shortcut.label)을 누른 채 말하세요"
        refreshPermissions()
        configureKeyActions()
        if !keys.start() { status = "키 감시 연결 실패 · 입력 모니터링 권한을 확인해 주세요."; error = true }
        timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshPermissions(); self.keys.reconcile()
                switch self.machine.phase {
                case .preparing, .recording:
                    if !self.microphone || (!self.buttonSession && !self.inputMonitoring) { self.cancel("권한 변경으로 취소했습니다.") }
                case .processing:
                    _ = self.target?.validate()
                case .idle: break
                }
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.target?.invalidate() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.cancel("잠자기로 취소했습니다.") }
        }
        keyboardObserver = DistributedNotificationCenter.default().addObserver(
            forName: SelectedKeyboardInput.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.followKeyboard else { return }
                self.refreshLanguage()
            }
        }
        refreshLanguage()
    }
    private func configureKeyActions() {
        keys.onHold = { [weak self] down in
            guard let self, !self.buttonSession else { return }
            if down { self.begin() } else { self.release() }
        }
        keys.onMissedRelease = { [weak self] in
            guard let self, !self.buttonSession else { return }
            // Polling finds the release late, when the release-time caret may already be gone.
            self.release(captureTarget: false)
        }
        keys.onInterruption = { [weak self] reason in self?.cancel(reason) }
        keys.onEditorInteraction = { [weak self] in self?.target?.invalidate() }
    }
    func refreshPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let ax = AXIsProcessTrusted()
        let input = CGPreflightListenEventAccess()
        if microphone != mic || accessibility != ax || inputMonitoring != input {
            PipelineDiagnostics.shared.record("PERMISSIONS", fields: ["microphone": String(mic), "ax": String(ax), "input": String(input)])
        }
        if microphone != mic { microphone = mic }
        if accessibility != ax { accessibility = ax }
        if inputMonitoring != input {
            inputMonitoring = input
            if input { _ = keys.start() }
        }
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
        cancel("키 감시 다시 연결로 취소했습니다.")
        refreshPermissions(); keys.stop()
        let connected = keys.start()
        let missing = permissions.missing(accessibilityLabel: accessibilityLabel)
        status = !missing.isEmpty ? "필요한 권한: \(missing.joined(separator: " · "))" : connected ? "권한·키 감시 준비 완료 · \(shortcut.label)을 누르세요" : "키 감시 연결 실패 · 앱을 다시 실행해 주세요."
        error = !missing.isEmpty || !connected
    }
    private func resolveLanguage() -> DictationLanguage {
        (followKeyboard ? readKeyboard()?.dictationLanguage : nil) ?? manualLanguage
    }

    func refreshLanguage() {
        let language = resolveLanguage()
        if nextLanguage != language { nextLanguage = language }
        if modelReady && status == modelBlockedMessage {
            status = "\(shortcut.label)을 누른 채 말하세요"
            error = false
        }
        prepareNextLanguage()
    }

    private func prepareNextLanguage() {
        guard !busy, modelWork == nil, languageModels[nextLanguage] == nil else { return }
        startModelPreparation(for: nextLanguage, download: false)
    }

    func prepareModel() {
        let requested = nextLanguage
        guard !busy, modelWork == nil else { return }
        // A click authorizes only the language shown in the panel.
        guard requested == resolveLanguage() else { refreshLanguage(); return }
        guard canPrepareModel else { return }
        startModelPreparation(for: requested, download: true)
    }

    private func startModelPreparation(for language: DictationLanguage, download: Bool) {
        preparingLanguage = language
        downloadingModel = download
        modelWork = Task { [weak self, prepareSpeech] in
            guard !Task.isCancelled else { return }
            let result = await prepareSpeech(language, download)
            guard let self, !Task.isCancelled else { return }
            self.languageModels[language] = result
            self.modelWork = nil
            self.preparingLanguage = nil
            self.downloadingModel = false
            self.refreshLanguage()
        }
    }

    func checkModel() async {
        refreshLanguage()
        while let modelWork { await modelWork.value }
    }
    func holdButton(_ down: Bool) {
        guard down != buttonHeld else { return }
        buttonHeld = down
        PipelineDiagnostics.shared.record(down ? "BUTTON_DOWN" : "BUTTON_UP")
        if CommandLine.arguments.contains("--button-check") {
            do {
                if down {
                    let captured = try InsertionTarget()
                    guard captured.pid == ProcessInfo.processInfo.processIdentifier,
                          AX.get(captured.element, kAXIdentifierAttribute) as? String == "OptionTalkDedicatedTestField" else { captured.stopObserving(); throw TalkError("전용 필드가 아니므로 버튼 검사를 중단했습니다.") }
                    diagnosticButtonTarget = captured
                    status = "버튼 누름 수신 · 전용 입력 커서 유지 확인 (녹음 없음)"
                } else {
                    guard let captured = diagnosticButtonTarget, captured.validate() else { throw TalkError("버튼 해제 시 전용 커서가 바뀌었습니다.") }
                    captured.stopObserving(); diagnosticButtonTarget = nil
                    status = "누름·해제 버튼 및 대상 유지 검사 통과 · 녹음 없음"
                    PipelineDiagnostics.shared.record("BUTTON_TARGET_CHECK_PASS")
                }
                error = false
            } catch { diagnosticButtonTarget?.stopObserving(); diagnosticButtonTarget = nil; status = error.localizedDescription; self.error = true; PipelineDiagnostics.shared.record("BUTTON_TARGET_CHECK_FAILED") }
            return
        }
        if down { begin(fromButton: true) } else if buttonSession { release() }
    }
    private func begin(fromButton: Bool = false) {
        PipelineDiagnostics.shared.record("SESSION_BEGIN", fields: ["trigger": fromButton ? "button" : "global", "side": shortcut.rawValue])
        trace("\(shortcut.label) 누름")
        guard !busy else { trace("기존 세션 처리 중 · 반복 누름 무시"); PipelineDiagnostics.shared.record("BLOCKED_BUSY"); return }
        // Read at press time even if the distributed notification is still queued.
        refreshLanguage()
        let language = nextLanguage
        guard case .ready(let preloaded) = languageModels[language] else {
            status = modelBlockedMessage
            error = true
            expanded = true
            PipelineDiagnostics.shared.record("BLOCKED_MODEL_NOT_READY", fields: ["locale": language.rawValue])
            return
        }
        let speech: DictationSpeech
        if let sessionFixture {
            speech = sessionFixture.speech
        } else {
            refreshPermissions()
            guard microphone && (fromButton || inputMonitoring) else {
                let missing = [(!microphone, "마이크"), (!fromButton && !inputMonitoring, "입력 모니터링")].compactMap { $0.0 ? $0.1 : nil }
                status = "필요한 권한: \(missing.joined(separator: " · "))"; error = true; expanded = true; trace(status); PipelineDiagnostics.shared.record("BLOCKED_PERMISSION"); return
            }
            speech = SpeechSession()
        }
        guard let id = machine.begin() else { return }
        buttonSession = fromButton
        activeLanguage = language
        languageModels[language] = .ready(nil)
        text = ""; error = false; busy = true; status = "마이크 준비 중…"
        self.speech = speech
        timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("마이크 준비 시간이 초과됐습니다. 오디오 장치·모델을 확인해 주세요.") } }
        work = Task { [self] in
            do {
                guard machine.id == id, !Task.isCancelled else { speech.cancel(); return }
                try await speech.start(locale: language.rawValue, preloaded: preloaded, onFailure: { [weak self] message in
                    guard self?.machine.id == id else { return }; self?.fail(message, id: id)
                }) { [weak self] partial in
                    guard self?.machine.id == id else { return }; self?.text = partial
                }
                switch machine.completePreparation(id, keyHeld: buttonSession ? buttonHeld : keys.held) {
                case .stale: speech.cancel(); return // A previous cancellation owns its displayed reason.
                case .keyReleased: fail("마이크 준비 중 \(shortcut.label)이 해제됐습니다. 다시 길게 눌러 주세요.", id: id); return
                case .ready: break
                }
                timeout?.cancel(); trace("마이크 시작 완료 · 녹음 중")
                PipelineDiagnostics.shared.record("SESSION_RECORDING")
                recording = true; status = "듣고 있어요 · 놓는 시점의 커서에 입력 · Esc 취소"
                timeout = Task { try? await Task.sleep(nanoseconds: 120_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("2분 제한으로 취소했습니다.") } }
            } catch {
                guard machine.id == id else { return }
                if error is SpeechAssetsMissing { languageModels[language] = .needsDownload }
                if error is UnsupportedSpeechLocale { languageModels[language] = .unsupported }
                if !modelReady { expanded = true }
                fail(error.localizedDescription, id: id)
            }
        }
    }
    private func release(captureTarget: Bool = true) {
        PipelineDiagnostics.shared.record("SESSION_RELEASE")
        trace("\(shortcut.label) 해제")
        let wasPreparing: Bool
        if case .preparing = machine.phase { wasPreparing = true } else { wasPreparing = false }
        guard let id = machine.release(), let speech else {
            if wasPreparing {
                PipelineDiagnostics.shared.record("RELEASE_BEFORE_AUDIO_READY")
                cancelResources(); status = "마이크 준비 중 놓아 취소했습니다. ‘듣고 있어요’까지 길게 눌러 주세요."; error = true; trace(status)
            }
            return
        }
        speech.endInput()
        // The trigger release chooses the only candidate destination, before speech finalization suspends.
        var captureFailure: String?
        if captureTarget {
            do {
                target = try InsertionTarget(expectedPID: sessionFixture?.pid)
                PipelineDiagnostics.shared.record("RELEASE_TARGET_CAPTURED")
            } catch {
                captureFailure = error.localizedDescription
                PipelineDiagnostics.shared.record("RELEASE_TARGET_CAPTURE_FAILED")
            }
        } else {
            captureFailure = "키를 놓은 시점의 입력 대상을 확인하지 못했습니다."
        }
        recording = false; status = "최종 문장 정리 중…"; timeout?.cancel()
        timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("처리 시간이 초과되어 취소했습니다.") } }
        work = Task {
            do {
                let final = try await speech.finish()
                guard machine.id == id else { return }
                text = final
                guard !final.isEmpty else { fail("인식된 음성이 없습니다.", id: id); return }
                guard let target else {
                    fail("\(captureFailure ?? "입력 대상을 확인하지 못했습니다.") 패널에서 텍스트를 복사해 주세요.", id: id)
                    return
                }
                self.target = nil
                defer { target.stopObserving() }
                timeout?.cancel()
                let result = try await target.insert(final, allowPaste: sessionFixture?.allowPaste ?? allowPaste)
                PipelineDiagnostics.shared.record("INSERT_REQUEST_COMPLETED")
                guard machine.id == id else { return }
                _ = machine.finish(id); cancelResources(); status = result; error = false
            } catch { if machine.id == id { fail(error.localizedDescription, id: id) } }
        }
    }
    private func fail(_ message: String, id: UUID) { guard machine.finish(id) else { return }; PipelineDiagnostics.shared.record("SESSION_FAILED"); cancelResources(); status = message; error = true; trace(message) }
    func cancel(_ reason: String = "취소했습니다.") {
        guard machine.id != nil else { return }
        PipelineDiagnostics.shared.record("SESSION_CANCELLED")
        text = ""
        machine.cancel(); cancelResources(); status = reason; error = true; trace(reason)
    }
    func armSessionFixture() async {
        precondition(sessionFixture != nil)
        configureKeyActions()
        await checkModel()
    }
    private func cancelResources() {
        work?.cancel(); work = nil; timeout?.cancel(); timeout = nil
        speech?.cancel(); speech = nil; target?.stopObserving(); target = nil
        busy = false; recording = false
        buttonSession = false
        activeLanguage = nil
        refreshLanguage()
    }
    func runAudioFixture(_ url: URL) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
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
                    guard !result.isEmpty, result.contains("안녕") || result.contains("테스트") else { throw TalkError("기준 문구가 인식되지 않았습니다.") }
                    PipelineDiagnostics.shared.record("FIXTURE_PASS", fields: ["session": String(index), "characters": String(result.count), "preloaded": String(initial != nil)])
                } catch { session.cancel(); throw error }
            }
            for quickRelease in [false, true] {
                let emptySession = SpeechSession()
                defer { emptySession.cancel() }
                try await emptySession.checkEmptyInput(locale: fixtureLocale, quickRelease: quickRelease)
            }
            status = "실제 음성 파일 경로 2회 통과 · 마이크 사용 없음"; error = false
        } catch { status = "음성 파일 검사 실패: \(error.localizedDescription)"; self.error = true; PipelineDiagnostics.shared.record("FIXTURE_FAILED") }
        trace(status)
    }
    func shutdown() {
        cancel(); keys.stop(); timer?.invalidate()
        modelWork?.cancel()
        modelWork = nil
        if let keyboardObserver { DistributedNotificationCenter.default().removeObserver(keyboardObserver) }
    }
}
