import AppKit
import WebKit

final class UnresponsiveTextView: NSTextView {
    override func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        // Models providers that advertise writable selected text but ignore the request.
    }
}

final class Fixture: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    var window: NSWindow!
    let mode = CommandLine.arguments[1]
    func applicationDidFinishLaunching(_ notification: Notification) {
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
        if mode.hasPrefix("web") {
            let web = WKWebView(frame: window.contentView!.bounds)
            web.navigationDelegate = self
            window.contentView = web
            let field = mode == "web-secure" ? "<input id='field' type='password' value='ab😀cd'>" :
                mode == "web-area" ? "<textarea id='field'>ab😀cd</textarea>" :
                mode == "web-rich" ? "<div id='field' contenteditable='true'>ab<b>😀</b>cd</div>" :
                "<input id='field' value='ab😀cd'>"
            web.loadHTMLString("<meta charset='utf-8'>" + field, baseURL: nil)
            show(web)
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
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(responder)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        show(webView)
        webView.evaluateJavaScript("""
          const field = document.getElementById('field');
          field.focus();
          if (field.setSelectionRange) field.setSelectionRange(2, 4);
          else {
            const range = document.createRange();
            range.selectNodeContents(field.querySelector('b'));
            getSelection().removeAllRanges();
            getSelection().addRange(range);
          }
          document.addEventListener('input', () => document.title = 'input received');
        """)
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
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let fixture = Fixture()
app.delegate = fixture
app.run()
withExtendedLifetime(fixture) {}
