import Network
import QuartzCore
import ShowCore

struct WLEDInfo: Decodable {
    let name: String
    let leds: Leds
    struct Leds: Decodable { let count: Int }

    static func fetch(host: String) async throws -> WLEDInfo {
        guard !host.isEmpty, let url = URL(string: "http://\(host)/json/info") else {
            throw CaptureError(errorDescription: "Adresse WLED invalide")
        }
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 3))
        return try JSONDecoder().decode(WLEDInfo.self, from: data)
    }
}

/// Audio -> analyzer -> show engine -> WLED (DDP/UDP), all on one serial queue `q`.
final class ShowPipeline: @unchecked Sendable {  // every mutable field below is only touched on `q`
    let q = DispatchQueue(label: "show", qos: .userInteractive)
    private var analyzer = MusicAnalyzer(sampleRate: AudioCapture.sampleRate)
    private let engine = ShowEngine(ledCount: 60)
    private var conn: NWConnection?
    private var seq: UInt8 = 0
    private var timer: DispatchSourceTimer?
    private var syncT = 0.0, syncWall = 0.0, tick = 0
    private var latency = 0.06
    private lazy var capture = AudioCapture(queue: q) { [weak self] in self?.feed($0) }

    /// Called on the main queue ~15×/s.
    var onUpdate: ((MusicState, [UInt8]) -> Void)?
    var onStop: ((Error) -> Void)? {
        didSet { let cb = onStop; capture.onStop = { e in DispatchQueue.main.async { cb?(e) } } }
    }

    func configure(host: String?, ledCount: Int) {
        q.async { [self] in
            conn?.cancel()
            conn = nil
            if let host, !host.isEmpty {
                let c = NWConnection(host: .init(host), port: .init(rawValue: DDP.port)!, using: .udp)
                c.start(queue: q)
                conn = c
            }
            engine.ledCount = max(1, ledCount)
        }
    }

    func set(brightness: Double, strobe: Bool, latencyMs: Double) {
        q.async { [self] in
            engine.brightness = Float(brightness)
            engine.strobe = strobe
            latency = latencyMs / 1000
        }
    }

    func start(bundleID: String?) async throws {
        q.sync { analyzer = MusicAnalyzer(sampleRate: AudioCapture.sampleRate) }
        try await capture.start(bundleID: bundleID)
        q.async { [self] in
            syncWall = CACurrentMediaTime()
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: q)
            t.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(2))
            t.setEventHandler { [weak self] in self?.renderFrame() }
            t.resume()
            timer = t
        }
    }

    func stop() async {
        await capture.stop()
        q.sync { timer?.cancel(); timer = nil }
    }

    private func feed(_ samples: [Float]) {
        analyzer.process(samples)
        syncT = analyzer.state.time
        syncWall = CACurrentMediaTime()
    }

    private func renderFrame() {
        let now = CACurrentMediaTime()
        var st = analyzer.state
        if now - syncWall > 1 { st.section = .silence }      // app paused: SCK stops sending buffers
        let rgb = engine.render(st, at: syncT + (now - syncWall) + latency)
        if let conn {
            seq = seq % 15 + 1
            for p in DDP.packets(rgb, sequence: seq) { conn.send(content: p, completion: .idempotent) }
        }
        tick += 1
        if tick % 4 == 0 {
            let cb = onUpdate
            DispatchQueue.main.async { cb?(st, rgb) }
        }
    }
}
