#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

public enum Section: String, CaseIterable, Codable, Sendable {
    case silence = "Silence", intro = "Intro", verse = "Couplet", chorus = "Refrain",
         buildup = "Montée", drop = "DROP", breakdown = "Break"
}

public enum Mood: String, CaseIterable, Codable {
    case euphoric = "Euphorique", intense = "Sombre / Intense", chill = "Chill", melancholic = "Mélancolique"
}

/// Snapshot of everything the light show needs. Times are in analyzer seconds (sample clock).
public struct MusicState {
    public var time = 0.0
    public var bpm = 0.0
    public var period = 0.5
    public var beatTime = 0.0                // time of the last beat on the grid
    public var beatCount = 0
    public var downbeat = 0                  // beatCount % 4 slot that is "1" of the bar
    public var tempoSource = "Auto"
    public var level: Float = 0              // loudness 0...1 (auto-gain, slow + fast)
    public var loudness: Float = -70         // short-term LUFS (3 s, K-weighted)
    public var bass: Float = 0, mid: Float = 0, high: Float = 0
    public var centroid: Float = 0           // spectral brightness 0...1
    public var spectrum = [Float](repeating: 0, count: 16)
    public var lastKick = -10.0, kickStrength: Float = 0
    public var lastSnare = -10.0, snareStrength: Float = 0
    public var lastHat = -10.0
    public var lastHit = -10.0               // broadband accent / stab
    public var lastCrash = -10.0
    public var lastChordChange = -10.0
    public var pitchClass = 0                // dominant note 0 = C
    public var vocals: Float = 0             // singing confidence 0...1 (SoundAnalysis)
    public var section: Section = .silence
    public var sectionStart = 0.0
    public var sectionStartBeat = 0
    public var buildup: Float = 0            // build-up progress 0...1
    public var dropETA = Double.infinity     // beats until the expected drop
    public var dropKnown = false             // dropETA is the real drop (file analysed ahead), not a live guess
    public var stop = false                  // sudden silence inside a build-up ("the stop before the drop")
    public var mood: Mood = .chill
    public var minor = false
    public var key = "—"
    public var style = "—"
    public var trackSeed = 0
    public var trackID = 0                   // increments on every new track (DJ set, playlist)
    public var trackStartBeat = 0
    public var transition: Float = 0         // 0...1, how much a new track is being mixed in
    public var lastFakeDrop = -10.0
    public var kickDensity: Float = 0        // share of the last 8 beats with a kick
    /// 0...1: the track is a relentless kick loop (techno, Justice, Gesaffelstein…): no verse/chorus to read,
    /// the light should copy every kick instead
    public var drive: Float = 0
    public var lastImpact = -10.0            // the kick slamming back after a cut of a bar or more
    /// Kicks faster than the beat (8ths, 16ths: kick rolls, "Rumble"-like passages): the light follows every kick
    public init() {}
    public var beatInBar: Int { ((beatCount - downbeat) % 4 + 4) % 4 }
}

/// Real-time music analysis: HPSS-cleaned onsets (kick / snare / hi-hat / accents / crash), tempo,
/// phase-locked beat grid, downbeat, phrases, sections (incl. build-up → drop anticipation),
/// key, chords, mood, style, loudness.
public final class MusicAnalyzer {
    public internal(set) var state = MusicState()
    /// > 1 makes drops harder to trigger; tuned by user feedback.
    public var dropBias: Float = 1
    public var vocals: Float { get { state.vocals } set { state.vocals = newValue } }

    let sr: Double
    let n = 2048, hop = 512, longN = 8192
    let fps: Double
    let setup: FFTSetup, longSetup: FFTSetup
    let window: [Float], longWindow: [Float]
    var pending: [Float] = []
    var history: [Float] = []
    var real: [Float], imag: [Float], mags: [Float], perc: [Float]
    var lReal: [Float], lImag: [Float], lMags: [Float]
    var prevLog: [Float]
    let b0, b1, bSn, b2, bS1, bS2, nb: Int      // 30, 150, 400, 2k, 1k, 6k, 16k Hz bins
    let specEdges: [Int]
    let pcLong: [Int]
    var kweight: vDSP.Biquad<Float>?

    // HPSS (causal median filtering)
    let W = 9
    var hRing: [Float]
    var ringPos = 0
    var tmp = [Float](repeating: 0, count: 16)

