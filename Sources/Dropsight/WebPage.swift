#if os(macOS)
import ShowCore
import SwiftUI
import WebKit

/// The main window shows the control page the app serves (the same one a phone on the Wi-Fi can open).
struct WebPage: NSViewRepresentable {
    /// The page in the main window, for the menus (open a tab of the page).
    @MainActor static weak var current: WKWebView?

    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView()
        w.setValue(false, forKey: "drawsBackground")       // no white flash before the dark page
        w.navigationDelegate = context.coordinator
        w.load(URLRequest(url: URL(string: "http://127.0.0.1:\(WebServer.port)/")!))
        Self.current = w
        return w
    }
    func updateNSView(_ w: WKWebView, context: Context) {}
    func makeCoordinator() -> Links { Links() }

    /// Links to other sites (credits, source code) open in the browser, not in the app's window.
    final class Links: NSObject, WKNavigationDelegate {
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
