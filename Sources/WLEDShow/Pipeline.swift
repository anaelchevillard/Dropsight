import AVFoundation
import Network
import os
import QuartzCore
import ShowCore
import SoundAnalysis

struct Snapshot {
    var state: MusicState
    var colors: [RGB]
    var silentInput: Double        // seconds of pure digital silence from the tap (= permission missing?)
    var heard: Bool                // any real sound since the start
    var playerTime: Double?
    var playerDuration: Double?
    var dislikedLooks: Set<String>
    var scene = ""                 // engine's scene playing ("anim/twist") and colour look
    var look = ""
    var heardTrack = ""            // DJ library: the track recognised by its sound
    var harmony = ""               // colour harmony playing
}

/// Audio → analyzer (or pre-analyzed timeline) → show engine → WLED / Art-Net / sACN, all on one serial queue.
final class ShowPipeline: @unchecked Sendable {  // every mutable field is only touched on `q`
    let q = DispatchQueue(label: "show", qos: .userInteractive)
    private(set) var analyzer = MusicAnalyzer()
    private let engine = ShowEngine(zones: [])
    private lazy var outputs = OutputHub(queue: q)
    private let tap = AudioTap()
    private var timer: DispatchSourceTimer?
    private var identifyTimer: DispatchSourceTimer?
    private var syncT = 0.0, syncWall = 0.0, tick = 0
    private var latency = 0.0
    private var audioSync = false
    private var zones: [Zone] = []
    private var timeline: Timeline?
    private var player: AVAudioPlayer?
    private var vocal: VocalDetector?
    private var recorder: SessionRecorder?
    private var lastBeat = 0
    private var zeroSince: Double?
    private var heard = false          // a real (non-zero) sample came through since the start
    private var calibration: [Double]?
    private var lastLoud = 0.0
    // Beat This! model: re-anchors the live beat grid every 2 s from the last 30 s heard, on its own queue
    private static let net = BeatThis()
    private var follower: NeuralFollower?
    private let neuralQ = DispatchQueue(label: "neural-beats", qos: .userInitiated)
    private var neuralBusy = false, lastNeural = -10.0
    private var link: LinkClock?    // Link beats win over the neural ones
    func setLink(_ l: LinkClock?) { q.async { [self] in link = l } }
    private var linked = false
    // Discogs-EffNet, every 5 s on the last 5 s: style averaged since the track began, and its fingerprint to hear
    // track changes the analyzer misses (same key, same tempo: DJ blends, playlist crossfades)
    private static let styleNet = StyleNet()
    private var styleAvg: [Float] = [], styleN = 0, styleTrack = -1, lastStyle = -10.0, trackPrint = TrackPrint()
    private var styleBusy = false, styleTop = ""
    // DJ library: what plays is recognised by its sound every 4 s; the file analysis then gives sections and drops
    private var library: LibraryIndex?
    private var recognised: (m: LibraryIndex.Match, at: Double, trackID: Int)?   // trackID: the analyzer's, when heard
    private var libBusy = false, lastLib = -10.0
    private let libQ = DispatchQueue(label: "library", qos: .utility)
    func setLibrary(_ l: LibraryIndex?) { q.async { [self] in library = l; recognised = nil } }
    private let signposter = OSSignposter(subsystem: "com.wledmusicshow.app", category: "show")
    private let onUpdate: (Snapshot) -> Void

    init(onUpdate: @escaping (Snapshot) -> Void) { self.onUpdate = onUpdate }

    func configure(zones z: [Zone], settings: EngineSettings, latencyMs: Double, audioSync sync: Bool) {
        q.async { [self] in
            if z != zones {
                zones = z
                engine.setZones(z)
                outputs.reset()
            }
            engine.settings = settings
            latency = latencyMs / 1000
            audioSync = sync
        }
    }

    func manual(_ f: @escaping (inout ManualState, Double) -> Void) {
        q.async { [self] in f(&engine.manual, currentTime()) }
    }

    /// Runs `f` with the analyzer and the current analyzer time.
    func analysis(_ f: @escaping (MusicAnalyzer, Double) -> Void) {
        q.async { [self] in f(analyzer, currentTime()) }
    }

    /// Converts a host time (seconds) to analyzer time.
    func analysisTime(host: Double, _ f: @escaping (MusicAnalyzer, Double) -> Void) {
        q.async { [self] in f(analyzer, syncT + (host - syncWall)) }
    }

