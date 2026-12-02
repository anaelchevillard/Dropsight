#if !os(macOS)
import Foundation
import ShowCore
#if canImport(Glibc)
import Glibc
#endif

/// Dropsight server (Linux): the same show as the Mac app, without a window. Drive it from any browser on the network.
///
///     dropsight [--library <music folder>] [--no-start]
@main
enum DropsightServer {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let args = CommandLine.arguments
        if args.contains("--help") || args.contains("-h") {
            print("dropsight [--library <dossier>] [--no-start]\n  DROPSIGHT_CAPTURE=\"<commande>\" : capture audio (défaut : \(AudioTap.command))")
            return
        }
        MainActor.assumeIsolated {
            let c = ShowController()
            controller = c
            if let i = args.firstIndex(of: "--library"), i + 1 < args.count {
                c.libraryFolder = URL(fileURLWithPath: args[i + 1]).standardizedFileURL.path
                c.scanLibrary()
            }
            print("Dropsight \(tr("Page de contrôle")) :")
            print("  http://127.0.0.1:\(WebServer.port)/")
            for ip in localAddresses() { print("  http://\(ip):\(WebServer.port)/?k=\(c.webKey)") }
            if !args.contains("--no-start") { Task { await c.start() } }
        }
        // settings reach ~/.config/<name>.plist only when synchronised: every 10 s, and on stop (systemd, docker, Ctrl-C)
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in UserDefaults.standard.synchronize() }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler {
                MainActor.assumeIsolated { controller?.stop() }      // hands the LEDs back to WLED
                UserDefaults.standard.synchronize()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
            }
            s.resume()
            signals.append(s)
        }
        RunLoop.main.run()
    }

    nonisolated(unsafe) static var signals: [DispatchSourceSignal] = []

    @MainActor static var controller: ShowController?

    /// IPv4 addresses of this machine's network cards (what a phone types).
    static func localAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [String] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let a = p.pointee.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(a, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if !ip.hasPrefix("127.") { out.append(ip) }
        }
        return out
    }
}
#endif