    var odf: [Float] = []
    var kickHist: [Float] = [], snareHist: [Float] = [], hatHist: [Float] = [], hitHist: [Float] = []
    var kickFluxMax: Float = 1e-3, snareFluxMax: Float = 1e-3
    var levelMax: Float = 1e-3, fastMax: Float = 1e-3
    var bassMax: Float = 1e-3, midMax: Float = 1e-3, highMax: Float = 1e-3
    var specMax = [Float](repeating: 1e-3, count: 16)
    var centroidAvg: Float = 0
    var lufsRing: [Float] = [], lufsSum: Float = 0
    var frames = 0, silentFrames = 0
    var bpmCandidate = 0.0, candidateHits = 0, octaveFactor = 1.0
    var lockUntil = -1.0, phaseLocked = false
    var grid: BeatGrid?, gridUntil = -1.0, gridOffset = 0, gridDown: Int?, gridSource = "IA"
    var styleHint: String?     // from the track's genre (player tag or online lookup)
    /// Style heard by the Discogs-EffNet model (set by its caller, kept across `newTrack`: the caller resets it); wins over `styleHint`.
    public var netStyle: String?
    var taps: [Double] = []
    var lastSyntheticBeat = 0.0

    var shortE: Float = 0, shortB: Float = 0, peakE: Float = 0, peakB: Float = 0
    var accE: Float = 0, accB: Float = 0, accH: Float = 0, accAll: Float = 0, accC: Float = 0, accN: Float = 0
    var accS = 0
    var accChroma = [Float](repeating: 0, count: 12)
    var beatE: [Float] = [], beatB: [Float] = [], beatH: [Float] = [], beatC: [Float] = []
    var beatPE: [Float] = [], beatPB: [Float] = [], beatS: [Float] = []
    var beatK: [Bool] = [], beatChroma: [[Float]] = []
    var kickSinceBeat = false
    var refE: Float = 0, refB: Float = 0
    var slots = [Float](repeating: 0, count: 4)
    var pending2: Section?, pendingCount = 0
    var everLoud = false
    var lastDropEnd = -100.0
    var phraseOffset = 0.0
    var chorusPrints: [[Float]] = []
    var refBMain: Float = 0
    var refHMain: Float = 0            // high-band share of the full groove (a riser lifts it)
    var refSMain: Float = 0            // snare onsets per beat in the full groove (a roll multiplies it)
    var buildCalm = 0
    var buildH0: Float = 0, buildS0: Float = 0   // brightness and snare density when the build started
    var buildTension: Float = 0                  // 0...1, how far the build has grown from its start
    var buildMax: Float = 0, buildPeakBeat = 0   // highest tension so far and the beat it was reached                  // beats in a row where a build-up shows no tension any more
    var tensionStart = 0
    var tensionDensity: Float = 0      // snare onsets per beat over the first 2 bars of the tension span
    var plp: [Float] = []              // predominant local pulse, frames f-1 ... f+plpAhead
    var usePLP = true
    var manualDrop = false
    var accSpec = [Float](repeating: 0, count: 16)
    var beatSpec: [[Float]] = []
    var barChroma: [[Float]] = [], barTimbre: [[Float]] = [], barMain: [Bool] = [], barBPM: [Double] = []
    var novelHits = 0
    // Track memory: everything heard in this track up to 8 bars ago (harmony, timbre of kick bars, tempo)
    var memChroma = [Float](repeating: 0, count: 12), memTimbre = [Float](repeating: 0, count: 16)
    var memBars = 0, memMainBars = 0, memBPM = 0.0
    var keyChroma = [Float](repeating: 0, count: 12)
    var kickTimes: [Double] = [], hatTimes: [Double] = []

    public init(sampleRate: Double = 48000) {
        sr = sampleRate
        fps = sampleRate / Double(hop)
        setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
        longSetup = vDSP_create_fftsetup(13, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        longWindow = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: longN, isHalfWindow: false)
        let half = 1024
        real = .init(repeating: 0, count: half); imag = real; mags = real; perc = real; prevLog = real
        lReal = .init(repeating: 0, count: 4096); lImag = lReal; lMags = lReal
        let binHz = sampleRate / 2048
        func bin(_ f: Double) -> Int { min(half - 1, max(1, Int(f / binHz))) }
        b0 = bin(30); b1 = bin(150); bSn = bin(400); b2 = bin(2000); bS1 = bin(1000); bS2 = bin(6000)
        nb = bin(16000) + 1
        specEdges = (0...16).map { bin(40 * pow(400, Double($0) / 16)) }
        let longHz = sampleRate / 8192
        pcLong = (0..<4096).map { k in
            let f = Double(k) * longHz
            guard f >= 65, f <= 4200 else { return -1 }
            return (Int((12 * log2(f / 440)).rounded()) + 69) % 12
        }
        hRing = .init(repeating: 0, count: W * nb)
        kweight = vDSP.Biquad(coefficients: Self.kWeighting(sampleRate: sampleRate),
                              channelCount: 1, sectionCount: 2, ofType: Float.self)
        state.trackSeed = Int.random(in: 0..<1000)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        vDSP_destroy_fftsetup(longSetup)
    }

