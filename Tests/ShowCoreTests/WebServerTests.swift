import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
#endif
import ShowCore
import XCTest

/// The control page's server: only this Mac's page may send commands, and only the page's own files are served.
final class WebServerTests: XCTestCase {
    func testHostCheck() throws {
        let dir = FileManager.default.temporaryDirectory
        let local = try WebServer(remote: false, webDir: dir, port: 18765) { _, _, _, reply in reply(200, "text/plain", Data()) }
        XCTAssertTrue(local.hostAllowed("127.0.0.1:8765"))
        XCTAssertTrue(local.hostAllowed("localhost:8765"))
        XCTAssertTrue(local.hostAllowed("[::1]:8765"))
        XCTAssertFalse(local.hostAllowed("192.168.1.20:8765"), "LAN address only when remote")
        XCTAssertFalse(local.hostAllowed("evil.example:8765"), "DNS rebinding")
        XCTAssertFalse(local.hostAllowed(""))
        let remote = try WebServer(remote: true, webDir: dir, port: 18766) { _, _, _, reply in reply(200, "text/plain", Data()) }
        XCTAssertTrue(remote.hostAllowed("192.168.1.20:8765"))
        XCTAssertFalse(remote.hostAllowed("evil.example:8765"))
        XCTAssertFalse(remote.hostAllowed("1.2.3.999:8765"), "not an IP")
        let keyed = try WebServer(remote: true, key: "abc123", webDir: dir, port: 18768) { _, _, _, reply in reply(200, "text/plain", Data()) }
        XCTAssertTrue(keyed.apiAllowed(query: "", loopback: true), "the Mac's own page")
        XCTAssertTrue(keyed.apiAllowed(query: "k=abc123", loopback: false))
        XCTAssertFalse(keyed.apiAllowed(query: "", loopback: false), "a phone without the link's key")
        XCTAssertFalse(keyed.apiAllowed(query: "k=abc12", loopback: false))
        XCTAssertFalse(remote.apiAllowed(query: "k=", loopback: false), "no key set: network refused")
    }

    func testRequests() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("webtest-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("<p>page</p>".utf8).write(to: dir.appendingPathComponent("index.html"))
        let server = try WebServer(remote: false, webDir: dir, port: 18767) { method, path, _, reply in
            reply(200, "application/json", Data("\(method) \(path)".utf8))
        }
        _ = server
        func get(_ path: String, method: String = "GET", headers: [String: String] = [:]) -> (Int, String) {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:18767\(path)")!)
            r.httpMethod = method
            if method == "POST" { r.httpBody = Data("{}".utf8) }
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            let done = expectation(description: path)
            var out = (0, "")
            URLSession.shared.dataTask(with: r) { d, resp, _ in
                out = ((resp as? HTTPURLResponse)?.statusCode ?? 0, d.map { String(decoding: $0, as: UTF8.self) } ?? "")
                done.fulfill()
            }.resume()
            wait(for: [done], timeout: 5)
            return out
        }
        XCTAssertEqual(get("/").1, "<p>page</p>")
        XCTAssertEqual(get("/api/state").1, "GET /api/state")
        XCTAssertEqual(get("/api/cmd", method: "POST").0, 403, "command without the page's header")
        XCTAssertEqual(get("/api/cmd", method: "POST", headers: ["X-Show": "1"]).1, "POST /api/cmd")
        XCTAssertEqual(get("/..%2Findex.html").0, 404)
        XCTAssertEqual(get("/.hidden").0, 404)
        #if canImport(Network)
        // a negative length used to crash the app (URLSession can't send one: raw bytes)
        let c = NWConnection(host: "127.0.0.1", port: 18767, using: .tcp)
        let done = expectation(description: "raw"); var reply = ""
        c.start(queue: .global())
        c.send(content: Data("POST /api/cmd HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Show: 1\r\nContent-Length: -1\r\n\r\n".utf8), completion: .contentProcessed { _ in
            c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { d, _, _, _ in
                reply = d.map { String(decoding: $0, as: UTF8.self) } ?? ""; done.fulfill()
            }
        })
        wait(for: [done], timeout: 5)
        c.cancel()
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200"), reply)
        #endif
    }

    /// The outputs' socket: a name is resolved, the datagram arrives whole.
    func testUDP() throws {
        let rx = try UDPSocket(port: 18769)
        let got = expectation(description: "udp")
        rx.receive { d in if d == Data([1, 2, 3]) { got.fulfill() } }
        try UDPSocket().send(Data([1, 2, 3]), to: "localhost", port: 18769)
        wait(for: [got], timeout: 3)
        rx.stop()
    }
}
