import Foundation
import ShowCore
#if os(macOS)
import AVFoundation
import AppKit
import QuartzCore
import ServiceManagement
import SwiftUI
#endif

@MainActor
final class ShowController: ObservableObject {
    // Source
    @Published var apps: [AudioApp] = []
    @AppStorage("source") var source = "" { didSet { if running, oldValue != source { Task { await restart() } } } }
    @Published var track: LoadedTrack?
    @Published var loading: Double?

    // Devices
    @Published var zones: [Zone] = [] { didSet { layout = ShowEngine(zones: zones); saveZones(); apply() } }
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
    @AppStorage("turnOffOnStop") var turnOffOnStop = false
    @AppStorage("strobeAmount") var strobeAmount = 0.5 { didSet { apply() } }
    @AppStorage("audioSync") var audioSync = false { didSet { apply() } }
    @AppStorage("useCustomPalette") var useCustomPalette = false { didSet { apply() } }
    @AppStorage("customPalette") var customPaletteHex = "FF0080,FF6A00,FFD000,00E5FF" { didSet { apply() } }
    @AppStorage("useArtwork") var useArtwork = true { didSet { apply() } }
    @AppStorage("recordSessions") var recordSessions = false
    @AppStorage("nightTheme") var nightTheme = true { didSet { apply() } }
    @AppStorage("recognizeTrack") var recognizeTrack = false { didSet { updateNowPlaying() } }
    @AppStorage("trackGenreOnline") var trackGenreOnline = false
    @AppStorage("oscEnabled") var oscEnabled = false { didSet { setupControls() } }
    @AppStorage("oscPort") var oscPort = 9000 { didSet { setupControls() } }
    @AppStorage("hotkeysEnabled") var hotkeysEnabled = true { didSet { setupControls() } }
    @AppStorage("midiEnabled") var midiEnabled = true { didSet { setupControls() } }
    @AppStorage("abletonLink") var abletonLink = true { didSet { setupControls() } }
    #if os(macOS)
    @AppStorage("webRemote") var webRemote = false { didSet { startWeb() } }
    #else
    @AppStorage("webRemote") var webRemote = true { didSet { startWeb() } }   // a server is driven from other devices
    #endif   // control page open to the network
    @AppStorage("webKey") var webKey = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased())
    private var webServer: WebServer?
    private var link: LinkClock?
    @AppStorage("dropBias") var dropBias = 1.0
    /// Room size in metres (width, depth, height): only for drawing the room editor to scale.
    @AppStorage("roomSize") var roomSize = "5,4,2.5"
    /// Interface language ("" = the system's): the page and the app's menus and messages.
    @AppStorage("language") var language = ""
    // DJ library (DJLibrary.swift)
    @AppStorage("libraryFolder") var libraryFolder = ""
    @Published var libraryTracks: [(name: String, bpm: Double, drops: Int)] = []
    @Published var libraryScan: (done: Int, total: Int, name: String)?
    @Published var heardTrack = ""
    var scanTask: Task<Void, Never>?
    @AppStorage("onboarded") var onboarded = false

    // Runtime
    @Published var running = false
    @Published var status = "" { didSet { if !status.isEmpty { Self.log(status) } } }
    @Published var nowPlaying = ""
    private let player = NowPlaying()

    /// ~/Library/Logs/Dropsight.log: what the app told the user, to understand a problem after a party.
    /// Crashes themselves are in ~/Library/Logs/DiagnosticReports (written by macOS).
    static let logURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Dropsight.log")

    static func log(_ line: String) {
        #if !os(macOS)
        print(line)          // the server's log is its output (journalctl, docker logs)
        #else
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
        } else {
            try? Data(text.utf8).write(to: logURL)
        }
        #endif
    }
    @Published var music = MusicState()
    @Published var colors: [RGB] = []
    @Published var history: [HistoryPoint] = []
    @Published var playerTime: Double?
    @Published var playerDuration: Double?
    @Published var blackout = false
    @Published var strobeHold = false
    @Published var freeze = false
    @Published var keepLook = false
    // Manual desk: nil = automatic
    @Published var manualSection: ShowCore.Section? { didSet { manualScene = nil; let v = manualSection; pipeline.manual { m, _ in m.section = v } } }
    @Published var manualHarmony: Harmony? { didSet { let v = manualHarmony; pipeline.manual { m, _ in m.harmony = v } } }
    @Published var playingHarmony = ""
    @Published var manualScene: Int? { didSet { let v = manualScene; pipeline.manual { m, _ in m.scene = v } } }
    @Published var manualLook: Int? { didSet { let v = manualLook; pipeline.manual { m, _ in m.look = v } } }
    @Published var colorStrobe = false { didSet { let v = colorStrobe; pipeline.manual { m, _ in m.colorStrobe = v } } }
    @AppStorage("quantize") var quantize = true { didSet { let v = quantize; pipeline.manual { m, _ in m.quantize = v } } }
    @Published var speed = 1.0 { didSet { let v = speed; pipeline.manual { m, _ in m.speed = v } } }
    @Published var playingScene = ""
    @Published var playingLook = ""
    /// 8 memories of a hand-picked look (moment, scene, colours), recalled with one click.
    @Published var memories: [Memory?] = Array(repeating: nil, count: 8) { didSet { save(memories, "memories") } }
    /// Anything the hand holds right now (the "AUTO" light goes out).
    var manualActive: Bool { manualSection != nil || manualScene != nil || manualLook != nil || blackout || strobeHold || freeze || keepLook || speed != 1 }
    private var dislikedLooks: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "dislikedLooks") ?? [])
    @Published var midiLearn: ShowAction?
    @Published var midiMap: [Int: ShowAction] = [:] { didSet { save(midiMap, "midiMap") } }
    @Published var ccMap: [Int: Fader] = [:] { didSet { save(ccMap, "ccMap") } }
    @Published var faderLearn: Fader?
    @Published var showOnboarding = false
    @Published var calibrating = false
    #if os(macOS)
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    #else
    let launchAtLogin = false        // the server starts with systemd instead
    #endif

    /// Same zone layout as the engine, for previews and the 3D room (positions, ranges). Rebuilt only when zones change.
    private(set) var layout = ShowEngine(zones: [])

    lazy var pipeline = ShowPipeline { [weak self] s in self?.receive(s) }
    #if os(macOS)
    private var midi: MIDIInput?
    private var hotkeys: HotKeys?
    #endif
    private var monitor: Task<Void, Never>?
    private var osc: OSCServer?
    private var warnedSilence = false

    init() {
        zones = load("zones") ?? []
        setups = load("setups") ?? [:]
        ccMap = load("ccMap") ?? [:]
        memories = load("memories") ?? memories
        let q = quantize; pipeline.manual { m, _ in m.quantize = q }
        var map: [Int: ShowAction] = load("midiMap") ?? [:]
        // Actions added in later versions get the first free pad from note 36
        for a in ShowAction.allCases where !map.values.contains(a) {
            if let n = (36...127).first(where: { map[$0] == nil }) { map[n] = a }
        }
        midiMap = map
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
        layout = ShowEngine(zones: zones)          // property observers don't run in init
        apply()
        webKey = webKey            // keep the key drawn at first launch: the phone link must not change at every launch
        setupControls()
        startWeb()
        scanLibrary()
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
        s.dislikedLooks = dislikedLooks
        s.strobe = Float(strobeAmount)
        s.customPalette = useCustomPalette ? customPalette : nil
        s.artworkPalette = useArtwork && source == "file" ? track?.palette : nil
        s.setTheme = nightTheme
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

    #if !os(macOS)
    func chooseFile() { status = tr("Lecture de fichier pas encore disponible sur le serveur") }
    func loadDemo() { chooseFile() }
    #else
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        // Not runModal: it would freeze the app (and the control page's server) while the panel is open
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.loadFile(url) }
        }
    }

    /// Built-in demo DJ set (synthetic): try the effects and the strip setup without music.
    func loadDemo() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Démo DJ set.wav")
        do {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
            let samples = DemoSet.render(sampleRate: 48000)
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
            buf.frameLength = buf.frameCapacity
            samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            let f = try AVAudioFile(forWriting: url, settings: fmt.settings)
            try f.write(from: buf)
        } catch {
            status = tr("Démo impossible : %@", error.localizedDescription); return
        }
        loadFile(url)
    }

    private func loadFile(_ url: URL) {
        loading = 0
        status = tr("Analyse complète du morceau…")
        Task {
            do {
                let t = try await TrackLoader.load(url) { p in Task { @MainActor in self.loading = p } }
                track = t
                source = "file"
                status = tr("Morceau analysé : %@", tr(t.timeline.states.filter { $0.section == .drop }.isEmpty ? "aucun drop" : "drops repérés à l'avance"))
                apply()
            } catch {
                status = tr("Lecture impossible : %@", error.localizedDescription)
            }
            loading = nil
        }
    }
    #endif

    // MARK: - Run

    func toggle() async {
        if running { stop() } else { await start() }
    }

    func start() async {
        apply()
        do {
            if source == "file" {
                guard let track else { status = tr("Choisis d'abord un fichier audio."); return }
                try pipeline.startFile(track, record: recordSessions)
            } else {
                try pipeline.startLive(appID: source.isEmpty ? nil : source, dropBias: Float(dropBias), record: recordSessions)
            }
            running = true
            updateNowPlaying()
            monitorNetwork()
            warnedSilence = false
            status = tr("Show en cours")
        } catch {
            status = error.localizedDescription
        }
    }

    /// `off`: the WLEDs are switched off too, whatever the "turn off on stop" setting says.
    func stop(off: Bool = false) {
        pipeline.stop()
        monitor?.cancel()
        // Hand the LEDs back at once instead of WLED's ~2.5 s realtime timeout
        let json = turnOffOnStop || off ? #"{"live":false,"on":false}"# : #"{"live":false}"#
        for host in Set(zones.filter { $0.kind == .wled && !$0.host.isEmpty }.map(\.host)) {
            Task { await WLEDInfo.setState(host: host, json) }
        }
        running = false
        updateNowPlaying()
        status = tr("Show arrêté")
    }

    private func restart() async { stop(); await start() }

    /// Live show + option on: follow the track playing in Spotify / Music (and look up its genre if allowed).
    func updateNowPlaying() {
        guard recognizeTrack, running, source != "file" else { player.stop(); nowPlaying = ""; return }
        player.onChange = { [weak self] t in
            guard let self else { return }
            nowPlaying = "\(t.title) — \(t.artist)"
            Self.log("Morceau : \(nowPlaying)")
            // a stable seed (String.hashValue changes every launch): the same song gets the same cues every night
            let seed = Int((t.title + t.artist).utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 } % 1000)
            // the Music app knows the genre locally; otherwise ask Deezer if allowed
            let local = NowPlaying.styleFor(t.genre)
            pipeline.trackChanged(seed: seed, style: local)
            if let local { nowPlaying += " · \(local)" }
            guard local == nil, trackGenreOnline else { return }
            Task {
                let style = await NowPlaying.style(of: t)
                guard self.player.current == t, let style else { return }
                self.nowPlaying = "\(t.title) — \(t.artist) · \(style)"
                self.pipeline.trackChanged(seed: seed, style: style)
            }
        }
        player.start()
    }

    private func receive(_ s: Snapshot) {
        music = s.state
        colors = s.colors
        if playingScene != s.scene { playingScene = s.scene }
        if playingLook != s.look { playingLook = s.look }
        if playingHarmony != s.harmony { playingHarmony = s.harmony }
        if heardTrack != s.heardTrack { heardTrack = s.heardTrack }
        playerTime = s.playerTime
        playerDuration = s.playerDuration
        if s.dislikedLooks != dislikedLooks {
            dislikedLooks = s.dislikedLooks
            UserDefaults.standard.set(Array(dislikedLooks), forKey: "dislikedLooks")
        }
        history.append(HistoryPoint(t: CACurrentMediaTime(), level: s.state.level, bpm: s.state.bpm, section: s.state.section))
        if history.count > 1800 { history.removeFirst(history.count - 1800) }
        // Only pure digital silence since the start, while an app plays = the audio permission is missing.
        // (A few silent seconds once sound came through are just a pause: no warning.)
        if s.silentInput > 8, !s.heard, !warnedSilence, source != "file", apps.contains(where: \.playing) {
            warnedSilence = true
            status = tr("Aucun son reçu : autorise Dropsight dans Réglages Système › Confidentialité › Enregistrement audio.")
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

    func chain(of id: UUID) -> [Zone] { zones.chain(of: id) }
    func replaceChain(of id: UUID, with strips: [Zone]) { zones = zones.replacingChain(of: id, with: strips) }
    func setStripCount(_ n: Int, of id: UUID) { zones = zones.settingStripCount(n, of: id) }
    func setLEDs(_ n: Int, of id: UUID) { zones = zones.settingLEDs(n, of: id) }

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

    /// Reachability, round-trip time, Wi-Fi signal and power limit of every WLED. Returns the worst round trip (s).
    @discardableResult
    func checkDevices() async -> Double {
        var worst = 0.0
        for host in Set(zones.filter { $0.kind == .wled && !$0.host.isEmpty }.map(\.host)) {
            let t0 = CACurrentMediaTime()
            let text: String
            do {
                let info = try await WLEDInfo.fetch(host: host)
                let rtt = CACurrentMediaTime() - t0
                worst = max(worst, rtt)
                var parts = ["✓ \(info.name)", "\(Int(rtt * 1000)) ms"]
                if let s = info.wifi?.signal { parts.append("Wi-Fi \(s) %") }
                if let p = info.leds.maxpwr, p > 0 { parts.append(tr("limite %@ A", String(format: "%.1f", Double(p) / 1000))) }
                if rtt > 0.06 { parts.append(tr("réseau lent : 30 images/s")) }
                text = parts.joined(separator: " · ")
            } catch {
                worst = .infinity
                text = "✗ " + tr("injoignable")
            }
            for z in zones where z.host == host { deviceStatus[z.id] = text }
        }
        return worst
    }

    /// While the show runs: checks the network every 5 s and drops to 30 fps if the Wi-Fi is slow.
    private func monitorNetwork() {
        monitor?.cancel()
        monitor = Task { [weak self] in
            while !Task.isCancelled, let self, self.running {
                let rtt = await self.checkDevices()
                self.pipeline.setFPS(rtt > 0.06 ? 30 : 60)
                try? await Task.sleep(for: .seconds(5))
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
        case .keepLook:
            keepLook.toggle()
            let v = keepLook
            pipeline.manual { m, _ in m.lockLook = v }
        case .flash: pipeline.manual { m, t in m.flashAt = t }
        case .reset:     // everything as when the app opens: show stopped, lights off, nothing held by hand
            perform(.auto)
            manualScene = nil
            pipeline.manual { m, _ in m.dropAt = nil; m.megaAt = nil; m.flashAt = nil; m.paletteShift = 0 }
            stop(off: true)
        case .mega: pipeline.manual { m, t in m.dropAt = t; m.megaAt = t }
        case .auto:
            manualSection = nil; manualLook = nil; manualHarmony = nil; speed = 1
            for a in [ShowAction.blackout, .strobe, .freeze, .keepLook] where isOn(a) { perform(a) }
        }
    }

    /// Scene pad / number key: the scene of the current moment, or back to auto when it is already the one held.
    func toggleScene(_ i: Int) {
        guard ShowEngine.sceneNames(manualSection ?? music.section).indices.contains(i) else { return }
        manualScene = manualScene == i ? nil : i
    }

    /// ← / →: the scene before or after the one playing.
    func stepScene(_ d: Int) {
        let section = manualSection ?? music.section, n = ShowEngine.sceneNames(section).count
        guard n > 0 else { return }
        let cur = manualScene ?? ShowEngine.sceneIndex(section, playing: playingScene) ?? (d > 0 ? -1 : 0)
        manualScene = ((cur + d) % n + n) % n
    }

    /// Held pads and keys: on while pressed (blackout, strobe, freeze).
    func hold(_ a: ShowAction, _ on: Bool) { if isOn(a) != on { perform(a) } }

    func store(memory i: Int) {
        let names = ShowEngine.sceneNames(manualSection ?? music.section)
        memories[i] = Memory(section: manualSection ?? (manualScene != nil ? music.section : nil), scene: manualScene, look: manualLook,
                             name: manualScene.flatMap { names.indices.contains($0) ? names[$0] : nil } ?? manualSection?.rawValue ?? "Auto")
    }

    func recall(memory i: Int) {
        guard let m = memories[i] else { return }
        manualSection = m.section; manualScene = m.scene; manualLook = m.look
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
        case .keepLook: keepLook
        default: false
        }
    }

    func calibrate() async {
        calibrating = true
        defer { calibrating = false }
        let wasSource = source, wasRunning = running
        if running { stop() }
        do {
            #if !os(macOS)
            throw ShowError("Calibration par le micro : seulement sur Mac")
            #else
            try pipeline.startLive(appID: nil, dropBias: Float(dropBias), record: false)   // needs the global tap
            let ms = try await LatencyCalibrator().run(pipeline: pipeline, wledHost: zones.first { $0.kind == .wled && !$0.host.isEmpty }?.host)
            latencyMs = (ms * 1000).rounded()
            status = tr("Calibration : avance réglée à %@ ms", Int(latencyMs))
            #endif
        } catch {
            status = error.localizedDescription
        }
        pipeline.stop()
        source = wasSource
        if wasRunning { await start() }
    }

    // MARK: - MIDI / OSC / hotkeys

    func setupControls() {
        #if os(macOS)
        midi?.stop(); midi = nil
        hotkeys?.stop(); hotkeys = nil
        #endif
        osc?.stop(); osc = nil
        if abletonLink != (link != nil) { link = abletonLink ? LinkClock() : nil; pipeline.setLink(link) }
        #if os(macOS)
        if midiEnabled {
            midi = MIDIInput(onNote: { [weak self] n in self?.midiNote(n) },
                             onClockBeat: { [weak self] host, bpm in
                                 self?.pipeline.analysisTime(host: host) { an, t in an.externalBeat(at: t, bpm: bpm) }
                             })
            midi?.onCC = { [weak self] cc, v in self?.midiCC(cc, v) ?? false }
        }
        if hotkeysEnabled { hotkeys = HotKeys { [weak self] a in self?.perform(a) } }
        #endif
        if oscEnabled, let port = UInt16(exactly: oscPort) {
            do { osc = try OSCServer(port: port) { [weak self] addr, args in self?.oscMessage(addr, args) } } catch {
                status = tr("OSC : port %@ indisponible", oscPort)
            }
        }
    }

    func fader(_ f: Fader) -> Binding<Double> {
        switch f {
        case .intensity: Binding(get: { self.brightness }, set: { self.brightness = min(1, max(0.05, $0)) })
        case .darkness: Binding(get: { self.darkness }, set: { self.darkness = $0 })
        case .strobe: Binding(get: { self.strobeAmount }, set: { self.strobeAmount = $0 })
        }
    }

    /// The ambiance whose values are all in place (nil once a fader moved away from it).
    var ambiance: Ambiance? {
        Ambiance.allCases.first {
            let v = $0.values
            return abs(darkness - v.darkness) < 0.01 && profile == v.profile && abs(brightness - v.brightness) < 0.01 && abs(strobeAmount - v.strobe) < 0.01
        }
    }

    func setAmbiance(_ a: Ambiance) {
        let v = a.values
        darkness = v.darkness; profile = v.profile; brightness = v.brightness; strobeAmount = v.strobe
    }

    private func midiCC(_ cc: Int, _ v: Int) -> Bool {
        if let f = faderLearn {
            ccMap = ccMap.filter { $0.value != f }
            ccMap[cc] = f
            faderLearn = nil
            return true
        }
        guard let f = ccMap[cc] else { return false }
        fader(f).wrappedValue = Double(v) / 127
        return true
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

    /// Static files of the page: in the app's Resources, or `Web/` of the repo when run with `swift run`.
    nonisolated static let webDir: URL = {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Web"), FileManager.default.fileExists(atPath: r.path) { return r }
        #if !os(macOS)
        // the server: DROPSIGHT_WEB, or installed next to the binary or in ../share/dropsight
        let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: "/proc/self/exe")).resolvingSymlinksInPath().deletingLastPathComponent()
        let found = [ProcessInfo.processInfo.environment["DROPSIGHT_WEB"].map { URL(fileURLWithPath: $0) },
                     exe.appendingPathComponent("Web"), exe.appendingPathComponent("../share/dropsight/Web").standardizedFileURL]
            .compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("index.html").path) }
        if let found { return found }
        #endif
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Web")
    }()

    /// The control page (the main window shows it; a phone on the Wi-Fi too when `webRemote`).
    func startWeb() {
        webServer = nil
        do {
            webServer = try WebServer(remote: webRemote, key: webKey, webDir: Self.webDir) { [weak self] method, path, body, reply in
                Task { @MainActor in
                    guard let self else { return reply(503, "text/plain", Data()) }
                    let (status, data) = self.web(method, path, body)
                    reply(status, "application/json", data)
                }
            }
        } catch {
            status = tr("Page de contrôle : port %@ indisponible", WebServer.port)
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        #if os(macOS)
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            status = tr("Lancement à l'ouverture : %@", error.localizedDescription)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        #endif
    }

    // MARK: - Persistence

    #if os(macOS)
    /// The app was "wLED Music Show" (com.wledmusicshow.app) until 2.0: its settings and its data folder (analysed
    /// library, recorded sessions) come along once, at the first launch under the new name.
    nonisolated static func migrateFromOldName() {
        let d = UserDefaults.standard
        if d.object(forKey: "migratedFromOldName") == nil {
            for (k, v) in d.persistentDomain(forName: "com.wledmusicshow.app") ?? [:] where d.object(forKey: k) == nil { d.set(v, forKey: k) }
            d.set(true, forKey: "migratedFromOldName")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = support.appendingPathComponent("wLED Music Show"), new = support.appendingPathComponent("Dropsight")
        if !FileManager.default.fileExists(atPath: new.path) { try? FileManager.default.moveItem(at: old, to: new) }
    }
    #endif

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

/// One point of the analysis chart (Analyse tab).
struct HistoryPoint {
    let t: Double
    let level: Float
    let bpm: Double
    let section: ShowCore.Section
}

struct Memory: Codable, Equatable {
    var section: ShowCore.Section?
    var scene: Int?
    var look: Int?
    var name: String
}
