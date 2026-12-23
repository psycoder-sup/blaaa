import AppKit
import AVFoundation
import Combine
import Speech
import SwiftUI
import OptionTalkCore

@MainActor final class AppModel: ObservableObject {
    static let clipboardRecoveryStatus = "클립보드에 복사했습니다. ⌘V로 붙여넣으세요."
    let clipboardRecovered = PassthroughSubject<Void, Never>()
    @Published var status = "왼쪽 Option을 누른 채 말하세요"
    private let preferences: UserDefaults
    @Published var shortcut: OptionSide {
        didSet {
            preferences.set(shortcut.rawValue, forKey: "optionSide")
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
    @Published private(set) var preview = ""
    @Published private(set) var finalTranscript: FinalTranscript?
    var text: String { finalTranscript?.corrected ?? "" }
    @Published private(set) var machine = SessionMachine() {
        didSet {
            guard oldValue.phase != machine.phase else { return }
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
            cancel("언어 변경으로 취소했습니다.")
            appleModelReady = false
            preloadedSpeech = nil
            modelStatus = "선택한 언어의 모델을 확인하는 중…"
            Task { await checkModel(download: false) }
        }
    }
    @Published var allowPaste: Bool {
        didSet { preferences.set(allowPaste, forKey: "allowPaste") }
    }
    @Published var useNano: Bool {
        didSet {
            guard useNano != oldValue else { return }
            saveNanoPreference(useNano)
            updateNanoAvailability()
        }
    }
    @Published private(set) var nanoStatus = ""
    @Published private(set) var nano: NanoSpeechRuntime?
    private let saveNanoPreference: (Bool) -> Void
    private let loadNano: () async throws -> NanoSpeechRuntime?
    private var nanoLoad: Task<Void, Never>?
    @Published var modelStatus = "온디바이스 모델 확인 중…"
    @Published private(set) var appleModelReady = false
    private var activeNano: NanoSpeechRuntime? { useNano ? nano : nil }
    var modelReady: Bool { activeNano != nil || appleModelReady }

    func makeDictationSpeech() -> DictationSpeech {
        if let activeNano { return NanoSpeechSession(runtime: activeNano) }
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
    var openDictionary: ((DictionaryRoute) -> Void)?
    let keys = GlobalKeys()
    init(
        sessionFixture: SessionFixtureConfiguration? = nil,
        dictionaryURL: URL? = nil,
        preferences: UserDefaults = .standard,
        useNano: Bool? = nil,
        saveNanoPreference: ((Bool) -> Void)? = nil,
        loadNano: @escaping () async throws -> NanoSpeechRuntime? = { try await NanoSpeechRuntime.loadInstalled() },
        recordingCue: ((RecordingCue?) -> Void)? = nil
    ) {
        self.sessionFixture = sessionFixture
        self.preferences = preferences
        dictionary = DictionaryStore(url: dictionaryURL)
        shortcut = OptionSide(rawValue: preferences.string(forKey: "optionSide") ?? "left") ?? .left
        locale = preferences.string(forKey: "locale") ?? "ko-KR"
        allowPaste = preferences.bool(forKey: "allowPaste")
        let nanoEnabled = useNano ?? (preferences.object(forKey: "useNano") as? Bool) ?? true
        self.useNano = nanoEnabled
        self.saveNanoPreference = saveNanoPreference ?? { preferences.set($0, forKey: "useNano") }
        self.loadNano = loadNano
        self.recordingCue = recordingCue ?? (sessionFixture == nil ? RecordingCuePlayer().update : { _ in })
        nanoStatus = nanoEnabled ? "Cohere Nano · 모델 확인 중…" : "Cohere Nano · 꺼짐"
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
                if self.pronunciation.state == .recording, !self.microphone { self.pronunciation.cancel() }
                switch self.machine.phase {
                case .preparing, .recording:
                    if !self.microphone || (!self.buttonSession && !self.inputMonitoring) { self.cancel("권한 변경으로 취소했습니다.") }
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
                self?.cancel("잠자기로 취소했습니다.")
            }
        }
        Task { await checkModel(download: false) }
        updateNanoAvailability()
    }

    func updateNanoAvailability() {
        guard useNano else {
            nanoLoad?.cancel()
            nano = nil
            nanoStatus = "Cohere Nano · 꺼짐"
            return
        }
        nanoStatus = "Cohere Nano · 미리 불러오는 중…"
        let previous = nanoLoad
        nanoLoad = Task { [weak self, loadNano] in
            // A cancelled Core ML load can still be running. Let it finish before loading again.
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                let loaded = try await loadNano()
                guard !Task.isCancelled, let self else { return }
                nano = loaded
                nanoStatus = loaded == nil ? "Cohere Nano · 모델 파일 없음" : "Cohere Nano · 한국어/English 자동 감지"
                if loaded != nil { PipelineDiagnostics.shared.record("NANO_MODEL_READY") }
            } catch {
                guard !Task.isCancelled, let self else { return }
                nanoStatus = "Cohere Nano · 준비 실패"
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
            guard let self, !self.buttonSession else { return }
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
    func checkModel(download: Bool) async {
        guard !preparingModel, !busy else { return }
        preparingModel = true; defer { preparingModel = false }
        let requested = locale
        var retryLatest = false
        defer { if retryLatest { Task { await checkModel(download: false) } } }
        do {
            let chosen = try await LocalModule.select(requested)
            let state = await AssetInventory.status(forModules: [chosen.module])
            guard requested == locale else { retryLatest = true; return }
            switch state {
            case .unsupported: throw TalkError("이 언어·기기의 온디바이스 모델을 지원하지 않습니다.")
            case .installed: break
            default:
                if !download { modelStatus = "\(chosen.name) · 모델 다운로드 필요"; appleModelReady = false; return }
                modelStatus = "\(chosen.name) · Apple 모델 다운로드 중…"
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [chosen.module]) { try await request.downloadAndInstall() }
            }
            guard requested == locale else { retryLatest = true; return }
            modelStatus = "\(chosen.name) · 미리 불러오는 중…"
            PipelineDiagnostics.shared.record("MODEL_PRELOAD_BEGIN", fields: ["locale": requested])
            let prepared = try await PreparedSpeech.make(module: chosen, preload: true)
            guard requested == locale else { retryLatest = true; return }
            preloadedSpeech = prepared
            appleModelReady = true
            modelStatus = "\(prepared.name) · 준비 완료"
            PipelineDiagnostics.shared.record("MODEL_PRELOAD_READY", fields: ["locale": requested])
        } catch {
            guard requested == locale else { retryLatest = true; return }
            preloadedSpeech = nil
            appleModelReady = false
            modelStatus = "모델 준비 실패 · \(error.localizedDescription)"
            PipelineDiagnostics.shared.record("MODEL_PRELOAD_FAILED", fields: ["locale": requested])
        }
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
        guard !pronunciation.isActive, dictionaryIsKey?() != true else { return }
        PipelineDiagnostics.shared.record("SESSION_BEGIN", fields: ["trigger": fromButton ? "button" : "global", "side": shortcut.rawValue])
        trace("\(shortcut.label) 누름")
        guard !busy else { trace("기존 세션 처리 중 · 반복 누름 무시"); PipelineDiagnostics.shared.record("BLOCKED_BUSY"); return }
        guard !preparingModel || activeNano != nil else { status = "언어 모델 준비 중입니다. 완료 후 다시 눌러 주세요."; error = true; trace(status); PipelineDiagnostics.shared.record("BLOCKED_MODEL_LOADING"); return }
        let speech: DictationSpeech
        if let sessionFixture {
            speech = sessionFixture.makeSpeech()
        } else {
            refreshPermissions()
            guard microphone && (fromButton || inputMonitoring) else {
                let missing = [(!microphone, "마이크"), (!fromButton && !inputMonitoring, "입력 모니터링")].compactMap { $0.0 ? $0.1 : nil }
                status = "필요한 권한: \(missing.joined(separator: " · "))"; error = true; trace(status); PipelineDiagnostics.shared.record("BLOCKED_PERMISSION")
                openSettings?(.permissions)
                return
            }
            guard modelReady else {
                status = "설정에서 언어 모델을 준비해 주세요."; error = true; trace(status)
                openSettings?(.models)
                return
            }
            speech = makeDictationSpeech()
        }
        guard let id = machine.begin() else { return }
        buttonSession = fromButton
        preview = ""; finalTranscript = nil; error = false; status = "마이크 준비 중…"
        self.speech = speech
        timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("마이크 준비 시간이 초과됐습니다. 오디오 장치·모델을 확인해 주세요.") } }
        work = Task { [self] in
            do {
                guard machine.id == id, !Task.isCancelled else { speech.cancel(); return }
                let preloaded = preloadedSpeech
                if speech is SpeechSession { preloadedSpeech = nil }
                try await speech.start(locale: locale, preloaded: preloaded, onFailure: { [weak self] message in
                    guard self?.machine.id == id else { return }; self?.fail(message, id: id)
                }) { [weak self] partial in
                    guard let self, machine.phase == .recording(id) || machine.phase == .preparing(id) else { return }
                    preview = partial
                }
                switch machine.completePreparation(id, keyHeld: buttonSession ? buttonHeld : keys.held) {
                case .stale: speech.cancel(); return // A previous cancellation owns its displayed reason.
                case .keyReleased: fail("마이크 준비 중 \(shortcut.label)이 해제됐습니다. 다시 길게 눌러 주세요.", id: id); return
                case .ready: break
                }
                timeout?.cancel(); trace("마이크 시작 완료 · 녹음 중")
                PipelineDiagnostics.shared.record("SESSION_RECORDING")
                status = "듣고 있어요 · 놓는 시점의 커서에 입력 · Esc 취소"
                if sessionFixture == nil { startMeter() }
                timeout = Task { try? await Task.sleep(nanoseconds: 120_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("2분 제한으로 취소했습니다.") } }
            } catch { if machine.id == id { fail(error.localizedDescription, id: id) } }
        }
    }
    private func release(captureTarget: Bool = true) {
        PipelineDiagnostics.shared.record("SESSION_RELEASE")
        trace("\(shortcut.label) 해제")
        let wasPreparing: Bool
        if case .preparing = machine.phase { wasPreparing = true } else { wasPreparing = false }
        if wasPreparing {
            PipelineDiagnostics.shared.record("RELEASE_BEFORE_AUDIO_READY")
            cancelResources()
            _ = machine.release()
            status = "마이크 준비 중 놓아 취소했습니다. ‘듣고 있어요’까지 길게 눌러 주세요."; error = true; trace(status)
            return
        }
        guard recording, let speech else { return }
        speech.endInput()
        guard let id = machine.release() else { return }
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
            captureFailure = TalkError("키를 놓은 시점의 입력 대상을 확인하지 못했습니다.")
        }
        let isCurrent = { [weak self] in self?.machine.id == id && !Task.isCancelled }
        let allowsRecovery = sessionFixture?.allowsClipboardRecovery ?? AX.allowsDictationClipboardRecovery
        let recovery: ClipboardPaste.Recovery?
        if let clipboard, let clipboardChange {
            let safeAtRelease = !(captureFailure is ProtectedInsertion) && (target != nil || allowsRecovery())
            recovery = .init(board: clipboard, fallback: .init(changeAtRelease: clipboardChange) {
                safeAtRelease && isCurrent() && allowsRecovery()
            })
        } else {
            recovery = nil
        }
        stopMeter(); preview = ""; status = "최종 문장 정리 중…"; timeout?.cancel()
        timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("처리 시간이 초과되어 취소했습니다.") } }
        work = Task {
            do {
                let final = try await speech.finish()
                guard isCurrent() else { return }
                guard !final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    fail("인식된 음성이 없습니다.", id: id)
                    return
                }
                let transcript = publishFinalTranscript(final)
                guard isCurrent() else { return }
                guard !transcript.corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    fail("인식된 음성이 없습니다.", id: id)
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
                    result = .notDelivered(captureFailure?.localizedDescription ?? "입력 대상을 확인하지 못했습니다.")
                }
                guard isCurrent() else { return }
                if case .notDelivered = result, recovery?.copy(transcript.corrected) == true {
                    result = .fallbackCopied
                }
                let message: String
                switch result {
                case .inserted(let details), .unconfirmed(let details):
                    message = details
                case .fallbackCopied:
                    PipelineDiagnostics.shared.record("FINAL_COPIED_TO_CLIPBOARD")
                    message = Self.clipboardRecoveryStatus
                case .notDelivered(let failure):
                    fail(failure + " 설정의 받아쓰기에서 텍스트를 복사해 주세요.", id: id)
                    return
                case .protected:
                    fail(ProtectedInsertion().localizedDescription, id: id)
                    return
                }
                _ = machine.finish(id); cancelResources(); status = message; error = false
                if case .fallbackCopied = result { clipboardRecovered.send() }
            } catch { if machine.id == id { fail(error.localizedDescription, id: id) } }
        }
    }
    private func fail(_ message: String, id: UUID) {
        guard machine.id == id else { return }
        PipelineDiagnostics.shared.record("SESSION_FAILED")
        cancelResources()
        status = message; error = true; trace(message)
        _ = machine.finish(id)
    }
    func cancel(_ reason: String = "취소했습니다.") {
        guard machine.id != nil else { return }
        PipelineDiagnostics.shared.record("SESSION_CANCELLED")
        finalTranscript = nil
        cancelResources(); machine.cancel(); status = reason; error = true; trace(reason)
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
        pronunciation.start(locale: locale) {
            guard !busy else { throw TalkError("받아쓰기가 끝난 뒤 발음을 녹음해 주세요.") }
            guard let activeNano else { throw TalkError("발음을 녹음하려면 설정에서 Cohere Nano를 켜고 모델을 준비해 주세요.") }
            recordingCue(nil)
            return NanoSpeechSession(runtime: activeNano, previewsEnabled: false)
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
        pronunciation.cancel()
        nanoLoad?.cancel()
        nano = nil
        cancel()
        recordingCue(nil)
        keys.stop()
        timer?.invalidate()
    }
}
