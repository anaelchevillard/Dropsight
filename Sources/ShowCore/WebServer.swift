import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// A tiny HTTP/1.1 server for the control page: the app does all the work, the page only shows the state and sends
/// commands (GET /api/state, GET /api/layout, POST /api/cmd, and the page's own files from `Web/`).
/// Listens on this Mac only, unless `remote`: then devices on the network can drive the show, with the `key` that the
/// phone link carries (anyone on a party's Wi-Fi could otherwise take the lights).
public final class WebServer {
    public static let port: UInt16 = 8765
    public typealias Handler = (_ method: String, _ path: String, _ body: Data, _ reply: @escaping (Int, String, Data) -> Void) -> Void
    private let fd: Int32
    private let handler: Handler
    private let remote: Bool
    private let webDir: URL
    private let key: String
    private let lock = NSLock()
    private var closed = false

    /// `webDir`: the page's static files. `port`: 8765 for the app, another one for tests.
    public init(remote: Bool, key: String = "", webDir: URL, port: UInt16 = WebServer.port, handler: @escaping Handler) throws {
        guard let fd = Sock.open(sockStream) else { throw SocketError("TCP") }
        var ip = in_addr()
        inet_pton(AF_INET, remote ? "0.0.0.0" : "127.0.0.1", &ip)
        // the server this one replaces may still hold the port for a moment
        var bound = Sock.bind(fd, Sock.address(ip, port))
        for _ in 0..<20 where !bound { usleep(100_000); bound = Sock.bind(fd, Sock.address(ip, port)) }
        guard bound, listen(fd, 32) == 0 else { let e = SocketError("Port \(port)"); sysClose(fd); throw e }
        Sock.timeout(fd, 1)          // accept() wakes up every second to see if the server was released
        self.fd = fd
        self.handler = handler
        self.remote = remote
        self.webDir = webDir
        self.key = key
        Thread.detachNewThread { [weak self] in
            // no strong reference while waiting: releasing the server ends it at once
            while self?.isClosed == false {
                var peer = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let c = withUnsafeMutablePointer(to: &peer) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &len) } }
                guard c >= 0 else { continue }
                guard let s = self else { sysClose(c); break }
                let loopback = UInt32(bigEndian: peer.sin_addr.s_addr) >> 24 == 127
                DispatchQueue.global().async { s.serve(c, loopback: loopback) }
            }
            sysClose(fd)
        }
    }

    deinit {
        lock.lock(); closed = true; lock.unlock()
        shutdown(fd, Int32(SHUT_RDWR))      // wakes accept() at once on Linux; the 1 s timeout covers macOS
    }
    private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    /// One request per connection, read on a worker thread; the handler runs on the main queue.
    private func serve(_ c: Int32, loopback: Bool) {
        Sock.timeout(c, 5)
        #if canImport(Darwin)
        var one: Int32 = 1           // a page that leaves mid-reply must not kill the app
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var buf = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        func fail(_ status: Int) { if status > 0 { send(c, status, "text/plain", Data()) } else { sysClose(c) } }
        while true {
            let n = recv(c, &chunk, chunk.count, 0)
            guard n > 0 else { return fail(0) }
            buf.append(contentsOf: chunk[..<n])
            guard buf.count < 1 << 20 else { return fail(0) }      // 1 MB: nothing legit is bigger
            guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let parts = head.first?.split(separator: " ") ?? []
            var headers: [String: String] = [:]
            for line in head.dropFirst() {
                let kv = line.split(separator: ":", maxSplits: 1)
                if kv.count == 2 { headers[kv[0].lowercased()] = kv[1].trimmingCharacters(in: .whitespaces) }
            }
            let length = max(0, headers["content-length"].flatMap { Int($0) } ?? 0)
            let body = buf[end.upperBound...]
            guard body.count >= length else { continue }
            guard parts.count >= 2 else { return fail(400) }
            let target = parts[1].split(separator: "?", maxSplits: 1), path = String(target.first ?? "/")
            let query = target.count > 1 ? String(target[1]) : ""
            // Another web site open in a browser of this Mac can send requests here: commands need the page's own
            // header (a site can only add one after asking first, and nothing here says yes), and the Host must be this
            // Mac (a site's name pointed at 127.0.0.1, "DNS rebinding", could otherwise read the state).
            guard hostAllowed(headers["host"] ?? ""), parts[0] != "POST" || headers["x-show"] == "1",
                  !path.hasPrefix("/api/") || apiAllowed(query: query, loopback: loopback) else {
                return send(c, 403, "text/plain", Data("Refusé".utf8))
            }
            let method = String(parts[0]), payload = Data(body.prefix(length))
            DispatchQueue.main.async { self.route(method, path, payload) { status, type, data in self.send(c, status, type, data) } }
            return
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

    private func send(_ c: Int32, _ status: Int, _ type: String, _ data: Data) {
        let text = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(text)\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        DispatchQueue.global().async {
            Sock.sendAll(c, Data(head.utf8) + data)
            sysClose(c)
        }
    }
}
