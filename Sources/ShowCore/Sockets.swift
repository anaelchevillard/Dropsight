import Foundation
#if canImport(Glibc)
import Glibc
let sysBind = Glibc.bind, sysClose = Glibc.close
let sockStream = Int32(SOCK_STREAM.rawValue), sockDgram = Int32(SOCK_DGRAM.rawValue)
let noSignal = Int32(MSG_NOSIGNAL)
#else
import Darwin
let sysBind = Darwin.bind, sysClose = Darwin.close
let sockStream = SOCK_STREAM, sockDgram = SOCK_DGRAM
let noSignal: Int32 = 0       // SO_NOSIGPIPE is set on each socket instead
#endif

/// Plain BSD sockets (the same on macOS and Linux), for the control page's server and the UDP outputs.
enum Sock {
    static func open(_ type: Int32) -> Int32? {
        let fd = socket(AF_INET, type, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        if type == sockDgram { setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size)) }   // Art-Net to x.x.x.255
        #if canImport(Darwin)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return fd
    }

    static func address(_ ip: in_addr, _ port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        #if canImport(Darwin)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr = ip
        return a
    }

    /// IPv4 address of `host` (a dotted address or a name: getaddrinfo, which blocks while it asks the network).
    static func resolve(_ host: String) -> in_addr? {
        var a = in_addr()
        if inet_pton(AF_INET, host, &a) == 1 { return a }
        var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = sockDgram
        guard getaddrinfo(host, nil, &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(r) }
        return r.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
    }

    static func bind(_ fd: Int32, _ a: sockaddr_in) -> Bool {
        var a = a
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            sysBind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 } }
    }

    /// Blocking reads give up after `seconds`, so a reader thread can notice it was stopped.
    static func timeout(_ fd: Int32, _ seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func sendAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { b in
            var off = 0
            while off < b.count {
                let n = send(fd, b.baseAddress! + off, b.count - off, noSignal)
                if n <= 0 { return }
                off += n
            }
        }
    }
}

struct SocketError: LocalizedError {
    let errorDescription: String?
    init(_ what: String) { errorDescription = "\(what): \(String(cString: strerror(errno)))" }
}

/// One UDP socket for every output (WLED DDP, Art-Net, sACN, WLED audio sync), and for listening (OSC).
public final class UDPSocket {
    private let fd: Int32
    private var hosts: [String: (addr: in_addr?, at: Date)] = [:]
    private let lock = NSLock()

    /// `port`: listen there (OSC); nil to only send.
    public init(port: UInt16? = nil) throws {
        guard let fd = Sock.open(sockDgram) else { throw SocketError("UDP") }
        self.fd = fd
        if let port, !Sock.bind(fd, Sock.address(in_addr(s_addr: 0), port)) {
            sysClose(fd)
            throw SocketError("UDP \(port)")
        }
    }

    deinit { sysClose(fd) }

    /// Fire and forget; a name that doesn't resolve is retried 5 s later.
    public func send(_ data: Data, to host: String, port: UInt16) {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        lock.lock()
        var entry = hosts[host]
        if entry == nil || entry!.addr == nil && Date().timeIntervalSince(entry!.at) > 5 {
            entry = (Sock.resolve(host), Date())
            hosts[host] = entry
        }
        lock.unlock()
        guard let ip = entry?.addr else { return }
        var a = Sock.address(ip, port)
        _ = data.withUnsafeBytes { b in
            withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, b.baseAddress, b.count, noSignal, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
    }

    /// Calls `handler` on its own thread with every datagram received, until `stop`.
    public func receive(_ handler: @escaping (Data) -> Void) {
        let fd = fd
        Sock.timeout(fd, 1)
        Thread.detachNewThread { [self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            while !stopped {
                let n = recv(fd, &buf, buf.count, 0)
                if n > 0 { handler(Data(buf[..<n])) }
            }
            _ = self
        }
    }

    private var _stopped = false
    private var stopped: Bool { lock.lock(); defer { lock.unlock() }; return _stopped }
    public func stop() { lock.lock(); _stopped = true; lock.unlock() }
}