    /// Feed mono samples at `sampleRate`.
    public func process(_ samples: [Float]) {
        pending.append(contentsOf: samples)
        var off = 0
        while pending.count - off >= hop {
            let chunk = Array(pending[off..<(off + hop)])
            off += hop
            history.append(contentsOf: chunk)
            if history.count > longN { history.removeFirst(history.count - longN) }
            loudness(chunk)
            if history.count >= n { analyzeFrame() }
        }
        pending.removeFirst(off)
    }

    // MARK: - External control (tap tempo, MIDI clock, manual drop, feedback)

    /// Tap tempo at analyzer time `t`.
    public func tap(at t: Double) {
        if let last = taps.last, t - last > 2 { taps.removeAll() }
        taps.append(t)
        if taps.count > 8 { taps.removeFirst() }
        guard taps.count >= 3 else { return }
        let iv = zip(taps.dropFirst(), taps).map { $0 - $1 }
        state.bpm = 60 / (iv.reduce(0, +) / Double(iv.count))
        state.period = 60 / state.bpm
        state.beatTime = min(t, state.time)
        state.tempoSource = "Tap"
        lockUntil = state.time + 30
        phaseLocked = false
    }

    /// External beat (MIDI clock / Link-like) at analyzer time `t`.
    public func externalBeat(at t: Double, bpm: Double) {
        guard bpm > 30, bpm < 300 else { return }
        state.bpm = bpm
        state.period = 60 / bpm
        state.beatTime = min(t, state.time)
        state.tempoSource = "MIDI"
        lockUntil = state.time + 2
        phaseLocked = true
    }

    /// Beat grid from the neural tracker (`BeatThis`), for the lights only: `output` follows its beats, tempo and "1"
    /// for `hold` seconds. The analysis keeps its own beat clock: re-anchoring it moved every per-beat window and
    /// made build-ups and drops harder to see (drop F 0.73 → 0.56 on real EDM tracks). Tap / MIDI win.
    /// `source` names it on screen ("IA", "Link").
    public func applyGrid(_ g: BeatGrid, hold: Double = 6, source: String = "IA") {
        guard g.period > 60.0 / 220, g.period < 60.0 / 50, state.time >= lockUntil else { return }
        let n = Int(floor((state.time - g.beat) / g.period))
        gridOffset = output.beatCount - n                                 // the beat count carries on, no jump
        if let d = g.downbeat { gridDown = ((Int(((d - g.beat) / g.period).rounded()) + gridOffset) % 4 + 4) % 4 }
        grid = g; gridUntil = state.time + hold; gridSource = source
    }

    /// What the lights see: the analysis, on the neural beat grid while one is fresh.
    public var output: MusicState {
        guard let g = grid, state.time < gridUntil, state.time >= lockUntil else { return state }
        var s = state
        let n = Int(floor((s.time - g.beat) / g.period))
        s.period = g.period; s.bpm = 60 / g.period; s.tempoSource = gridSource
        s.beatTime = g.beat + Double(n) * g.period
        s.beatCount = n + gridOffset
        if let d = gridDown { s.downbeat = d }
        s.sectionStartBeat = s.beatCount - Int(((s.time - s.sectionStart) / g.period).rounded())
        s.trackStartBeat = s.beatCount - (state.beatCount - state.trackStartBeat)
        return s
    }

    /// The player said the track changed (Spotify / Music): a new track now, its seed from the title (the same song
    /// always gets the same cues) and its style from the genre found online, if any.
    public func trackChanged(seed: Int, style: String?) {
        if state.trackID > 0 || state.beatCount - state.trackStartBeat > 16 { newTrack() }
        state.trackSeed = seed
        styleHint = style
        if let s = netStyle ?? style { state.style = s }
    }

    /// A new track heard by the fingerprint (StyleNet): same as one found by the analyzer itself.
    public func trackHeard() { newTrack() }

