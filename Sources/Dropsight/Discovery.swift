import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
#endif

struct WLEDInfo: Decodable {
    let name: String
    let leds: Leds
    let wifi: Wifi?
    struct Leds: Decodable {
        let count: Int
        let rgbw: Bool?
        let matrix: Matrix?
        let maxpwr: Int?     // brightness limiter (ABL) budget in mA, 0 = off
    }
    struct Wifi: Decodable { let signal: Int? }
    struct Matrix: Decodable { let w: Int; let h: Int }

    static func fetch(host: String) async throws -> WLEDInfo {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !host.contains("/"), let url = URL(string: "http://\(host)/json/info") else {
            throw ShowError("Adresse WLED invalide")
        }
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 3))
        return try JSONDecoder().decode(WLEDInfo.self, from: data)
    }

    /// POST to the JSON API, e.g. {"live":false} to hand the LEDs back to WLED at once.
    static func setState(host: String, _ json: String) async {
        guard let url = URL(string: "http://\(host.trimmingCharacters(in: .whitespaces))/json/state") else { return }
        var r = URLRequest(url: url, timeoutInterval: 2)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(json.utf8)
        _ = try? await URLSession.shared.data(for: r)
    }
}

struct FoundWLED: Identifiable, Hashable {
    var id: String { host }
    let name: String
    let host: String
    let ledCount: Int
    let rgbw: Bool
    let matrixWidth: Int
}

#if !canImport(Network)
// shortcut: no mDNS search on Linux yet, WLEDs are added by address; `avahi-browse _wled._tcp` would list them.
@MainActor
final class WLEDDiscovery: ObservableObject {
    private(set) var found: [FoundWLED] = []
    let searching = false
    func start() {}
}
#else
/// Finds WLED controllers on the local network (mDNS / Bonjour `_wled._tcp`).
@MainActor
final class WLEDDiscovery: ObservableObject {
    @Published private(set) var found: [FoundWLED] = []
    @Published private(set) var searching = false
    private var browser: NWBrowser?
    private var resolving: [NWConnection] = []

    func start() {
        browser?.cancel()
        let b = NWBrowser(for: .bonjour(type: "_wled._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.resolve(results) }
        }
        b.stateUpdateHandler = { [weak self] s in
            Task { @MainActor in self?.searching = { if case .ready = s { return true } else { return false } }() }
        }
        b.start(queue: .main)
        browser = b
    }

    private func resolve(_ results: Set<NWBrowser.Result>) {
        for r in results {
            // Resolve the service to an IPv4 address (avoids "%en0" link-local IPv6 in URLs)
            let params = NWParameters.tcp
            (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
            let c = NWConnection(to: r.endpoint, using: params)
            c.stateUpdateHandler = { [weak self, weak c] state in
                guard case .ready = state, let c, case .hostPort(let host, _)? = c.currentPath?.remoteEndpoint else { return }
                c.cancel()
                let ip = "\(host)".components(separatedBy: "%")[0]
                Task { @MainActor in await self?.add(ip) }
            }
            c.start(queue: .main)
            resolving.append(c)
        }
        resolving.removeAll { if case .cancelled = $0.state { return true } else { return false } }
    }

    private func add(_ host: String) async {
        guard !found.contains(where: { $0.host == host }), let info = try? await WLEDInfo.fetch(host: host) else { return }
        found.append(FoundWLED(name: info.name, host: host, ledCount: info.leds.count, rgbw: info.leds.rgbw ?? false,
                               matrixWidth: info.leds.matrix?.w ?? 0))
        found.sort { $0.name < $1.name }
    }
}
#endif
