import ShowCore
import SwiftUI
import WebKit

/// The main window shows the control page the app serves (the same one a phone on the Wi-Fi can open).
struct WebPage: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView()
        w.setValue(false, forKey: "drawsBackground")       // no white flash before the dark page
        w.load(URLRequest(url: URL(string: "http://127.0.0.1:\(WebServer.port)/")!))
        return w
    }
    func updateNSView(_ w: WKWebView, context: Context) {}
}
