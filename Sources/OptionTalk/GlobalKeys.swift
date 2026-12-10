import AppKit
import OptionTalkCore

@MainActor final class GlobalKeys {
    var onHold: ((Bool) -> Void)?
    var onMissedRelease: (() -> Void)?
    var onInterruption: ((String) -> Void)?
    var onEditorInteraction: (() -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onLiveOption: ((Int, Int) -> Void)?
    var onPointerRelease: (() -> Void)?
    private(set) var liveOptionEvents = 0
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var gate = OptionKeyGate()
    private var watchdog = OptionReleaseWatchdog()
    private(set) var side: OptionSide = .left
    var held: Bool { gate.held }
    var connected: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    /// Replays modifier packets through the same adapter with recording callbacks disconnected.
    /// This sends no system events, reads no audio, and never inserts text into an app.
    func selfCheck() -> String {
        guard !held else { return "키를 놓은 뒤 자체 검사를 실행해 주세요." }
        let savedHold = onHold; let savedInterruption = onInterruption; let savedSide = side
        var transitions: [Bool] = []; var interrupted = false
        onHold = { transitions.append($0) }; onInterruption = { _ in interrupted = true }
        defer { onHold = savedHold; onInterruption = savedInterruption; side = savedSide; gate = OptionKeyGate(side: savedSide); watchdog.reset() }
        for side in OptionSide.allCases {
            gate = OptionKeyGate(side: side); self.side = side
            let other: OptionSide = side == .left ? .right : .left
            receive(type: .flagsChanged, code: side.keyCode, flags: 0x80000 | side.deviceMask)
            receive(type: .flagsChanged, code: other.keyCode, flags: 0x80060)
            receive(type: .flagsChanged, code: side.keyCode, flags: 0x80000 | other.deviceMask)
            receive(type: .flagsChanged, code: other.keyCode, flags: 0)
        }
        return transitions == [true, false, true, false] && !interrupted ? "좌·우 Option 이벤트 자체 검사 통과 (녹음·키 전송 없음)" : "Option 이벤트 자체 검사 실패"
    }
    func select(_ side: OptionSide) {
        self.side = side; gate = OptionKeyGate(side: side); watchdog.reset()
        onDiagnostic?("단축키: \(side.label), keyCode=\(side.keyCode)")
    }
    func start() -> Bool {
        if tap != nil { return true }
        guard CGPreflightListenEventAccess() else { onDiagnostic?("이벤트 탭 연결 실패: 입력 모니터링 권한 없음"); return false }
        let mask = [CGEventType.flagsChanged, .keyDown, .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown].reduce(UInt64(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            if event.getIntegerValueField(.eventSourceUserData) == 0x4F50544B { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<GlobalKeys>.fromOpaque(context).takeUnretainedValue()
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags.rawValue
            // A main-run-loop tap delivers on the main thread; the callback never suppresses input.
            MainActor.assumeIsolated {
                if type == .flagsChanged && (code == 58 || code == 61) {
                    monitor.liveOptionEvents += 1
                    PipelineDiagnostics.shared.record("OPTION_LIVE", fields: ["key": String(code), "flags": String(flags, radix: 16), "selected": monitor.side.rawValue, "mainThread": String(Thread.isMainThread)])
                    monitor.onLiveOption?(monitor.liveOptionEvents, code)
                }
                monitor.receive(type: type, code: code, flags: flags)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { onDiagnostic?("이벤트 탭 생성 실패: 앱 재실행 또는 입력 모니터링 확인 필요"); return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        onDiagnostic?("이벤트 탭 연결 완료 · \(side.label)")
        PipelineDiagnostics.shared.record("TAP_STARTED", fields: ["side": side.rawValue, "enabled": String(connected), "mainThread": String(Thread.isMainThread)])
        return true
    }
    func receive(type: CGEventType, code: Int, flags: UInt64) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let interruptedHold = held
            gate.reset(); watchdog.reset(); onDiagnostic?("이벤트 탭 비활성화: \(type.rawValue)")
            if interruptedHold { onInterruption?("키 감시가 중단되어 취소했습니다. 다시 눌러 주세요.") }
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }; return
        }
        if type == .leftMouseUp { onPointerRelease?(); return }
        if type == .flagsChanged {
            if code == 58 || code == 61 { onDiagnostic?("flagsChanged key=\(code), flags=0x\(String(flags, radix: 16)), 선택=\(side.label)") }
            if let held = gate.flagsChanged(keyCode: code, rawFlags: flags) {
                if held { watchdog.pressed(at: ProcessInfo.processInfo.systemUptime) } else { watchdog.reset() }
                onHold?(held)
            }
        } else if type == .keyDown && code == 53 {
            onInterruption?("취소했습니다.")
        } else { onEditorInteraction?() }
    }
    /// Recover a missed release instead of leaving the microphone running indefinitely.
    func reconcile() {
        let keyDown = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(side.keyCode))
        let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
        if watchdog.detectedRelease(held: held, keyDown: keyDown, rawFlags: flags, side: side, time: ProcessInfo.processInfo.systemUptime) {
            gate.reset(); watchdog.reset()
            onDiagnostic?("해제 감시: keyState=false, flags=0x\(String(flags, radix: 16)), 3회 연속")
            onMissedRelease?()
        }
    }
    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil; tap = nil; gate.reset(); watchdog.reset()
    }
}