    /// Strip setup: lights one strip of a WLED in red (the rest dim) until called with nil.
    func identify(host: String?, bytes: [UInt8], rgbw: Bool) {
        q.async { [self] in
            identifyTimer?.cancel(); identifyTimer = nil
            outputs.identifyHost = host
            guard let host else { return }
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now(), repeating: 0.2)     // WLED drops realtime data after ~2.5 s without frames
            t.setEventHandler { [weak self] in self?.outputs.sendRaw(host: host, bytes: bytes, rgbw: rgbw) }
            t.resume()
            identifyTimer = t
        }
    }

    /// The player changed track (live mode): a new track for the analysis, same song = same seed.
    func trackChanged(seed: Int, style: String?) { q.async { [self] in if timeline == nil { analyzer.trackChanged(seed: seed, style: style) } } }

    func setDropBias(_ b: Float) { q.async { [self] in analyzer.dropBias = b } }

    func feedback(_ event: String) { q.async { [self] in recorder?.event(event, analyzer.state) } }

    // MARK: - Start / stop

    func startLive(appID: String?, dropBias: Float, record: Bool) throws {
        stop()
        try tap.start(appID: appID, queue: q) { [weak self] s, host in self?.feed(s, host: hostSeconds(host)) }
        let sr = tap.sampleRate
        q.sync {
            analyzer = MusicAnalyzer(sampleRate: sr)
            analyzer.dropBias = dropBias
            follower = Self.net.map { NeuralFollower(net: $0, sampleRate: sr) }
            if Self.net == nil { DispatchQueue.main.async { ShowController.log("Modèle Beat This! introuvable : tempo sans IA") } }
            neuralBusy = false; lastNeural = -10
            styleBusy = false; lastStyle = -10; styleTrack = -1; trackPrint.reset()
            vocal = VocalDetector(sampleRate: sr) { [weak self] v in self?.q.async { self?.analyzer.vocals = v } }
            recorder = record ? SessionRecorder(audioSampleRate: sr) : nil
            syncWall = CACurrentMediaTime()
            startTimer()
        }
    }

    func startFile(_ track: LoadedTrack, record: Bool) throws {
        stop()
        let p = try AVAudioPlayer(contentsOf: track.url)
        q.sync {
            timeline = track.timeline
            recorder = record ? SessionRecorder() : nil
            player = p
            p.prepareToPlay()
            p.play()
            startTimer()
        }
    }

    func stop() {
        tap.stop()
        q.sync {
            timer?.cancel(); timer = nil
            follower = nil
            player?.stop(); player = nil
            recorder?.finish()
            timeline = nil; vocal = nil; recorder = nil; zeroSince = nil; heard = false
        }
    }

    private var lastTrack = 0
    private var heardName = ""
    private var fps = 60.0

    /// 30 fps when the Wi-Fi struggles: fewer packets, fewer late frames.
    func setFPS(_ f: Double) {
        q.async { [self] in
            guard f != fps else { return }
            fps = f
            if timer != nil { timer?.cancel(); startTimer() }
        }
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: q)
        t.schedule(deadline: .now(), repeating: 1.0 / fps, leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.renderFrame() }
        t.resume()
        timer = t
    }

    // MARK: - Calibration support

    func beginCalibration() { q.async { [self] in calibration = [] } }

    /// Host times (s) of loud clicks seen by the tap since `beginCalibration`.
    func endCalibration() -> [Double] {
        q.sync { defer { calibration = nil }; return calibration ?? [] }
    }

    // MARK: - Per buffer / per frame

    private func currentTime() -> Double {
        if let p = player { return p.currentTime }
        return syncT + (CACurrentMediaTime() - syncWall)
    }

    private func feed(_ samples: [Float], host: Double) {
        let sr = tap.sampleRate
        if samples.allSatisfy({ $0 == 0 }) { zeroSince = zeroSince ?? host } else { zeroSince = nil; heard = true }
        if calibration != nil {
            for (i, x) in samples.enumerated() where abs(x) > 0.2 {
                let t = host + Double(i) / sr
                if t - lastLoud > 0.3 { calibration?.append(t) }
                lastLoud = t
            }
        }
        let id = signposter.beginInterval("analyze")
        analyzer.process(samples)
        signposter.endInterval("analyze", id)
        let lg = link?.grid(host: host + Double(samples.count) / sr, analyzerTime: analyzer.state.time)
        if (lg != nil) != linked {
            linked = lg != nil
            let line = linked ? "Ableton Link : tempo et temps suivis depuis le logiciel DJ" : "Ableton Link : plus de logiciel DJ connecté"
            DispatchQueue.main.async { ShowController.log(line) }
        }
        if let lg { analyzer.applyGrid(lg, hold: 1, source: "Link") }
        if let f = follower {
            f.push(samples)
            let now = analyzer.state.time
            if now - lastNeural >= 2, !neuralBusy {
                neuralBusy = true; lastNeural = now
                let w = f.snapshot(), a = analyzer
                neuralQ.async { [weak self] in
                    let g = f.grid(window: w, endTime: now)
                    self?.q.async {
                        guard let self else { return }
                        if let g, a === self.analyzer, !self.linked { a.applyGrid(g) }
                        self.neuralBusy = false
                    }
                }
            }
        }
        if let f = follower { listenStyle(f); listenLibrary(f) }
        recorder?.audio(samples)
        vocal?.feed(samples)
        syncT = analyzer.state.time
        syncWall = host + Double(samples.count) / sr
    }

    private func listenStyle(_ f: NeuralFollower) {
        guard let net = Self.styleNet else { return }
        let now = analyzer.state.time, sr = tap.sampleRate
        if analyzer.state.trackID != styleTrack {      // new track: forget the old one's style
            styleTrack = analyzer.state.trackID; styleAvg = []; styleN = 0; trackPrint.reset()
            analyzer.netStyle = nil
        }
        guard now - lastStyle >= TrackPrint.every, !styleBusy else { return }
        styleBusy = true; lastStyle = now
        let w = Array(f.snapshot().suffix(Int(sr * TrackPrint.every))), a = analyzer, track = styleTrack
        neuralQ.async { [weak self] in
            let r = net.listen(samples: BeatThis.resample(w, from: sr, to: StyleNet.sampleRate))
            self?.q.async {
                guard let self else { return }
                self.styleBusy = false
                guard let r, a === self.analyzer, track == self.styleTrack else { return }
                if self.trackPrint.add(r.embedding, at: now) {
                    a.trackHeard()
                    self.styleTrack = a.state.trackID; self.styleAvg = []; self.styleN = 0; a.netStyle = nil
                    DispatchQueue.main.async { ShowController.log("Nouveau morceau entendu par l'IA (empreinte du son)") }
                }
                self.styleAvg = self.styleN == 0 ? r.styles : zip(self.styleAvg, r.styles).map { ($0 * Float(self.styleN) + $1) / Float(self.styleN + 1) }
                self.styleN += 1
                guard self.styleN >= 2 else { return }      // 10 s heard before deciding a style
                let st = net.style(self.styleAvg)
                a.netStyle = st.style
                if st.top != self.styleTop {
                    self.styleTop = st.top
                    let line = String(format: "Style entendu par l'IA : %@ (%.0f %%) → %@", st.top, st.score * 100, st.style ?? "style d'après le tempo")
                    DispatchQueue.main.async { ShowController.log(line) }
                }
            }
        }
    }

    private func listenLibrary(_ f: NeuralFollower) {
        let now = analyzer.state.time, sr = tap.sampleRate
        guard let lib = library, !libBusy, now - lastLib >= 4 else { return }
        let w = Array(f.snapshot().suffix(Int(sr * 10))), bpm = analyzer.state.bpm, a = analyzer, id = analyzer.state.trackID
        guard w.count >= Int(sr * 8) else { return }
        libBusy = true; lastLib = now
        libQ.async { [weak self] in
            let m = lib.match(BeatThis.resample(w, from: sr, to: AudioPrint.sampleRate), bpm: bpm)
            self?.q.async {
                guard let self else { return }
                self.libBusy = false
                guard a === self.analyzer else { return }
                if let m {
                    if m.track != self.recognised?.m.track {
                        let line = String(format: "Morceau reconnu dans la bibliothèque : %@", lib.tracks[m.track].name)
                        DispatchQueue.main.async { ShowController.log(line) }
                    }
                    self.recognised = (m, now, id)
                } else if let h = self.recognised, now - h.at > 10 { self.recognised = nil }   // not heard for 10 s: gone
            }
        }
    }

    private func renderFrame() {
        let id = signposter.beginInterval("render")
        defer { signposter.endInterval("render", id) }
        let now = CACurrentMediaTime()
        var st: MusicState
        let t: Double
        if let tl = timeline, let p = player {
            t = p.currentTime + latency
            st = tl.state(at: t)
            if !p.isPlaying { st.section = .silence }
        } else {
            st = analyzer.output
            // until the analyzer hears another track: the DJ moved on, maybe to one the library doesn't have
            if let h = recognised, h.trackID != st.trackID { recognised = nil }
            if let h = recognised, let lib = library, st.section != .silence {
                let tr = lib.tracks[h.m.track], pos = h.m.time + (st.time - h.at) * h.m.rate
                if pos < tr.duration { tr.apply(to: &st, at: pos, rate: h.m.rate); heardName = tr.name } else { heardName = "" }
            } else { heardName = "" }
            if now - syncWall > 1 { st.section = .silence }   // app paused: no more buffers
            t = syncT + (now - syncWall) + latency
        }
        let colors = engine.render(st, at: t)
        outputs.send(engine: engine, colors: colors, state: st, audioSync: audioSync, peak: t - st.lastKick < 0.05)
        if st.beatCount != lastBeat { recorder?.beat(st); lastBeat = st.beatCount }
        if st.trackID != lastTrack {     // in the log, to check track changes against what was really playing
            if st.trackID > lastTrack {
                let line = String(format: "Nouveau morceau détecté (n°%d) à %.0f s", st.trackID, st.time)
                DispatchQueue.main.async { ShowController.log(line) }
            }
            lastTrack = st.trackID
        }
        tick += 1
        if tick % 4 == 0 {
            let snap = Snapshot(state: st, colors: colors, silentInput: zeroSince.map { now - $0 } ?? 0, heard: heard,
                                playerTime: player?.currentTime, playerDuration: player?.duration,
                                dislikedLooks: engine.settings.dislikedLooks, scene: engine.info.scene, look: engine.info.look,
                                heardTrack: heardName, harmony: engine.info.harmony)
            let cb = onUpdate
            DispatchQueue.main.async { cb(snap) }
        }
    }
}

