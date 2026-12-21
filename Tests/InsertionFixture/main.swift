import AppKit
import WebKit

final class UnresponsiveTextView: NSTextView {
    override func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        // Models providers that advertise writable selected text but ignore the request.
    }
}

final class SessionTextView: NSTextView {
    private(set) var writes = 0
    override func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        writes += 1
        super.setAccessibilitySelectedText(accessibilitySelectedText)
    }
    override func paste(_ sender: Any?) {
        writes += 1
        super.paste(sender)
    }
}

final class Fixture: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    var window: NSWindow!
    let mode = CommandLine.arguments[1]
    private var text: SessionTextView?
    private var alternate: SessionTextView?
    private let baseline = "ab😀cd"
    private var lastCommand = "ready"
    private var monitoredWeb: Bool { mode == "session-web" || mode.hasPrefix("companion-web") }
    private var visibleCompanion: Bool { mode.hasSuffix("-paste-fixture") }
    private var selectionEnd: Int { mode.hasPrefix("companion-") ? 2 : 4 }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if visibleCompanion {
            let report = URL(fileURLWithPath: CommandLine.arguments[2])
            try? String(ProcessInfo.processInfo.processIdentifier)
                .write(to: report.appendingPathExtension("pid"), atomically: true, encoding: .utf8)
        }
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 220),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "OptionTalk AX Fixture"
        window.center()
        if mode.hasPrefix("web") || monitoredWeb {
            let web = WKWebView(frame: window.contentView!.bounds)
            web.navigationDelegate = self
            window.contentView = web
            let field = (mode == "web-secure" || mode.hasPrefix("companion-web-secure")) ? "<input id='field' type='password' value='ab😀cd'>" :
                mode == "web-area" ? "<textarea id='field'>ab😀cd</textarea>" :
                mode == "web-rich" ? "<div id='field' contenteditable='true'>ab<b>😀</b>cd</div>" :
                "<input id='field' value='ab😀cd'>"
            let alternate = monitoredWeb ? "<input id='alternate' value='ab😀cd'>" : ""
            web.loadHTMLString("<meta charset='utf-8'>" + field + alternate, baseURL: nil)
            show(web)
        } else if mode == "session-native" || mode.hasPrefix("companion-native") {
            let content = window.contentView!
            let text = SessionTextView(frame: NSRect(x: 20, y: 100, width: 440, height: 75))
            let alternate = SessionTextView(frame: NSRect(x: 20, y: 10, width: 440, height: 75))
            for field in [text, alternate] {
                field.isRichText = false
                field.string = baseline
                field.setSelectedRange(NSRange(location: 2, length: mode == "session-native" ? 2 : 0))
                content.addSubview(field)
            }
            self.text = text
            self.alternate = alternate
            show(text)
            monitorSession { [weak self] command, respond in self?.updateNative(command, respond: respond) }
        } else if mode.hasPrefix("companion-secure") {
            let field = NSSecureTextField(frame: NSRect(x: 20, y: 120, width: 440, height: 30))
            field.stringValue = baseline
            window.contentView?.addSubview(field)
            show(field)
            monitorSession { [weak field] _, respond in
                respond(field?.stringValue == "ab😀cd" ? "unchanged" : "modified")
            }
        } else {
            let text = mode == "noop" ? UnresponsiveTextView(frame: window.contentView!.bounds) :
                NSTextView(frame: window.contentView!.bounds)
            text.isRichText = false
            text.string = "ab😀cd"
            window.contentView = text
            show(text)
            text.setSelectedRange(NSRange(location: 2, length: 2))
        }
    }

    func show(_ responder: NSResponder) {
        if !mode.hasPrefix("companion-") || visibleCompanion {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeFirstResponder(responder)
        if visibleCompanion, let webView = responder as? WKWebView {
            // Initialize the fixture's remote accessibility subtree before checking the focused field.
            _ = webView.accessibilityChildren()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        show(webView)
        webView.evaluateJavaScript("""
          const field = document.getElementById('field');
          field.focus();
          if (field.setSelectionRange) field.setSelectionRange(2, \(selectionEnd));
          else {
            const range = document.createRange();
            range.selectNodeContents(field.querySelector('b'));
            getSelection().removeAllRanges();
            getSelection().addRange(range);
          }
          document.addEventListener('input', () => document.title = 'input received');
          window.writes = 0;
          document.addEventListener('input', () => window.writes += 1);
        """)
        if monitoredWeb {
            let end = selectionEnd
            monitorSession { [weak self, weak webView] command, respond in
                // Commands are restricted to fixed fixture mutations.
                let mutation: String
                switch command {
                case "activate":
                    if let webView, self?.visibleCompanion == true { self?.show(webView) }
                    mutation = "field.focus(); field.setSelectionRange(2, \(end));"
                case "move": mutation = "field.setSelectionRange(field.value.length, field.value.length);"
                case "recreate":
                    mutation = "const replacement = field.cloneNode(); field.replaceWith(replacement); replacement.focus(); replacement.setSelectionRange(2, \(end));"
                case "focus": mutation = "alternate.focus(); alternate.setSelectionRange(2, \(end));"
                case "value": mutation = "field.value += '!'; field.setSelectionRange(2, 4);"
                default: mutation = ""
                }
                webView?.evaluateJavaScript("""
                    (() => {
                      const field = document.getElementById('field');
                      const alternate = document.getElementById('alternate');
                      \(mutation)
                      return [document.getElementById('field').value, alternate.value, window.writes].join('\t');
                    })()
                """) { result, _ in
                    if let state = result as? String { respond(state) }
                }
            }
            return
        }
        guard CommandLine.arguments.count > 2 else { return }
        let reportURL = URL(fileURLWithPath: CommandLine.arguments[2])
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak webView] _ in
            webView?.evaluateJavaScript("""
                (() => {
                  const field = document.getElementById('field');
                  const value = field.value ?? field.textContent;
                  return value === 'ab한🙂cd' ? 'exact' : value === 'ab😀cd' ? 'unchanged' : 'different';
                })()
            """) { result, _ in
                if let state = result as? String { try? state.write(to: reportURL, atomically: true, encoding: .utf8) }
            }
        }
    }

    private func updateNative(_ command: String, respond: (String) -> Void) {
        guard let text, let alternate else { return }
        switch command {
        case "activate":
            if visibleCompanion { show(text) }
        case "move": text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
        case "return-caret": text.setSelectedRange(NSRange(location: 2, length: 0))
        case "recreate":
            let replacement = SessionTextView(frame: text.frame)
            replacement.isRichText = false
            replacement.string = baseline
            window.contentView?.addSubview(replacement)
            text.removeFromSuperview()
            self.text = replacement
            window.makeFirstResponder(replacement)
            replacement.setSelectedRange(NSRange(location: 2, length: selectionEnd - 2))
        case "focus":
            window.makeFirstResponder(alternate)
            alternate.setSelectedRange(NSRange(location: 2, length: selectionEnd - 2))
        case "value":
            text.string += "!"
            text.setSelectedRange(NSRange(location: 2, length: 2))
        default: break
        }
        if let text = self.text {
            respond([text.string, alternate.string, String(text.writes + alternate.writes)].joined(separator: "\t"))
        }
    }

    private func monitorSession(update: @escaping (String, @escaping (String) -> Void) -> Void) {
        let report = URL(fileURLWithPath: CommandLine.arguments[2])
        let commands = report.appendingPathExtension("command")
        var pending = false
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, !pending else { return }
            let next = (try? String(contentsOf: commands, encoding: .utf8)) ?? self.lastCommand
            let change = next == self.lastCommand ? "" : next
            pending = true
            update(change) { state in
                self.lastCommand = next
                try? (next + "\t" + state).write(to: report, atomically: true, encoding: .utf8)
                pending = false
            }
        }
    }
}
let app = NSApplication.shared
let fixture = Fixture()
app.setActivationPolicy(fixture.mode.hasPrefix("companion-") &&
                        !fixture.mode.hasSuffix("-paste-fixture") ? .prohibited : .regular)
app.delegate = fixture
app.run()
withExtendedLifetime(fixture) {}
