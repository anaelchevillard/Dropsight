import Foundation
import Network

/// A tiny HTTP/1.1 server for the control page: the app does all the work, the page only shows the state and sends
/// commands (GET /api/state, GET /api/layout, POST /api/cmd, and the page's own files from `Web/`).
/// Listens on this Mac only, unless `remote`: then devices on the network can drive the show, with the `key` that the
/// phone link carries (anyone on a party's Wi-Fi could otherwise take the lights).
public final class WebServer {
    public static let port: UInt16 = 8765
    public typealias Handler = (_ method: String, _ path: String, _ body: Data, _ reply: @escaping (Int, String, Data) -> Void) -> Void
    private let listener: NWListener
    private let handler: Handler
    private let remote: Bool
    private let webDir: URL
    private let key: String

    /// `webDir`: the page's static files. `port`: 8765 for the app, another one for tests.
    public init(remote: Bool, key: String = "", webDir: URL, port: UInt16 = WebServer.port, handler: @escaping Handler) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if !remote { params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!) }
        listener = remote ? try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!) : try NWListener(using: params)
        self.handler = handler
        self.remote = remote
        self.webDir = webDir
        self.key = key
        listener.newConnectionHandler = { [weak self] c in
            c.start(queue: .main)
            self?.read(c, Data())
        }
        listener.start(queue: .main)
    }

    deinit { listener.cancel() }

    private func read(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buf
            if let data { buf.append(data) }
            guard buf.count < 1 << 20, error == nil else { c.cancel(); return }      // 1 MB: nothing legit is bigger
            guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if done { c.cancel() } else { self.read(c, buf) }
                return
            }
            let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let parts = head.first?.split(separator: " ") ?? []
            var headers: [String: String] = [:]
            for line in head.dropFirst() {
                let kv = line.split(separator: ":", maxSplits: 1)
                if kv.count == 2 { headers[kv[0].lowercased()] = kv[1].trimmingCharacters(in: .whitespaces) }
            }
            let length = max(0, headers["content-length"].flatMap { Int($0) } ?? 0)
            let body = buf[end.upperBound...]
            guard body.count >= length else { if done { c.cancel() } else { self.read(c, buf) }; return }
            guard parts.count >= 2 else { self.send(c, 400, "text/plain", Data()); return }
            let target = parts[1].split(separator: "?", maxSplits: 1), path = String(target.first ?? "/")
            let query = target.count > 1 ? String(target[1]) : ""
            // Another web site open in a browser of this Mac can send requests here: commands need the page's own
            // header (a site can only add one after asking first, and nothing here says yes), and the Host must be this
            // Mac (a site's name pointed at 127.0.0.1, "DNS rebinding", could otherwise read the state).
            guard self.hostAllowed(headers["host"] ?? ""), parts[0] != "POST" || headers["x-show"] == "1",
                  !path.hasPrefix("/api/") || self.apiAllowed(query: query, loopback: Self.isLoopback(c.endpoint)) else {
                self.send(c, 403, "text/plain", Data("Refusé".utf8)); return
            }
            self.route(String(parts[0]), path, Data(body.prefix(length))) { status, type, data in self.send(c, status, type, data) }
        }
    }

    /// 127.0.0.1 / localhost; with `remote`, also an IP address or this Mac's own name (what a phone types).
    public func hostAllowed(_ host: String) -> Bool {
        let name = (host.hasPrefix("[") ? String(host.prefix { $0 != "]" }.dropFirst()) : String(host.split(separator: ":").first ?? "")).lowercased()
        if name == "127.0.0.1" || name == "localhost" || name == "::1" { return true }
        guard remote else { return false }
        let mac = ProcessInfo.processInfo.hostName.lowercased()
        return name.split(separator: ".").count == 4 && name.split(separator: ".").allSatisfy { UInt8($0) != nil }
            || name == mac || name == mac + ".local" || name + ".local" == mac
    }

    /// This Mac's own page needs no key; any other device needs the phone link's.
    public func apiAllowed(query: String, loopback: Bool) -> Bool {
        loopback || !key.isEmpty && query.split(separator: "&").contains { $0 == "k=\(key)" }
    }

    private static func isLoopback(_ e: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = e else { return false }
        switch host {
        case .ipv4(let a): return a.isLoopback
        case .ipv6(let a): return a.isLoopback || a.asIPv4?.isLoopback == true
        default: return false
        }
    }

    private func route(_ method: String, _ path: String, _ body: Data, _ reply: @escaping (Int, String, Data) -> Void) {
        if path.hasPrefix("/api/") { handler(method, path, body, reply); return }
        let name = path == "/" ? "index.html" : String(path.dropFirst())
        // only plain file names of the page: no "..", no folders
        guard method == "GET", !name.contains("/"), !name.hasPrefix("."),
              let data = try? Data(contentsOf: webDir.appendingPathComponent(name)) else { reply(404, "text/plain", Data("Introuvable".utf8)); return }
        let type = switch (name as NSString).pathExtension {
        case "html": "text/html; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "json": "application/json; charset=utf-8"
        default: "application/octet-stream"
        }
        reply(200, type, data)
    }

    private func send(_ c: NWConnection, _ status: Int, _ type: String, _ data: Data) {
        let text = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(text)\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in c.cancel() })
    }
}