// MARK: - Outputs

final class OutputHub {
    private let q: DispatchQueue
    private var conns: [String: NWConnection] = [:]
    private var seq: UInt8 = 0, dmxSeq: UInt8 = 0, syncCounter: UInt8 = 0, frame = 0
    var identifyHost: String?      // being set up: the show leaves it alone

    func sendRaw(host: String, bytes: [UInt8], rgbw: Bool) {
        seq = seq % 15 + 1
        guard let c = conn(host, DDP.port) else { return }
        for p in DDP.packets(bytes, sequence: seq, rgbw: rgbw, pixelOffset: 0) { c.send(content: p, completion: .idempotent) }
    }
    private let cid = UUID()

    init(queue: DispatchQueue) { q = queue }

    private func conn(_ host: String, _ port: UInt16) -> NWConnection? {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let p = NWEndpoint.Port(rawValue: port) else { return nil }
        let key = "\(host):\(port)"
        if let c = conns[key] { return c }
        let c = NWConnection(host: .init(host), port: p, using: .udp)
        c.start(queue: q)
        conns[key] = c
        return c
    }

    func reset() {
        conns.values.forEach { $0.cancel() }
        conns = [:]
    }

    func send(engine: ShowEngine, colors: [RGB], state: MusicState, audioSync: Bool, peak: Bool) {
        seq = seq % 15 + 1
        dmxSeq = dmxSeq &+ 1
        frame += 1
        var universes: [String: (kind: OutputKind, host: String, universe: Int, data: [UInt8])] = [:]
        let info = engine.info
        for (i, z) in engine.zones.enumerated() {
            let bytes = engine.bytes(zone: i, from: colors)
            switch z.kind {
            case .wled:
                guard z.host != identifyHost, let c = conn(z.host, DDP.port) else { continue }
                for p in DDP.packets(bytes, sequence: seq, rgbw: z.rgbw, pixelOffset: z.offset) {
                    c.send(content: p, completion: .idempotent)
                }
            case .artnet, .sacn:
                let layout = Array(z.layout.uppercased())
                let stride = z.rgbw ? 4 : 3
                for f in 0..<(bytes.count / stride) {
                    for (j, ch) in layout.enumerated() {
                        let v: UInt8 = switch ch {
                        case "R": bytes[f * stride]
                        case "G": bytes[f * stride + 1]
                        case "B": bytes[f * stride + 2]
                        case "W": z.rgbw ? bytes[f * stride + 3] : 0
                        case "D": 255
                        case "S": info.strobe ? 230 : 0
                        case "P": UInt8(info.pan * 255)
                        case "T": UInt8(info.tilt * 255)
                        case "F": info.fog ? 255 : 0
                        default: 0
                        }
                        let abs = z.startChannel - 1 + f * layout.count + j
                        let uni = z.universe + abs / 512
                        let key = "\(z.kind.rawValue)|\(z.host)|\(uni)"
                        var u = universes[key] ?? (z.kind, z.host, uni, [UInt8](repeating: 0, count: 512))
                        u.data[abs % 512] = v
                        universes[key] = u
                    }
                }
            }
        }
        for u in universes.values {
            if u.kind == .artnet {
                conn(u.host, ArtNet.port)?.send(content: ArtNet.dmx(universe: u.universe, sequence: dmxSeq, data: u.data), completion: .idempotent)
            } else {
                conn(u.host, SACN.port)?.send(content: SACN.dmx(universe: u.universe, sequence: dmxSeq, data: u.data, cid: cid), completion: .idempotent)
            }
        }
        if audioSync, frame % 2 == 0, let c = conn(WLEDAudioSync.group, WLEDAudioSync.port) {
            syncCounter = syncCounter &+ 1
            c.send(content: WLEDAudioSync.packet(state, counter: syncCounter, peak: peak), completion: .idempotent)
        }
    }
}

