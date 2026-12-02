#if os(macOS)
import ShowCore
import SwiftUI
import WebKit

/// The main window shows the control page the app serves (the same one a phone on the Wi-Fi can open).
struct WebPage: NSViewRepresentable {
    /// The page in the main window, for the menus (open a tab of the page).
    @MainActor static weak var current: WKWebView?

    func makeNSView(context: Context) -> WKWebView {
        // the window has no title bar: the page's top bar sits beside the close / full-screen buttons and moves the window
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: "document.documentElement.classList.add('mac-window')", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(context.coordinator, name: "window")
        let w = Page(frame: .zero, configuration: config)
        w.setValue(false, forKey: "drawsBackground")       // no white flash before the dark page
        w.navigationDelegate = context.coordinator
        w.load(URLRequest(url: URL(string: "http://127.0.0.1:\(WebServer.port)/")!))
        Self.current = w
        return w
    }
    func updateNSView(_ w: WKWebView, context: Context) {}
    func makeCoordinator() -> Links { Links() }

    /// A press on an empty spot of the page's top bar moves the window, a double-click there zooms it, like a title bar.
    final class Page: WKWebView {
        /// The top bar's height and its links and buttons, in page points, as the page last reported them.
        var bar: (height: CGFloat, controls: [CGRect]) = (0, [])
        override func mouseDown(with e: NSEvent) {
            let p = convert(e.locationInWindow, from: nil)        // a web view counts from the top
            guard let win = window, p.y < bar.height, !bar.controls.contains(where: { $0.contains(p) }) else { return super.mouseDown(with: e) }
            if e.clickCount == 2 { win.zoom(nil) } else { win.performDrag(with: e) }
        }
        /// The window's buttons, moved down to the middle of the page's top bar (52 points tall, as a toolbar window), 20 points from the left edge; AppKit puts them back
        /// at each layout, so this runs again then.
        override func layout() {
            super.layout()
            guard let win = window, let close = win.standardWindowButton(.closeButton), let bar = close.superview?.superview,
                  !win.styleMask.contains(.fullScreen) else { return }
            let h: CGFloat = 52
            bar.frame = NSRect(x: 0, y: win.frame.height - h, width: win.frame.width, height: h)
            for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                guard let b = win.standardWindowButton(kind) else { continue }
                b.setFrameOrigin(NSPoint(x: 20 + CGFloat(i) * 20, y: ((b.superview?.frame.height ?? h) - b.frame.height) / 2))
            }
        }
    }

    /// Links to other sites (credits, source code) open in the browser, not in the app's window.
    /// "window" messages from the page: [height, x, y, w, h, x, y, w, h…] of its top bar and the controls in it.
    final class Links: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let w = m.webView as? Page, let n = (m.body as? [NSNumber])?.map({ CGFloat($0.doubleValue) }), !n.isEmpty else { return }
            w.bar = (n[0], stride(from: 1, to: n.count - 3, by: 4).map { CGRect(x: n[$0], y: n[$0 + 1], width: n[$0 + 2], height: n[$0 + 3]) })
        }

        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if let url = a.request.url, url.host != "127.0.0.1", ["http", "https"].contains(url.scheme) {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }
    }

    /// Shows a tab of the page: "live", "room", "devices", "library", "analysis", "settings".
    @MainActor static func show(_ tab: String) {
        current?.evaluateJavaScript("location.hash = '#\(tab)'")
    }
}
#endif
