import AppKit
import QuartzCore
import ServiceManagement
import ShowCore
import SwiftUI

@MainActor
final class ShowController: ObservableObject {
    // Source
    @Published var apps: [AudioApp] = []
    @AppStorage("source") var source = "" { didSet { if running, oldValue != source { Task { await restart() } } } }
    @Published var track: LoadedTrack?
    @Published var loading: Double?

    // Devices
    @Published var zones: [Zone] = [] { didSet { saveZones(); apply() } }
    @Published var setups: [String: [Zone]] = [:] { didSet { save(setups, "setups") } }
    @Published var deviceStatus: [UUID: String] = [:]
    let discovery = WLEDDiscovery()

    // Settings
    @AppStorage("brightness") var brightness = 0.8 { didSet { apply() } }
    @AppStorage("gamma") var gamma = 2.2 { didSet { apply() } }
    @AppStorage("profile") var profile = Profile.club { didSet { apply() } }
    @AppStorage("latencyMs") var latencyMs = 40.0 { didSet { apply() } }
    @AppStorage("blackoutBeforeDrop") var blackoutBeforeDrop = true { didSet { apply() } }
    @AppStorage("darkness") var darkness = 0.7 { didSet { apply() } }
    @AppStorage("audioSync") var audioSync = false { didSet { apply() } }
    @AppStorage("useCustomPalette") var useCustomPalette = false { didSet { apply() } }
    @AppStorage("customPalette") var customPaletteHex = "FF0080,FF6A00,FFD000,00E5FF" { didSet { apply() } }
    @AppStorage("useArtwork") var useArtwork = true { didSet { apply() } }
    @AppStorage("recordSessions") var recordSessions = false
    @AppStorage("oscEnabled") var oscEnabled = false { didSet { setupControls() } }
    @AppStorage("oscPort") var oscPort = 9000 { didSet { setupControls() } }
    @AppStorage("hotkeysEnabled") var hotkeysEnabled = true { didSet { setupControls() } }
    @AppStorage("midiEnabled") var midiEnabled = true { didSet { setupControls() } }
    @AppStorage("dropBias") var dropBias = 1.0
    @AppStorage("onboarded") var onboarded = false

    // Runtime
    @Published var running = false
    @Published var status = ""
    @Published var music = MusicState()
    @Published var colors: [RGB] = []
    @Published var history: [HistoryPoint] = []
    @Published var playerTime: Double?
    @Published var playerDuration: Double?
    @Published var blackout = false
    @Published var strobeHold = false
    @Published var freeze = false
    @Published var midiLearn: ShowAction?
    @Published var midiMap: [Int: ShowAction] = [:] { didSet { save(midiMap, "midiMap") } }
    @Published var showOnboarding = false
    @Published var calibrating = false
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    /// Same zone layout as the engine, for previews and the 3D room (positions, ranges).
    var layout: ShowEngine { ShowEngine(zones: zones) }

    private lazy var pipeline = ShowPipeline { [weak self] s in self?.receive(s) }
    private var midi: MIDIInput?
    private var osc: OSCServer?
    private var hotkeys: HotKeys?
    private var historyID = 0
    private var warnedSilence = false