// MARK: - Vocals (Apple SoundAnalysis built-in classifier)

final class VocalDetector: NSObject, SNResultsObserving {
    private let analyzer: SNAudioStreamAnalyzer
    private let format: AVAudioFormat
    private let q = DispatchQueue(label: "vocals", qos: .utility)
    private var pos: AVAudioFramePosition = 0
    private let onValue: (Float) -> Void

    init?(sampleRate: Double, onValue: @escaping (Float) -> Void) {
        guard let f = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let req = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return nil }
        format = f
        analyzer = SNAudioStreamAnalyzer(format: f)
        self.onValue = onValue
        super.init()
        guard (try? analyzer.add(req, withObserver: self)) != nil else { return nil }
    }

    func feed(_ s: [Float]) {
        q.async { [self] in
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(s.count)) else { return }
            buf.frameLength = AVAudioFrameCount(s.count)
            s.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
            analyzer.analyze(buf, atAudioFramePosition: pos)
            pos += AVAudioFramePosition(s.count)
        }
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        onValue(Float(r.classification(forIdentifier: "singing")?.confidence ?? 0))
    }
}

// MARK: - Session recording (to tune the analysis on real tracks)

/// Session log (.jsonl). Live sessions also keep the audio (.caf) and the desk feedback as `.labels`
/// (`<seconds> drop|notdrop`), so `ShowEval` can score the detection on real sets.
final class SessionRecorder {
    private let fh: FileHandle?
    private var labels: FileHandle?
    private var file: AVAudioFile?
    private var format: AVAudioFormat?
    let url: URL

