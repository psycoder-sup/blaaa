import AppKit
import SwiftUI
import Combine
import OptionTalkCore

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct OverlayView: View {
    @ObservedObject var model: AppModel
    @State private var showPermissionDiagnostic = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: model.recording ? "waveform" : "mic.fill").font(.title3).foregroundStyle(model.recording ? .red : .teal)
                Text("OptionTalk").font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer()
                Text(model.shortcut.badge).font(.system(.caption, design: .monospaced)).padding(5).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                Button { model.expanded.toggle() } label: { Image(systemName: "slider.horizontal.3") }.buttonStyle(.plain).help("권한 및 언어 설정")
            }
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(model.error ? Color.orange : model.recording ? .red : .teal).frame(width: 7, height: 7).padding(.top, 5)
                Text(model.status).font(.system(size: 12)).foregroundStyle(model.error ? .orange : .primary).fixedSize(horizontal: false, vertical: true)
            }
            Text(model.keyReceipt).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(model.modelStatus).font(.caption).foregroundStyle(model.modelReady || model.preparingModel ? Color.secondary : Color.orange).fixedSize(horizontal: false, vertical: true)
            HoldToTalkButton { model.holdButton($0) }.frame(height: 36).help("현재 입력 커서를 유지하며 누르는 동안 녹음합니다. 전역 키 경로와 별도로 동작합니다.")
            if !model.text.isEmpty {
                ScrollView { Text(model.text).font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 110)
                if !model.busy { Button("텍스트 복사") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.text, forType: .string) }.controlSize(.small) }
            } else if !model.expanded {
                Text("한국어 / English · 기기 안에서만 인식").font(.caption).foregroundStyle(.secondary)
            }
            if model.busy { Button("취소") { model.cancel() }.controlSize(.small) }
            if model.expanded {
                Divider()
                Picker("누르고 말하기", selection: $model.shortcut) { Text("왼쪽 Option").tag(OptionSide.left); Text("오른쪽 Option").tag(OptionSide.right) }.pickerStyle(.segmented).disabled(model.busy)
                Picker("인식 언어", selection: $model.locale) { Text("한국어").tag("ko-KR"); Text("English").tag("en-US") }.pickerStyle(.segmented).disabled(model.busy || model.preparingModel)
                HStack { Button(model.preparingModel ? "모델 준비 중…" : "모델 준비") { Task { await model.checkModel(download: true) } }.disabled(model.preparingModel || model.busy); Spacer() }
                VStack(alignment: .leading, spacing: 8) {
                    permission("마이크", model.microphone) { model.requestMicrophone() }
                    permission(model.accessibilityLabel, model.accessibility) { model.requestAccessibility() }
                    permission("입력 모니터링", model.inputMonitoring) { model.requestInput() }
                }
                Text("SpeechAnalyzer는 온디바이스 전용입니다. 별도의 서버 음성 인식 권한은 요청하지 않습니다. 모델 다운로드에는 인터넷이 필요합니다.").font(.system(size: 10)).foregroundStyle(.secondary)
                Toggle("웹 입력 호환 · 클립보드 붙여넣기 허용", isOn: $model.allowPaste).font(.caption).disabled(model.busy)
                Text("켜면 웹 입력란에 처음부터 붙여넣습니다. 다른 입력란은 직접 입력을 지원하지 않을 때 사용합니다.").font(.system(size: 10)).foregroundStyle(.secondary)
                HStack {
                    Button("키 감시 다시 연결") { model.reconnect() }
                    Button("전용 테스트 필드") { model.showTestField?() }
                }.controlSize(.small)
                DisclosureGroup("권한 진단", isExpanded: $showPermissionDiagnostic) {
                    Text(model.permissionDiagnostic).font(.system(size: 10, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    if !model.sessionEvents.isEmpty { Text(model.sessionEvents.joined(separator: "\n")).font(.system(size: 10)).frame(maxWidth: .infinity, alignment: .leading) }
                    Text("실제 API 결과를 계속 갱신합니다. 설정이 켜져 있는데 false이면 이 경로의 앱을 다시 등록해 주세요. 이전 ad-hoc 빌드의 서명이 남았을 수 있습니다.").font(.system(size: 10)).foregroundStyle(.secondary)
                    Button("지금 권한 확인") { model.reconnect() }.controlSize(.small)
                    Button("키 처리 자체 검사 · 녹음 없음") { model.checkShortcut() }.controlSize(.small).disabled(model.busy)
                }.font(.caption)
                HStack {
                    Button("설정 닫기") { UserDefaults.standard.set(true, forKey: "onboarded"); model.expanded = false }
                    Spacer(); Button("종료") { NSApp.terminate(nil) }
                }.controlSize(.small)
            }
        }
        .padding(18).frame(width: 360).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.15)))
        .padding(1)
    }
    private func permission(_ name: String, _ granted: Bool, action: @escaping () -> Void) -> some View {
        HStack { Image(systemName: granted ? "checkmark.circle.fill" : "circle").foregroundStyle(granted ? .teal : .secondary); Text(name).font(.caption); Spacer(); if !granted { Button("허용", action: action).controlSize(.mini) } }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    var panel: OverlayPanel!
    var testWindow: NSWindow?
    var statusItem: NSStatusItem!
    var resizeSubscription: AnyCancellable?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments
        if arguments.contains("--preload-check") {
            Task {
                await model.checkModel(download: false)
                print(model.modelStatus)
                exit(model.modelReady ? 0 : 1)
            }
            return
        }
        if arguments.count == 4, arguments[1] == "--insertion-fixture", let pid = pid_t(arguments[2]) {
            Task { exit(await InsertionFixtureCheck.run(pid: pid, mode: arguments[3]) ? 0 : 1) }
            return
        }
        if arguments.count == 6, arguments[1] == "--session-fixture", let pid = pid_t(arguments[2]) {
            let report = URL(fileURLWithPath: arguments[3])
            Task { exit(await SessionFixtureCheck.run(pid: pid, report: report, scenario: arguments[4], web: arguments[5] == "web") ? 0 : 1) }
            return
        }
        if let index = arguments.firstIndex(of: "--speech-fixture"), arguments.count > index + 1 {
            let url = URL(fileURLWithPath: arguments[index + 1])
            Task { await model.runAudioFixture(url); NSApp.terminate(nil) }
            return
        }
        panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 362, height: 220), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating; panel.hidesOnDeactivate = false; panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.isMovableByWindowBackground = true; panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = NSHostingView(rootView: OverlayView(model: model))
        resizeSubscription = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.resizePanel() }
        }
        if let screen = NSScreen.main { panel.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.maxX - 390, y: screen.visibleFrame.maxY - 28)) }
        panel.orderFrontRegardless()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "OptionTalk")
        let menu = NSMenu()
        menu.addItem(withTitle: "패널 보기", action: #selector(showPanel), keyEquivalent: "")
        menu.addItem(withTitle: "전용 테스트 필드", action: #selector(showTest), keyEquivalent: "")
        menu.addItem(.separator()); menu.addItem(withTitle: "종료", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items { item.target = self }; statusItem.menu = menu
        model.showTestField = { [weak self] in self?.showTest() }
        model.launch()
        resizePanel()
        if CommandLine.arguments.contains("--test-field") || CommandLine.arguments.contains("--button-check") { showTest() }
    }
    @objc func showPanel() { panel.orderFrontRegardless() }
    func resizePanel() {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let height = max(130, content.fittingSize.height)
        let top = panel.frame.maxY
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - height, width: 362, height: height), display: true)
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func showTest() {
        model.cancel("테스트 필드를 열었습니다.")
        if testWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "OptionTalk 전용 테스트 필드"; window.isReleasedWhenClosed = false
            let scroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: 520, height: 260)); scroll.autoresizingMask = [.width, .height]; scroll.hasVerticalScroller = true
            scroll.frame.size.height = 215
            let text = NSTextView(frame: scroll.bounds); text.isRichText = false; text.font = .systemFont(ofSize: 18)
            text.string = "설정에서 선택한 Option을 길게 누르고 말해 보세요. 기본은 왼쪽 Option입니다.\n"; text.setAccessibilityIdentifier("OptionTalkDedicatedTestField")
            scroll.documentView = text; window.contentView?.addSubview(scroll); window.center(); testWindow = window
            let check = NSButton(title: "앱의 실제 AX 입력 경로 검사 · 녹음 없음", target: self, action: #selector(checkDedicatedTarget))
            check.frame = NSRect(x: 20, y: 250, width: 520, height: 30); check.autoresizingMask = [.width, .minYMargin]
            window.contentView?.addSubview(check)
        }
        NSApp.activate(ignoringOtherApps: true); testWindow?.makeKeyAndOrderFront(nil)
        if let scroll = testWindow?.contentView?.subviews.first as? NSScrollView { testWindow?.makeFirstResponder(scroll.documentView) }
    }
    @objc func checkDedicatedTarget() {
        guard let window = testWindow, let scroll = window.contentView?.subviews.first as? NSScrollView,
              let field = scroll.documentView as? NSTextView else { return }
        model.cancel("전용 AX 검사 시작")
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
            Task { @MainActor in
                do {
                    let target = try InsertionTarget()
                    defer { target.stopObserving() }
                    guard target.pid == ProcessInfo.processInfo.processIdentifier,
                          AX.get(target.element, kAXIdentifierAttribute) as? String == "OptionTalkDedicatedTestField" else {
                        throw TalkError("전용 필드 포커스가 아니어서 자체 검사를 중단했습니다.")
                    }
                    let details = AX.describe(target.element)
                    target.stopObserving()
                    let marker = " [OptionTalk AX 경로 확인]"
                    _ = try await target.insert(marker, allowPaste: false)
                    guard field.string.hasSuffix(marker) else { throw TalkError("AX 삽입 후 전용 필드 읽기 검증에 실패했습니다.") }
                    model.reportDedicatedCheck("실제 AX 캡처·삽입·읽기 검사 통과 · \(details)", passed: true)
                } catch { model.reportDedicatedCheck("전용 AX 검사 실패: \(error.localizedDescription)", passed: false) }
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) { model.shutdown() }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
}