    public func forceDrop() {
        if state.section != .drop && state.section != .buildup { dropBias = max(0.7, dropBias * 0.97) }
        startDrop(at: state.time, manual: true)
    }

    public func notADrop() {
        guard state.section == .drop else { return }
        dropBias = min(1.6, dropBias * 1.05)
        setSection(.chorus)
    }

    /// Prepares a second pass over the same track: keeps tempo, loudness references, key and style.
    public func rewind() {
        state.time = 0; state.beatCount = 0
        state.beatTime = state.bpm > 0 ? -state.period : 0
        state.section = .silence; state.sectionStart = 0; state.sectionStartBeat = 0
        state.lastKick = -10; state.lastSnare = -10; state.lastHat = -10; state.lastHit = -10
        state.lastCrash = -10; state.lastChordChange = -10; state.stop = false; state.dropETA = .infinity
        pending.removeAll(); history.removeAll(); odf.removeAll()
        kickHist.removeAll(); snareHist.removeAll(); hatHist.removeAll(); hitHist.removeAll()
        clearBeats()
        prevLog = .init(repeating: 0, count: prevLog.count)
        hRing = .init(repeating: 0, count: hRing.count)
        slots = .init(repeating: 0, count: 4)
        frames = 0; silentFrames = 0; everLoud = false; lastDropEnd = -100; lockUntil = -1; phaseLocked = false; grid = nil
        lufsRing.removeAll(); lufsSum = 0; plp.removeAll()
        state.trackID = 0; state.trackStartBeat = 0; state.transition = 0; novelHits = 0; tensionStart = 0
    }

    // MARK: - Per hop / per frame

    /// ITU-R BS.1770 K-weighting (shelf + RLB high-pass) for any sample rate: the analog prototypes through the
    /// bilinear transform, as in libebur128 (gives the standard's 48 kHz table exactly).
    /// Returns [b0, b1, b2, a1, a2] × 2 sections for vDSP.Biquad.
    static func kWeighting(sampleRate fs: Double) -> [Double] {
        var K = tan(.pi * 1681.974450955533 / fs)
        let Vh = pow(10, 3.999843853973347 / 20), Vb = pow(Vh, 0.4996667741545416), Q1 = 0.7071752369554196
        var a0 = 1 + K / Q1 + K * K
        let shelf = [(Vh + Vb * K / Q1 + K * K) / a0, 2 * (K * K - Vh) / a0, (Vh - Vb * K / Q1 + K * K) / a0,
                     2 * (K * K - 1) / a0, (1 - K / Q1 + K * K) / a0]
        K = tan(.pi * 38.13547087602444 / fs)
        let Q2 = 0.5003270373238773
        a0 = 1 + K / Q2 + K * K
        return shelf + [1, -2, 1, 2 * (K * K - 1) / a0, (1 - K / Q2 + K * K) / a0]
    }

    func loudness(_ chunk: [Float]) {
        guard var kw = kweight else { return }
        let y = kw.apply(input: chunk)
        kweight = kw
        let ms = vDSP.meanSquare(y)
        lufsRing.append(ms); lufsSum += ms
        if Double(lufsRing.count) > fps * 3 { lufsSum -= lufsRing.removeFirst() }
        state.loudness = -0.691 + 10 * log10(max(lufsSum / Float(lufsRing.count), 1e-12))
    }
}

// MARK: - Small math helpers

func mean<C: Collection>(_ c: C) -> Float where C.Element == Float {
    c.isEmpty ? 0 : c.reduce(0, +) / Float(c.count)
}

func slope(_ y: [Float]) -> Float {
    let xm = Float(y.count - 1) / 2, ym = mean(y)
    var num: Float = 0, den: Float = 0
    for (i, v) in y.enumerated() { let dx = Float(i) - xm; num += dx * (v - ym); den += dx * dx }
    return den > 0 ? num / den : 0
}

func correlation(_ a: [Float], _ b: [Float]) -> Float {
    let ma = mean(a), mb = mean(b)
    var num: Float = 0, da: Float = 0, db: Float = 0
    for i in a.indices { num += (a[i] - ma) * (b[i] - mb); da += (a[i] - ma) * (a[i] - ma); db += (b[i] - mb) * (b[i] - mb) }
    return da > 0 && db > 0 ? num / sqrt(da * db) : 0
}

func cosine(_ a: [Float], _ b: [Float]) -> Float {
    var d: Float = 0, na: Float = 0, nb: Float = 0
    for i in a.indices { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
    return na > 0 && nb > 0 ? d / sqrt(na * nb) : 0
}
