import AppKit
import SwiftUI
import Combine
import OptionTalkCore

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
        panel = OverlayPanel(model: model)
        resizeSubscription = model.$expanded.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.panel.fitOnScreen() }
        }
        showPanel()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "OptionTalk")
        let menu = NSMenu()
        menu.addItem(withTitle: "패널 보기", action: #selector(showPanel), keyEquivalent: "")
        menu.addItem(withTitle: "패널 펼치기", action: #selector(expandPanel), keyEquivalent: "")
        menu.addItem(withTitle: "패널 위치 초기화", action: #selector(resetPanelPosition), keyEquivalent: "")
        menu.addItem(withTitle: "전용 테스트 필드", action: #selector(showTest), keyEquivalent: "")
        menu.addItem(.separator()); menu.addItem(withTitle: "종료", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items { item.target = self }; statusItem.menu = menu
        model.showTestField = { [weak self] in self?.showTest() }
        model.launch()
        if CommandLine.arguments.contains("--test-field") || CommandLine.arguments.contains("--button-check") { showTest() }
    }
    @objc func showPanel() {
        panel.fitOnScreen()
        panel.orderFrontRegardless()
    }
    @objc func expandPanel() {
        model.expanded = true
        showPanel()
    }
    @objc func resetPanelPosition() {
        panel.resetPosition()
        showPanel()
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        panel?.fitOnScreen()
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