    convenience init(audioSampleRate sr: Double) {
        self.init()
        let base = url.deletingPathExtension()
        let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
        // 16-bit PCM CAF: readable even if the app is quit mid-recording (AAC in CAF or .m4a needs closing:
        // every session recorded that way was lost). ~350 MB per hour at 48 kHz.
        let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr, AVNumberOfChannelsKey: 1,
                                  AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        file = try? AVAudioFile(forWriting: base.appendingPathExtension("caf"), settings: pcm,
                                commonFormat: .pcmFormatFloat32, interleaved: false)
        format = fmt
        let l = base.appendingPathExtension("labels")
        FileManager.default.createFile(atPath: l.path, contents: nil)
        labels = try? FileHandle(forWritingTo: l)
    }

    private let encoder = DispatchQueue(label: "session-audio", qos: .utility)

    /// Disk writes run off the show queue so a slow encoder never delays a light frame.
    func audio(_ samples: [Float]) {
        guard let file, let format, !samples.isEmpty,
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        b.frameLength = b.frameCapacity
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        encoder.async { try? file.write(from: b) }
    }

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wLED Music Show/Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        url = dir.appendingPathComponent("\(f.string(from: Date())).jsonl")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        fh = try? FileHandle(forWritingTo: url)
    }

    /// Flushes and closes the audio file (pending encodes first).
    func finish() {
        encoder.sync {
            if #available(macOS 15, *) { file?.close() }
            file = nil
        }
    }

    deinit { try? fh?.close(); try? labels?.close() }

    private func write(_ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        fh?.write(d + Data("\n".utf8))
    }

    func beat(_ s: MusicState) {
        write(["t": s.time, "bpm": s.bpm, "section": s.section.rawValue, "level": s.level, "lufs": s.loudness,
               "bass": s.bass, "mid": s.mid, "high": s.high, "vocals": s.vocals, "key": s.key,
               "mood": s.mood.rawValue, "style": s.style, "downbeat": s.beatInBar == 0, "track": s.trackID])
    }

    func event(_ name: String, _ s: MusicState) {
        write(["t": s.time, "event": name, "section": s.section.rawValue])
        let label = name == "manual-drop" ? "drop" : name == "not-a-drop" ? "notdrop" : nil
        if let label { labels?.write(Data(String(format: "%.2f %@\n", s.time, label).utf8)) }
    }
}
