import AppKit
import AVFoundation
import Speech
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
    @Published var locale = UserDefaults.standard.string(forKey: "locale") ?? "ko-KR" {
        didSet {
            guard locale != oldValue else { return }
            UserDefaults.standard.set(locale, forKey: "locale")
            cancel("언어 변경으로 취소했습니다.")
            modelReady = false
            preloadedSpeech = nil
            modelStatus = "선택한 언어의 모델을 확인하는 중…"
            Task { await checkModel(download: false) }
        }
    }
    @Published var allowPaste = UserDefaults.standard.bool(forKey: "allowPaste") {
        didSet { UserDefaults.standard.set(allowPaste, forKey: "allowPaste") }
    }
    @Published var modelStatus = "온디바이스 모델 확인 중…"
    @Published private(set) var modelReady = false
    @Published var preparingModel = false
    @Published var microphone = false
    @Published var accessibility = false
    @Published var inputMonitoring = false
    private var machine = SessionMachine()
    private var preloadedSpeech: PreparedSpeech?
    private var speech: SpeechSession?
    private var target: InsertionTarget?
    private var work: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var timer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    let keys = GlobalKeys()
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
        expanded = !UserDefaults.standard.bool(forKey: "onboarded") || !microphone || !accessibility || !inputMonitoring
        keys.onHold = { [weak self] down in
            guard let self, !self.buttonSession else { return }
            if down { self.begin() } else { self.release() }
        }
        keys.onInterruption = { [weak self] reason in
            // The hold button's own mouseDown is expected. Target validation still rejects any cursor change.
            if self?.buttonSession == true && reason == "마우스 입력으로 취소했습니다." { return }
            self?.cancel(reason)
        }
        if !keys.start() { status = "키 감시 연결 실패 · 입력 모니터링 권한을 확인해 주세요."; error = true }
        timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshPermissions(); self.keys.reconcile()
                if self.machine.id != nil {
                    if !self.microphone || !self.accessibility || (!self.buttonSession && !self.inputMonitoring) { self.cancel("권한 변경으로 취소했습니다.") }
                    else if self.target?.validate() == false { self.cancel("앱·필드·커서가 바뀌어 취소했습니다.") }
                }
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if self?.machine.id != nil { self?.cancel("활성 앱이 바뀌어 취소했습니다.") } }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.cancel("잠자기로 취소했습니다.") }
        }
        Task { await checkModel(download: false) }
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
                if !download { modelStatus = "\(chosen.name) · 모델 다운로드 필요"; modelReady = false; return }
                modelStatus = "\(chosen.name) · Apple 모델 다운로드 중…"
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [chosen.module]) { try await request.downloadAndInstall() }
            }
            guard requested == locale else { retryLatest = true; return }
            modelStatus = "\(chosen.name) · 미리 불러오는 중…"
            PipelineDiagnostics.shared.record("MODEL_PRELOAD_BEGIN", fields: ["locale": requested])
            let prepared = try await PreparedSpeech.make(module: chosen, preload: true)
            guard requested == locale else { retryLatest = true; return }
            preloadedSpeech = prepared
            modelReady = true
            modelStatus = "\(prepared.name) · 준비 완료"
            PipelineDiagnostics.shared.record("MODEL_PRELOAD_READY", fields: ["locale": requested])
        } catch {
            guard requested == locale else { retryLatest = true; return }
            preloadedSpeech = nil
            modelReady = false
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
        PipelineDiagnostics.shared.record("SESSION_BEGIN", fields: ["trigger": fromButton ? "button" : "global", "side": shortcut.rawValue])
        trace("\(shortcut.label) 누름")
        guard !preparingModel else { status = "언어 모델 준비 중입니다. 완료 후 다시 눌러 주세요."; error = true; trace(status); PipelineDiagnostics.shared.record("BLOCKED_MODEL_LOADING"); return }
        guard !busy else { trace("기존 세션 처리 중 · 반복 누름 무시"); PipelineDiagnostics.shared.record("BLOCKED_BUSY"); return }
        refreshPermissions()
        guard microphone && accessibility && (fromButton || inputMonitoring) else {
            status = "필요한 권한: \(permissions.missing(accessibilityLabel: accessibilityLabel).joined(separator: " · "))"; error = true; expanded = true; trace(status); PipelineDiagnostics.shared.record("BLOCKED_PERMISSION"); return
        }
        guard modelReady else { status = "설정에서 언어 모델을 준비해 주세요."; error = true; expanded = true; trace(status); return }
        guard let id = machine.begin() else { return }
        buttonSession = fromButton
        do { target = try InsertionTarget() }
        catch { machine.cancel(); buttonSession = false; status = error.localizedDescription; self.error = true; trace(status); PipelineDiagnostics.shared.record("TARGET_CAPTURE_FAILED"); return }
        text = ""; error = false; busy = true; status = "마이크 준비 중 · \(target?.appName ?? "")"
        let speech = SpeechSession(); self.speech = speech
        trace("대상 확인 완료 · 마이크 준비 중")
        timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("마이크 준비 시간이 초과됐습니다. 오디오 장치·모델을 확인해 주세요.") } }
        work = Task { [self] in
            do {
                guard machine.id == id, !Task.isCancelled else { speech.cancel(); return }
                let preloaded = preloadedSpeech
                preloadedSpeech = nil
                try await speech.start(locale: locale, preloaded: preloaded, onFailure: { [weak self] message in
                    guard self?.machine.id == id else { return }; self?.fail(message, id: id)
                }) { [weak self] partial in
                    guard self?.machine.id == id else { return }; self?.text = partial
                }
                switch machine.completePreparation(id, keyHeld: buttonSession ? buttonHeld : keys.held, targetValid: target?.validate() == true) {
                case .stale: speech.cancel(); return // A previous cancellation owns its displayed reason.
                case .keyReleased: fail("마이크 준비 중 \(shortcut.label)이 해제됐습니다. 다시 길게 눌러 주세요.", id: id); return
                case .targetChanged: fail("마이크 준비 중 입력 대상·커서가 바뀌어 취소했습니다.", id: id); return
                case .ready: break
                }
                timeout?.cancel(); trace("마이크 시작 완료 · 녹음 중")
                PipelineDiagnostics.shared.record("SESSION_RECORDING")
                recording = true; status = "듣고 있어요 · 놓으면 입력 · Esc 취소"
                timeout = Task { try? await Task.sleep(nanoseconds: 120_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("2분 제한으로 취소했습니다.") } }
            } catch { if machine.id == id { fail(error.localizedDescription, id: id) } }
        }
    }
    private func release() {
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
        recording = false; status = "최종 문장 정리 중…"; timeout?.cancel()
        timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); if !Task.isCancelled, self.machine.id == id { self.cancel("처리 시간이 초과되어 취소했습니다.") } }
        work = Task {
            do {
                let final = try await speech.finish()
                guard machine.id == id else { return }
                text = final
                guard !final.isEmpty else { fail("인식된 음성이 없습니다.", id: id); return }
                guard let target, target.validate(text: final) else { fail("입력 대상이 바뀌어 삽입하지 않았습니다.", id: id); return }
                // Stop observers immediately before our own AX mutation; validation remains active until then.
                target.stopObserving()
                self.target = nil
                timeout?.cancel()
                let result = try await target.insert(final, allowPaste: allowPaste)
                PipelineDiagnostics.shared.record("INSERT_REQUEST_COMPLETED")
                guard machine.id == id else { return }
                _ = machine.finish(id); cancelResources(); status = result; error = false
            } catch { if machine.id == id { fail(error.localizedDescription, id: id) } }
        }
    }
    private func fail(_ message: String, id: UUID) { guard machine.finish(id) else { return }; PipelineDiagnostics.shared.record("SESSION_FAILED"); cancelResources(); status = message; error = true; trace(message) }
    func cancel(_ reason: String = "취소했습니다.") {
        guard machine.id != nil else { return }; PipelineDiagnostics.shared.record("SESSION_CANCELLED", fields: ["reason": reason == "마우스 입력으로 취소했습니다." ? "mouse" : "focus_key_permission_or_timeout"]); machine.cancel(); cancelResources(); status = reason; error = true; trace(reason)
    }
    private func cancelResources() {
        work?.cancel(); work = nil; timeout?.cancel(); timeout = nil
        speech?.cancel(); speech = nil; target?.stopObserving(); target = nil
        busy = false; recording = false
        buttonSession = false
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
    func shutdown() { cancel(); keys.stop(); timer?.invalidate() }
}