    init() {
        zones = load("zones") ?? []
        setups = load("setups") ?? [:]
        midiMap = load("midiMap") ?? Dictionary(uniqueKeysWithValues: ShowAction.allCases.enumerated().map { (36 + $0.offset, $0.element) })
        // Migrate the 1.0 single-WLED settings
        if zones.isEmpty, let host = UserDefaults.standard.string(forKey: "host"), !host.isEmpty {
            var z = Zone(); z.name = "WLED"; z.host = host
            z.ledCount = max(1, UserDefaults.standard.integer(forKey: "ledCount"))
            zones = [z]
        }
        if zones.isEmpty { var z = Zone(); z.name = "Aperçu"; zones = [z] }
        // Strips saved by older versions get their order and direction from the cable
        for host in Set(zones.filter { $0.kind == .wled && !$0.host.isEmpty }.map(\.host)) {
            if let id = zones.first(where: { $0.host == host })?.id, chain(of: id).count > 1 { replaceChain(of: id, with: chain(of: id)) }
        }
        apply()
        setupControls()
        discovery.start()
        refreshApps()
        Task { await checkDevices() }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in if self?.running == false { self?.refreshApps() } }
        }
        showOnboarding = !onboarded
    }

    // MARK: - Settings → pipeline

    var engineSettings: EngineSettings {
        var s = EngineSettings()
        s.brightness = Float(brightness)
        s.gamma = Float(gamma)
        s.profile = profile
        s.blackoutBeforeDrop = blackoutBeforeDrop
        s.darkness = Float(darkness)
        s.customPalette = useCustomPalette ? customPalette : nil
        s.artworkPalette = useArtwork && source == "file" ? track?.palette : nil
        return s
    }

    var customPalette: [RGB] {
        get { customPaletteHex.split(separator: ",").compactMap { UInt32($0, radix: 16) }.map(hexRGB) }
        set { customPaletteHex = newValue.map { c in String(format: "%02X%02X%02X", Int(c.x * 255), Int(c.y * 255), Int(c.z * 255)) }.joined(separator: ",") }
    }

    func apply() {
        pipeline.configure(zones: zones, settings: engineSettings, latencyMs: latencyMs, audioSync: audioSync)
    }

    // MARK: - Source

    func refreshApps() { apps = AudioTap.apps() }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loading = 0
        status = "Analyse complète du morceau…"
        Task {
            do {
                let t = try await TrackLoader.load(url) { p in Task { @MainActor in self.loading = p } }
                track = t
                source = "file"
                status = "Morceau analysé : \(t.timeline.states.filter { $0.section == .drop }.isEmpty ? "aucun drop" : "drops repérés à l'avance")"
                apply()
            } catch {
                status = "Lecture impossible : \(error.localizedDescription)"
            }
            loading = nil
        }
    }

    // MARK: - Run

    func toggle() async {
        if running { stop() } else { await start() }
    }

    func start() async {
        apply()
        do {
            if source == "file" {
                guard let track else { status = "Choisis d'abord un fichier audio."; return }
                try pipeline.startFile(track, record: recordSessions)
            } else {
                try pipeline.startLive(appID: source.isEmpty ? nil : source, dropBias: Float(dropBias), record: recordSessions)
            }
            running = true
            warnedSilence = false
            status = "Show en cours"
        } catch {
            status = error.localizedDescription
        }
    }

    func stop() {
        pipeline.stop()
        running = false
        status = "Show arrêté"
    }

    private func restart() async { stop(); await start() }

    private func receive(_ s: Snapshot) {
        music = s.state
        colors = s.colors
        playerTime = s.playerTime
        playerDuration = s.playerDuration
        historyID += 1
        history.append(HistoryPoint(id: historyID, t: CACurrentMediaTime(), level: s.state.level, bpm: s.state.bpm, section: s.state.section))
        if history.count > 1800 { history.removeFirst(history.count - 1800) }
        // Pure digital silence while an app is playing = the audio permission is missing
        if s.silentInput > 4, !warnedSilence, source != "file", apps.contains(where: \.playing) {
            warnedSilence = true
            status = "Aucun son reçu : autorise wLED Music Show dans Réglages Système › Confidentialité › Enregistrement audio."
            showOnboarding = true
        }
    }

    // MARK: - Devices

    func add(_ f: FoundWLED) {
        var z = Zone()
        z.name = f.name; z.host = f.host; z.ledCount = f.ledCount; z.rgbw = f.rgbw; z.matrixWidth = f.matrixWidth
        place(&z)
        if zones.count == 1, zones[0].host.isEmpty, zones[0].kind == .wled { zones = [z] } else { zones.append(z) }
        Task { await checkDevices() }
    }

    func addZone(_ kind: OutputKind) {
        var z = Zone()
        z.kind = kind
        z.name = kind == .wled ? "WLED" : "Projecteurs DMX"
        if kind != .wled { z.ledCount = 4; z.layout = "DRGBS"; z.universe = kind == .sacn ? 1 : 0; z.role = .accent }
        place(&z)
        zones.append(z)
    }

    // MARK: Strips (several zones on one WLED chain)

    /// Zones sharing this zone's WLED, in data order.
    func chain(of id: UUID) -> [Zone] {
        guard let z = zones.first(where: { $0.id == id }), z.kind == .wled, !z.host.isEmpty else { return zones.filter { $0.id == id } }
        return zones.filter { $0.kind == .wled && $0.host == z.host }.sorted { $0.offset < $1.offset }
    }

    private func replaceChain(of id: UUID, with strips: [Zone]) {
        let old = Set(chain(of: id).map(\.id))
        let at = zones.firstIndex { old.contains($0.id) } ?? zones.count
        var z = zones.filter { !old.contains($0.id) }
        z.insert(contentsOf: Zone.chain(strips), at: min(at, z.count))
        zones = z
    }

    func setStripCount(_ n: Int, of id: UUID) {
        let c = chain(of: id)
        guard var first = c.first, n != c.count else { return }
        first.ledCount = c.reduce(0) { $0 + $1.ledCount }
        replaceChain(of: id, with: first.split(into: n))
    }

    /// Changes one strip's length; the next strip gives or takes the LEDs so the chain keeps its total.
    func setLEDs(_ n: Int, of id: UUID) {
        var c = chain(of: id)
        guard let i = c.firstIndex(where: { $0.id == id }) else { return }
        let delta = n - c[i].ledCount
        if i + 1 < c.count {
            guard c[i + 1].ledCount - delta >= 1 else { return }
            c[i + 1].ledCount -= delta
        }
        c[i].ledCount = max(1, n)
        replaceChain(of: id, with: c)
    }

    /// Lights the strip being set up in red on the real LEDs, the rest of its chain dim white.
    func identify(_ id: UUID?) {
        guard let id, let z = zones.first(where: { $0.id == id }), z.kind == .wled, !z.host.isEmpty else {
            pipeline.identify(host: nil, bytes: [], rgbw: false); return
        }
        let c = chain(of: id)
        let total = c.map { $0.offset + $0.ledCount }.max() ?? 0
        let px = z.rgbw ? 4 : 3
        var bytes = [UInt8](repeating: 0, count: total * px)
        for s in c {
            for i in s.offset..<(s.offset + s.ledCount) {
                let v: [UInt8] = s.id == id ? [255, 0, 0] : [12, 12, 12]
                for k in 0..<3 { bytes[i * px + k] = v[k] }
            }
        }
        pipeline.identify(host: z.host, bytes: bytes, rgbw: z.rgbw)
    }

    /// New zones go along successive walls so the room fills up sensibly.
    private func place(_ z: inout Zone) {
        let spots: [(SIMD3<Float>, SIMD3<Float>)] = [
            (.init(0.1, 0.9, 0.6), .init(0.9, 0.9, 0.6)), (.init(0.05, 0.1, 0.6), .init(0.05, 0.9, 0.6)),
            (.init(0.95, 0.9, 0.6), .init(0.95, 0.1, 0.6)), (.init(0.1, 0.5, 0.98), .init(0.9, 0.5, 0.98)),
            (.init(0.1, 0.1, 0.05), .init(0.9, 0.1, 0.05)),
        ]
        let s = spots[zones.count % spots.count]
        z.start = s.0; z.end = s.1
    }

    func checkDevices() async {
        for z in zones where z.kind == .wled && !z.host.isEmpty {
            do {
                let info = try await WLEDInfo.fetch(host: z.host)
                deviceStatus[z.id] = "✓ \(info.name) — \(info.leds.count) LEDs"
            } catch {
                deviceStatus[z.id] = "✗ injoignable"
            }
        }
    }

    func saveSetup(_ name: String) { if !name.isEmpty { setups[name] = zones } }
    func loadSetup(_ name: String) { if let z = setups[name] { zones = z } }

    // MARK: - Live desk

    func perform(_ a: ShowAction) {
        switch a {
        case .tap: pipeline.analysis { an, t in an.tap(at: t) }
        case .drop:
            pipeline.manual { m, t in m.dropAt = t }
            pipeline.analysis { [weak self] an, _ in
                an.forceDrop()
                let b = Double(an.dropBias)
                DispatchQueue.main.async { self?.dropBias = b }
            }
            pipeline.feedback("manual-drop")
        case .notDrop:
            pipeline.manual { m, _ in m.dropAt = nil }
            pipeline.analysis { [weak self] an, _ in
                an.notADrop()
                let b = Double(an.dropBias)
                DispatchQueue.main.async { self?.dropBias = b }
            }
            pipeline.feedback("not-a-drop")
        case .blackout:
            blackout.toggle()
            let v = blackout
            pipeline.manual { m, _ in m.blackout = v }
        case .strobe:
            strobeHold.toggle()
            let v = strobeHold
            pipeline.manual { m, _ in m.strobeHold = v }
        case .freeze:
            freeze.toggle()
            let v = freeze
            pipeline.manual { m, _ in m.freeze = v }
        case .palette:
            pipeline.manual { m, _ in m.paletteShift += 1 }
        }
    }

    func resetDropBias() {
        dropBias = 1
        pipeline.setDropBias(1)
    }

    func isOn(_ a: ShowAction) -> Bool {
        switch a {
        case .blackout: blackout
        case .strobe: strobeHold
        case .freeze: freeze
        default: false
        }
    }

    func calibrate() async {
        calibrating = true
        defer { calibrating = false }
        let wasSource = source, wasRunning = running
        if running { stop() }
        do {
            try pipeline.startLive(appID: nil, dropBias: Float(dropBias), record: false)   // needs the global tap
            let ms = try await LatencyCalibrator().run(pipeline: pipeline, wledHost: zones.first { $0.kind == .wled && !$0.host.isEmpty }?.host)
            latencyMs = (ms * 1000).rounded()
            status = "Calibration : avance réglée à \(Int(latencyMs)) ms"
        } catch {
            status = error.localizedDescription
        }
        pipeline.stop()
        source = wasSource
        if wasRunning { await start() }
    }

    // MARK: - MIDI / OSC / hotkeys

    func setupControls() {
        midi?.stop(); midi = nil
        osc?.stop(); osc = nil
        hotkeys?.stop(); hotkeys = nil
        if midiEnabled {
            midi = MIDIInput(onNote: { [weak self] n in self?.midiNote(n) },
                             onClockBeat: { [weak self] host, bpm in
                                 self?.pipeline.analysisTime(host: host) { an, t in an.externalBeat(at: t, bpm: bpm) }
                             })
        }
        if oscEnabled, let port = UInt16(exactly: oscPort) {
            do { osc = try OSCServer(port: port) { [weak self] addr, args in self?.oscMessage(addr, args) } } catch {
                status = "OSC : port \(oscPort) indisponible"
            }
        }
        if hotkeysEnabled { hotkeys = HotKeys { [weak self] a in self?.perform(a) } }
    }

    private func midiNote(_ n: Int) {
        if let a = midiLearn {
            midiMap = midiMap.filter { $0.value != a }
            midiMap[n] = a
            midiLearn = nil
        } else if let a = midiMap[n] {
            perform(a)
        }
    }

    /// /show/tap, /show/drop, /show/notDrop, /show/blackout, /show/strobe, /show/freeze, /show/palette,
    /// /show/bpm <f>, /show/brightness <0…1>, /show/start, /show/stop
    private func oscMessage(_ addr: String, _ args: [Float]) {
        let name = addr.split(separator: "/").last.map(String.init) ?? ""
        switch name {
        case "bpm": if let b = args.first { pipeline.analysis { an, t in an.externalBeat(at: t, bpm: Double(b)) } }
        case "brightness": if let b = args.first { brightness = Double(min(1, max(0.05, b))) }
        case "start": if !running { Task { await start() } }
        case "stop": if running { stop() }
        default: if let a = ShowAction(rawValue: name) { perform(a) }
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            status = "Lancement à l'ouverture : \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - Persistence

    private func saveZones() { save(zones, "zones") }

    private func save<T: Encodable>(_ v: T, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: key)
    }

    private func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}

func hexRGB(_ v: UInt32) -> RGB {
    RGB(Float((v >> 16) & 0xFF), Float((v >> 8) & 0xFF), Float(v & 0xFF)) / 255
}

extension RGB {
    var color: Color { Color(red: Double(x), green: Double(y), blue: Double(z)) }
    init(_ c: Color) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        self.init(Float(n.redComponent), Float(n.greenComponent), Float(n.blueComponent))
    }
}
