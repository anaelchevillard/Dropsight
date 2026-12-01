import Accelerate
import Foundation

public enum Section: String, CaseIterable, Codable {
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
    public init() {}
    public var beatInBar: Int { ((beatCount - downbeat) % 4 + 4) % 4 }
}

/// Real-time music analysis: HPSS-cleaned onsets (kick / snare / hi-hat / accents / crash), tempo,
/// phase-locked beat grid, downbeat, phrases, sections (incl. build-up → drop anticipation),
/// key, chords, mood, style, loudness.
public final class MusicAnalyzer {
    public private(set) var state = MusicState()
    /// > 1 makes drops harder to trigger; tuned by user feedback.
    public var dropBias: Float = 1
    public var vocals: Float { get { state.vocals } set { state.vocals = newValue } }

    private let sr: Double
    private let n = 2048, hop = 512, longN = 8192
    private let fps: Double
    private let setup: FFTSetup, longSetup: FFTSetup
    private let window: [Float], longWindow: [Float]
    private var pending: [Float] = []
    private var history: [Float] = []
    private var real: [Float], imag: [Float], mags: [Float], perc: [Float]
    private var lReal: [Float], lImag: [Float], lMags: [Float]
    private var prevLog: [Float]
    private let b0, b1, bSn, b2, bS1, bS2, nb: Int      // 30, 150, 400, 2k, 1k, 6k, 16k Hz bins
    private let specEdges: [Int]
    private let pcLong: [Int]
    private var kweight: vDSP.Biquad<Float>?

    // HPSS (causal median filtering)
    private let W = 9
    private var hRing: [Float]
    private var ringPos = 0
    private var tmp = [Float](repeating: 0, count: 16)

    private var odf: [Float] = []
    private var kickHist: [Float] = [], snareHist: [Float] = [], hatHist: [Float] = [], hitHist: [Float] = []
    private var kickFluxMax: Float = 1e-3, snareFluxMax: Float = 1e-3
    private var levelMax: Float = 1e-3, fastMax: Float = 1e-3
    private var bassMax: Float = 1e-3, midMax: Float = 1e-3, highMax: Float = 1e-3
    private var specMax = [Float](repeating: 1e-3, count: 16)
    private var centroidAvg: Float = 0
    private var lufsRing: [Float] = [], lufsSum: Float = 0
    private var frames = 0, silentFrames = 0
    private var bpmCandidate = 0.0, candidateHits = 0, octaveFactor = 1.0
    private var lockUntil = -1.0, phaseLocked = false
    private var taps: [Double] = []
    private var lastSyntheticBeat = 0.0

    private var shortE: Float = 0, shortB: Float = 0, peakE: Float = 0, peakB: Float = 0
    private var accE: Float = 0, accB: Float = 0, accH: Float = 0, accAll: Float = 0, accC: Float = 0, accN: Float = 0
    private var accS = 0
    private var accChroma = [Float](repeating: 0, count: 12)
    private var beatE: [Float] = [], beatB: [Float] = [], beatH: [Float] = [], beatC: [Float] = []
    private var beatPE: [Float] = [], beatPB: [Float] = [], beatS: [Float] = []
    private var beatK: [Bool] = [], beatChroma: [[Float]] = []
    private var kickSinceBeat = false
    private var refE: Float = 0, refB: Float = 0
    private var slots = [Float](repeating: 0, count: 4)
    private var pending2: Section?, pendingCount = 0
    private var everLoud = false
    private var lastDropEnd = -100.0
    private var phraseOffset = 0.0
    private var chorusPrints: [[Float]] = []
    private var refBMain: Float = 0
    private var tensionStart = 0
    private var manualDrop = false
    private var accSpec = [Float](repeating: 0, count: 16)
    private var beatSpec: [[Float]] = []
    private var barChroma: [[Float]] = [], barTimbre: [[Float]] = [], barMain: [Bool] = [], barBPM: [Double] = []
    private var novelHits = 0
    private var keyChroma = [Float](repeating: 0, count: 12)
    private var kickTimes: [Double] = [], hatTimes: [Double] = []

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
        // shortcut: ITU-R BS.1770 K-weighting coefficients are the 48 kHz ones; slightly off at 44.1 kHz.
        kweight = vDSP.Biquad(coefficients: [1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585,
                                             1, -2, 1, -1.99004745483398, 0.99007225036621],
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
        frames = 0; silentFrames = 0; everLoud = false; lastDropEnd = -100; lockUntil = -1
        lufsRing.removeAll(); lufsSum = 0
        state.trackID = 0; state.trackStartBeat = 0; state.transition = 0; novelHits = 0; tensionStart = 0
    }

    // MARK: - Per hop / per frame

    private func loudness(_ chunk: [Float]) {
        guard var kw = kweight else { return }
        let y = kw.apply(input: chunk)
        kweight = kw
        let ms = vDSP.meanSquare(y)
        lufsRing.append(ms); lufsSum += ms
        if Double(lufsRing.count) > fps * 3 { lufsSum -= lufsRing.removeFirst() }
        state.loudness = -0.691 + 10 * log10(max(lufsSum / Float(lufsRing.count), 1e-12))
    }

    private func analyzeFrame() {
        frames += 1
        state.time += Double(hop) / sr
        let t = state.time

        var frame = Array(history[(history.count - n)...])
        let rms = vDSP.rootMeanSquare(frame)
        vDSP.multiply(frame, window, result: &frame)
        fft(frame, setup: setup, log2n: 11, re: &real, im: &imag, out: &mags)
        hpss()

        var bass: Float = 0, mid: Float = 0, high: Float = 0, cNum: Float = 0, cDen: Float = 0
        var fK: Float = 0, fS: Float = 0, fH: Float = 0, fAll: Float = 0
        for k in b0..<nb {
            let m = mags[k]
            if k < b1 { bass += m } else if k < b2 { mid += m } else { high += m }
            cNum += Float(k) * m; cDen += m
            let l = log1p(perc[k])
            let d = max(0, l - prevLog[k])
            prevLog[k] = l
            fAll += d
            if k < b1 { fK += d } else if k < bSn || (k >= bS1 && k < bS2) { fS += d } else if k >= bS2 { fH += d }
        }
        for i in 0..<16 {
            var s: Float = 0
            for k in specEdges[i]..<max(specEdges[i] + 1, specEdges[i + 1]) { s += mags[k] }
            accSpec[i] += s
            specMax[i] = max(s, specMax[i] * 0.9995, 1e-3)
            state.spectrum[i] = s / specMax[i]
        }
        let cHz = cDen > 0 ? cNum / cDen * Float(sr / 2048) : 0
        let cN = min(1, max(0, log2(max(cHz, 1) / 200) / log2(40)))
        state.centroid += (cN - state.centroid) * 0.05
        centroidAvg += (cN - centroidAvg) * 0.002

        // Silence is relative to the recent loudness, so a low system volume is not "silence"
        silentFrames = rms < max(1e-5, levelMax * 0.01) ? silentFrames + 1 : 0
        let silent = Double(silentFrames) > fps * 1.5
        if silentFrames == Int(fps * 3) { resetTrack() }   // once per silence

        // Dual auto-gain: slow (~25 s) for the song, fast (~2 s) for the moment
        levelMax = max(rms, levelMax * 0.9997, 1e-5)
        fastMax = max(rms, fastMax * 0.996, 1e-5)
        state.level = min(1, 0.6 * rms / levelMax + 0.4 * rms / fastMax)
        bassMax = max(bass, bassMax * 0.9997, 1e-3); state.bass = bass / bassMax
        midMax = max(mid, midMax * 0.9997, 1e-3); state.mid = mid / midMax
        highMax = max(high, highMax * 0.9997, 1e-3); state.high = high / highMax

        accE += rms; accB += bass; accH += high; accAll += bass + mid + high; accC += cN; accN += 1
        shortE += (rms - shortE) * 0.15
        shortB += (bass - shortB) * 0.15
        peakE = max(peakE, shortE); peakB = max(peakB, shortB)

        odf.append(fAll)
        if odf.count > 560 { odf.removeFirst() }

        // Onsets on the percussive part only
        var kicked = false
        kickFluxMax = max(fK, kickFluxMax * 0.999)
        snareFluxMax = max(fS, snareFluxMax * 0.999)
        // A kick is concentrated in the lows: broadband noise (hats, claps, risers) also touches them, but evenly
        let lowFocus = (fK / Float(b1 - b0)) / max(fAll / Float(nb - b0), 1e-6)
        if !silent, isOnset(fK, &kickHist, last: state.lastKick, gap: 0.12), lowFocus > 2.5 {
            onKick(t: t, strength: min(1, fK / kickFluxMax))
            kicked = true
        }
        if !silent, isOnset(fS, &snareHist, last: state.lastSnare, gap: 0.08) {
            state.lastSnare = t; state.snareStrength = max(0.3, min(1, fS / snareFluxMax)); accS += 1
        }
        let hatMean = mean(hatHist)
        if !silent, isOnset(fH, &hatHist, last: state.lastHat, gap: 0.05) {
            state.lastHat = t
            hatTimes.append(t)
        }
        if !silent, isOnset(fAll, &hitHist, last: state.lastHit, gap: 0.15, k: 3, ratio: 1.8) {
            state.lastHit = t
            if (kicked || t - state.lastKick < 0.03), fH > hatMean * 2.5, state.level > 0.6 { state.lastCrash = t }
        }

        if frames % 4 == 0 { chroma() }
        if frames % 24 == 0, !silent { estimateTempo() }

        // Beat grid
        if state.bpm > 0 {
            while t >= state.beatTime + state.period {
                state.beatTime += state.period
                state.beatCount += 1
                onBeat(silent: silent)
            }
        } else if t - lastSyntheticBeat > 0.5 {
            // No tempo yet (ambient, no drums): keep sections alive on a fixed clock
            state.beatCount += 1
            state.beatTime = t
            onBeat(silent: silent)
        }

        fastSectionChecks(t: t)
        if frames % 188 == 0 { estimateKeyMoodStyle() }
        if silent, state.section != .silence { setSection(.silence) }
    }

    private func fft(_ frame: [Float], setup: FFTSetup, log2n: vDSP_Length, re: inout [Float], im: inout [Float], out: inout [Float]) {
        let half = frame.count / 2
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                out.withUnsafeMutableBufferPointer { mp in
                    vDSP_zvabs(&split, 1, mp.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }
    }

    /// Harmonic/percussive separation: median over time = harmonic, median over frequency = percussive.
    private func hpss() {
        let base = ringPos * nb
        for k in 0..<nb { hRing[base + k] = mags[k] }
        ringPos = (ringPos + 1) % W
        for k in 0..<nb {
            for j in 0..<W { tmp[j] = hRing[j * nb + k] }
            let h = median(W)
            let lo = max(0, k - 4), hi = min(nb - 1, k + 4)
            for j in lo...hi { tmp[j - lo] = mags[j] }
            let p = median(hi - lo + 1)
            let p2 = p * p, h2 = h * h
            perc[k] = mags[k] * p2 / (p2 + h2 + 1e-12)
        }
    }

    private func median(_ count: Int) -> Float {
        for i in 1..<count {
            let v = tmp[i]
            var j = i - 1
            while j >= 0 && tmp[j] > v { tmp[j + 1] = tmp[j]; j -= 1 }
            tmp[j + 1] = v
        }
        return tmp[count / 2]
    }

    private func isOnset(_ v: Float, _ hist: inout [Float], last: Double, gap: Double, k: Float = 1.5, ratio: Float = 1.3) -> Bool {
        defer { hist.append(v); if hist.count > 43 { hist.removeFirst() } }
        guard hist.count >= 10, state.time - last > gap else { return false }
        let m = mean(hist)
        let sd = sqrt(mean(hist.map { ($0 - m) * ($0 - m) }))
        return v > m + k * sd && v > ratio * m && v > 1e-3
    }

    private func onKick(t: Double, strength: Float) {
        state.lastKick = t
        state.kickStrength = max(0.3, strength)
        kickSinceBeat = true
        kickTimes.append(t)
        if state.bpm > 0 {
            // Phase-lock the grid on kicks close to a predicted beat
            let k = ((t - state.beatTime) / state.period).rounded()
            let err = t - (state.beatTime + k * state.period)
            if abs(err) < 0.25 * state.period {
                if !phaseLocked { state.beatTime += 0.25 * err }
                slots[((state.beatCount + Int(k)) % 4 + 4) % 4] += 0.5 * strength
            }
        } else {
            state.beatTime = t
            state.beatCount += 1
            onBeat(silent: false)
        }
    }

    /// Chroma from a long FFT (8192 → 5.9 Hz resolution), spectral peaks only to ignore drum noise.
    private func chroma() {
        guard history.count >= longN else { return }
        var frame = history
        vDSP.multiply(frame, longWindow, result: &frame)
        fft(frame, setup: longSetup, log2n: 13, re: &lReal, im: &lImag, out: &lMags)
        var c = [Float](repeating: 0, count: 12)
        for k in 12..<720 where pcLong[k] >= 0 {
            let m = lMags[k]
            if m > lMags[k - 1] && m >= lMags[k + 1] { c[pcLong[k]] += m }
        }
        let tot = c.reduce(0, +)
        guard tot > 0 else { return }
        for i in 0..<12 { accChroma[i] += c[i] / tot; keyChroma[i] += c[i] / tot }
    }

    // MARK: - Tempo

    private func estimateTempo() {
        let L = odf.count
        guard L >= 300 else { return }
        let m = mean(odf)
        let x = odf.map { $0 - m }
        let minLag = Int(fps * 60 / 200), maxLag = min(Int(fps * 60 / 60), L / 3)
        guard maxLag > minLag + 2 else { return }
        var ac = [Float](repeating: 0, count: 2 * maxLag + 2)
        x.withUnsafeBufferPointer { p in
            for lag in 0...(2 * maxLag + 1) where lag == 0 || lag >= minLag {
                var d: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &d, vDSP_Length(L - lag))
                ac[lag] = d / Float(L - lag)
            }
        }
        guard ac[0] > 0 else { return }
        func score(_ lag: Int) -> Float {
            let bpm = 60 * fps / Double(lag)
            let w = Float(exp(-0.5 * pow(log2(bpm / 120), 2)))
            return (ac[lag] + 0.5 * ac[2 * lag]) * w
        }
        var best = minLag
        for lag in minLag...maxLag where score(lag) > score(best) { best = lag }
        guard ac[best] / ac[0] > 0.05, best > minLag, best < maxLag else { return }
        let a = score(best - 1), b = score(best), c = score(best + 1)
        let denom = a - 2 * b + c
        let lagF = Double(best) + (denom != 0 ? Double(0.5 * (a - c) / denom) : 0)
        var raw = 60 * fps / lagF
        while raw < 80 { raw *= 2 }
        while raw >= 180 { raw /= 2 }

        // Octave fix: a snare on every beat at < 100 BPM means we are at half tempo (DnB, fast punk)
        let spb = beatS.count >= 16 ? beatS.suffix(16).reduce(0, +) / 16 : 0.5
        if spb >= 0.8, raw < 100 { octaveFactor = 2 } else if spb < 0.4 { octaveFactor = 1 }
        if raw * octaveFactor < 200 { raw *= octaveFactor }

        if state.time < lockUntil {
            // tap / MIDI tempo wins; still accept a tiny drift correction for tap
            if !phaseLocked, abs(raw - state.bpm) / state.bpm < 0.03 { state.bpm += 0.05 * (raw - state.bpm) }
        } else if state.bpm == 0 {
            state.bpm = raw
            state.beatTime = state.lastKick > 0 ? state.lastKick : state.time
            state.tempoSource = "Auto"
        } else if abs(raw - state.bpm) / state.bpm < 0.05 {
            state.bpm += 0.15 * (raw - state.bpm)
            candidateHits = 0
            state.tempoSource = "Auto"
        } else if abs(raw - bpmCandidate) / raw < 0.05 {
            candidateHits += 1
            if candidateHits >= 6 { state.bpm = raw; candidateHits = 0 }
        } else {
            bpmCandidate = raw; candidateHits = 1
        }
        state.period = 60 / state.bpm
        if !phaseLocked { combPhase() }
    }

    /// Finds the beat phase that best explains the last seconds of onsets (works without kicks).
    private func combPhase() {
        let P = fps * state.period
        let L = odf.count
        guard P > 4, Double(L) > P * 4 else { return }
        var bestO = 0, bestS: Float = -1
        for o in 0..<Int(P) {
            var s: Float = 0, k = 0.0
            while k < 16 {
                let idx = L - 1 - o - Int((k * P).rounded())
                if idx < 0 { break }
                s += odf[idx]; k += 1
            }
            if s > bestS { bestS = s; bestO = o }
        }
        let beatT = state.time - Double(bestO) / fps
        let k = ((beatT - state.beatTime) / state.period).rounded()
        let err = beatT - (state.beatTime + k * state.period)
        if abs(err) < 0.3 * state.period { state.beatTime += 0.3 * err }
    }

    // MARK: - Beats, phrases, sections

    private func onBeat(silent: Bool) {
        lastSyntheticBeat = state.time
        let e = accN > 0 ? accE / accN : 0
        let b = accN > 0 ? accB / accN : 0
        let h = accAll > 0 ? accH / accAll : 0
        let c = accN > 0 ? accC / accN : 0
        let tot = accChroma.reduce(0, +)
        let chromaBeat = tot > 0 ? accChroma.map { $0 / tot } : accChroma
        // Chord change: chroma moved a lot since the previous beat
        var chordChange: Float = 0
        if let prev = beatChroma.last, tot > 0 {
            chordChange = max(0, 1 - cosine(prev, chromaBeat))
            if chordChange > 0.25 { state.lastChordChange = state.time }
        }
        if tot > 0, let m = chromaBeat.indices.max(by: { chromaBeat[$0] < chromaBeat[$1] }) { state.pitchClass = m }

        beatE.append(e); beatB.append(b); beatH.append(h); beatC.append(c)
        beatPE.append(peakE); beatPB.append(peakB); beatS.append(Float(accS))
        beatK.append(kickSinceBeat); beatChroma.append(chromaBeat)
        accE = 0; accB = 0; accH = 0; accAll = 0; accC = 0; accN = 0; accS = 0; peakE = 0; peakB = 0
        accChroma = .init(repeating: 0, count: 12)
        let specTot = accSpec.reduce(0, +)
        beatSpec.append(specTot > 0 ? accSpec.map { $0 / specTot } : accSpec)
        accSpec = .init(repeating: 0, count: 16)
        if beatSpec.count > 64 { beatSpec.removeFirst() }
        let snareHit = state.time - state.lastSnare < state.period * 0.5
        kickSinceBeat = false
        if beatE.count > 64 {
            beatE.removeFirst(); beatB.removeFirst(); beatH.removeFirst(); beatC.removeFirst()
            beatPE.removeFirst(); beatPB.removeFirst(); beatS.removeFirst(); beatK.removeFirst(); beatChroma.removeFirst()
        }

        // Downbeat: chord changes and crashes land on "1", snares on 2 and 4
        let slot = ((state.beatCount - 1) % 4 + 4) % 4
        for i in 0..<4 { slots[i] *= 0.98 }
        slots[slot] += chordChange * 1.5 + (state.time - state.lastCrash < state.period ? 1 : 0) - (snareHit ? 0.3 : 0)
        if let m = slots.indices.max(by: { slots[$0] < slots[$1] }), slots[m] > 0 { state.downbeat = m }

        if !silent, state.section != .drop {
            refE = refE == 0 ? e : refE + (e - refE) / 64
            refB = refB == 0 ? b : refB + (b - refB) / 64
        }
        classify(silent: silent)
        if state.bpm > 0, (state.beatCount - state.downbeat) % 4 == 0 { onBar() }
    }

    private func isTension(_ s: Section) -> Bool { s == .buildup || s == .breakdown }

    private func setSection(_ s: Section) {
        pending2 = nil
        guard s != state.section else { return }
        let since = state.beatCount - state.sectionStartBeat
        if (state.section == .chorus || state.section == .drop), since >= 8 {
            chorusPrints.append(meanChroma(min(since, 32)))
            if chorusPrints.count > 8 { chorusPrints.removeFirst() }
        }
        if state.section == .drop { lastDropEnd = state.time }
        // Tension (break + build) is counted as one span; a fake drop does not reset it
        if isTension(s), !isTension(state.section), state.section != .drop { tensionStart = state.beatCount }
        state.section = s
        state.sectionStart = state.time
        state.sectionStartBeat = state.beatCount
        state.stop = false
        state.buildup = 0
    }

    private func startDrop(at t0: Double, manual: Bool = false) {
        setSection(.drop)
        manualDrop = manual
        state.sectionStart = t0
        let back = Int(((state.time - t0) / state.period).rounded())
        state.sectionStartBeat = state.beatCount - back
        phraseOffset = Double(((state.sectionStartBeat % 16) + 16) % 16)   // drops land on phrase starts
        state.dropETA = .infinity
    }

    private func kickDensity(_ n: Int) -> Float {
        let k = beatK.suffix(n)
        return k.isEmpty ? 0 : Float(k.filter { $0 }.count) / Float(k.count)
    }

    /// Beats spent in the current break/build span (0 when not in tension).
    private var tensionBeats: Int { isTension(state.section) ? state.beatCount - tensionStart : 0 }

    /// Per-frame: instant drop detection, the "stop" before the drop, drop countdown.
    private func fastSectionChecks(t: Double) {
        let s = state.section
        if s == .buildup {
            if shortE < refE * 0.12 { state.stop = true } else if shortE > refE * 0.3 { state.stop = false }
            let since = Double(state.beatCount - state.sectionStartBeat)
            state.buildup = Float(min(1, since / 16))
            if since >= 4 {
                let beatsF = Double(state.beatCount) + (t - state.beatTime) / state.period
                let pos = (beatsF - phraseOffset).truncatingRemainder(dividingBy: 16)
                state.dropETA = 16 - (pos < 0 ? pos + 16 : pos)
            }
        } else {
            state.dropETA = .infinity
        }

        // A drop only exists after tension: kicks coming back after a 1-bar gap or in a DJ blend are not drops
        guard isTension(s), tensionBeats >= 8, beatPE.count >= 8, t - lastDropEnd > 4 * state.period else { return }
        // Compare to the previous *peaks*, so regular kicks never look like a drop
        let base = beatPE.suffix(8).max() ?? 0, baseB = beatPB.suffix(8).max() ?? 0
        let bassBack = refBMain > 0 ? shortB > refBMain * 0.6 : true
        if shortE > base * 1.4 * dropBias, shortB > baseB * 1.6 * dropBias, bassBack, shortE > refE * 0.8 {
            let k = ((t - state.beatTime) / state.period).rounded()
            let tb = state.beatTime + k * state.period
            startDrop(at: abs(tb - t) < 0.15 ? min(tb, t) : t)
        }
    }

    /// Sections from what DJ sets are made of: kick + bass presence, not loudness (sets are mastered flat).
    private func classify(silent: Bool) {
        if silent { return setSection(.silence) }
        let c = beatE.count
        guard c >= 10 else {
            if state.section == .silence { setSection(.intro) }
            return
        }
        let recent = mean(beatE.suffix(2)), prev = mean(beatE[(c - 10)..<(c - 2)])
        let bRecent = mean(beatB.suffix(2))
        let last8 = Array(beatE.suffix(8))
        let eSlope = slope(last8) / max(mean(last8), 1e-6)
        let hSlope = slope(Array(beatH.suffix(8)))
        let cSlope = slope(Array(beatC.suffix(8)))
        let snRecent = beatS.suffix(4).reduce(0, +), snPrev = beatS[(c - 8)..<(c - 4)].reduce(0, +)
        let kd2 = kickDensity(2), kd4 = kickDensity(4), kd8 = kickDensity(8)
        state.kickDensity = kd8
        if kd8 >= 0.75 {   // reference bass of the "full" groove of this track
            refBMain = refBMain == 0 ? bRecent : refBMain + (bRecent - refBMain) / 32
        }
        let bassRatio = refBMain > 0 ? bRecent / refBMain : 1
        let cur = state.section
        let since = state.beatCount - state.sectionStartBeat
        if recent > refE * 1.1 { everLoud = true }

        // Fake drop: the hit did not bring a steady kick + bass groove
        if cur == .drop, since == 4, !manualDrop, kd4 < 0.5 || bassRatio < 0.5 {
            state.lastFakeDrop = state.time
            setSection(.buildup)
            return
        }
        if isTension(cur), tensionBeats >= 8, kd2 >= 0.5, bassRatio > 0.7 * dropBias, recent > prev * 1.15 * dropBias {
            return startDrop(at: state.beatTime - state.period)
        }
        if cur == .drop, since < 64, kd8 >= 0.5 { return }

        let riser = cSlope > 0.01 || hSlope > 0.01                          // noise sweep / filter opening
        let roll = snRecent >= 6 || (snRecent >= 4 && snRecent > snPrev * 1.8)   // dense or accelerating snare roll
        let rising = eSlope > 0.04
        let cand: Section
        let noKick = isTension(cur) ? kd8 < 0.6 : kd8 < 0.3                  // hysteresis: stray onsets don't end a break
        if noKick {                                                          // no kick: break or build
            // Slopes only count once the window is free of kicks: the kick stopping itself brightens the sound
            let clean = kd8 == 0
            let stillBuilding = cur == .buildup && since < 32 && eSlope > -0.03
            cand = (clean && (riser || rising)) || roll || stillBuilding ? .buildup : .breakdown
        } else if kd4 >= 0.75, kd8 >= 0.75, refBMain > 0, mean(beatB.suffix(4)) / refBMain < 0.55, riser || roll {
            cand = .buildup                                                  // kick roll with the bass filtered out (a whole bar)
        } else if cur == .buildup, since < 32, bassRatio < 0.7, eSlope > -0.03 {
            cand = .buildup
        } else if recent > refE * 1.05 || (recent > refE * 0.85 && repeatsChorus()) {
            cand = .chorus
        } else {
            let grooving = everLoud || (kd8 >= 0.75 && state.beatCount - state.trackStartBeat > 32)
            cand = grooving ? .verse : (cur == .verse || cur == .chorus ? cur : .intro)
        }
        // Hysteresis: a new section must hold a full bar
        if cand == cur { pending2 = nil; return }
        if cand == pending2 {
            pendingCount += 1
            if pendingCount >= 4 { setSection(cand) }
        } else {
            pending2 = cand; pendingCount = 1
        }
    }

    /// A chorus is the loud part that comes back: same harmony as a previous chorus/drop.
    private func repeatsChorus() -> Bool {
        let cur = meanChroma(8)
        return chorusPrints.contains { cosine($0, cur) > 0.9 }
    }

    private func meanChroma(_ beats: Int) -> [Float] {
        var m = [Float](repeating: 0, count: 12)
        for c in beatChroma.suffix(beats) { for i in 0..<12 { m[i] += c[i] } }
        return m
    }

    // MARK: - Track changes inside a DJ set

    /// Novelty between the last 4 bars and bars [-24, -8): harmony (chroma) + timbre of the bars with a kick
    /// + tempo. Break-downs (no kick) can never trigger a change, so the drop of the same track does not either.
    private func onBar() {
        let ch = meanChroma(4)
        var tb = [Float](repeating: 0, count: 16)
        for b in beatSpec.suffix(4) { for i in 0..<16 { tb[i] += b[i] } }
        barChroma.append(ch); barTimbre.append(tb); barMain.append(kickDensity(4) >= 0.75); barBPM.append(state.bpm)
        if barChroma.count > 64 { barChroma.removeFirst(); barTimbre.removeFirst(); barMain.removeFirst(); barBPM.removeFirst() }
        let n = barChroma.count
        guard n >= 24 else { state.transition = 0; return }
        func avg(_ rows: ArraySlice<[Float]>) -> [Float] {
            var m = [Float](repeating: 0, count: rows.first?.count ?? 0)
            for r in rows { for i in m.indices { m[i] += r[i] } }
            return m
        }
        let rec = (n - 4)..<n, ref = (n - 24)..<(n - 8)
        let dC = 1 - cosine(avg(barChroma[rec]), avg(barChroma[ref]))
        let recMain = rec.filter { barMain[$0] }, refMain = ref.filter { barMain[$0] }
        let dT = recMain.count >= 3 && refMain.count >= 4
            ? 1 - cosine(avg(ArraySlice(recMain.map { barTimbre[$0] })), avg(ArraySlice(refMain.map { barTimbre[$0] }))) : 0
        let bpmRec = barBPM[rec].reduce(0, +) / 4, bpmRef = barBPM[ref].reduce(0, +) / 16
        let dB = bpmRef > 0 ? abs(bpmRec - bpmRef) / bpmRef : 0
        let mainNow = recMain.count >= 3
        state.transition = mainNow ? min(1, 0.5 * dC / 0.12 + 0.5 * dT / 0.04) : 0
        let changed = mainNow && ((dC >= 0.12 && dT >= 0.025) || dT >= 0.06 || dB >= 0.04)
        novelHits = changed ? novelHits + 1 : max(0, novelHits - 1)
        if novelHits >= 4 { newTrack() }
    }

    private func newTrack() {
        state.trackID += 1
        state.trackStartBeat = state.beatCount
        state.trackSeed = Int.random(in: 0..<1000)
        state.transition = 0
        novelHits = 0
        chorusPrints.removeAll()
        for i in 0..<12 { keyChroma[i] *= 0.3 }
        barChroma = Array(barChroma.suffix(4)); barTimbre = Array(barTimbre.suffix(4))
        barMain = Array(barMain.suffix(4)); barBPM = Array(barBPM.suffix(4))
    }

    private func clearBeats() {
        beatE.removeAll(); beatB.removeAll(); beatH.removeAll(); beatC.removeAll(); beatSpec.removeAll()
        beatPE.removeAll(); beatPB.removeAll(); beatS.removeAll(); beatK.removeAll(); beatChroma.removeAll()
        barChroma.removeAll(); barTimbre.removeAll(); barMain.removeAll(); barBPM.removeAll()
    }

    private func resetTrack() {
        state.bpm = 0; state.tempoSource = "Auto"; odf.removeAll(); clearBeats()
        refE = 0; refB = 0; refBMain = 0; everLoud = false; candidateHits = 0; octaveFactor = 1; lockUntil = -1
        keyChroma = .init(repeating: 0, count: 12); chorusPrints.removeAll()
        newTrack()
    }

    // MARK: - Key, mood, style

    private static let majorProfile: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
    private static let noteNames = ["Do", "Do#", "Ré", "Mib", "Mi", "Fa", "Fa#", "Sol", "Lab", "La", "Sib", "Si"]

    private func estimateKeyMoodStyle() {
        let t = state.time
        kickTimes.removeAll { t - $0 > 8 }
        hatTimes.removeAll { t - $0 > 8 }
        guard state.section != .silence, keyChroma.reduce(0, +) > 0 else { return }

        var bestR: Float = -2, bestKey = 0, minor = false
        for root in 0..<12 {
            let rotated = (0..<12).map { keyChroma[($0 + root) % 12] }
            for (isMinor, profile) in [(false, Self.majorProfile), (true, Self.minorProfile)] {
                let r = correlation(rotated, profile)
                if r > bestR { bestR = r; bestKey = root; minor = isMinor }
            }
        }
        for i in 0..<12 { keyChroma[i] *= 0.85 }   // ~30 s memory
        state.key = "\(Self.noteNames[bestKey]) \(minor ? "mineur" : "majeur")"
        state.minor = minor

        let bpmN = Float(min(1, max(0, (state.bpm - 70) / 80)))
        let kickRate = min(1, Float(kickTimes.count) / 8 / 2.5)
        let hatRate = min(1, Float(hatTimes.count) / 8 / 6)
        let arousal = 0.4 * bpmN + 0.3 * kickRate + 0.3 * hatRate
        let valence = (minor ? 0.25 : 0.75) * 0.6 + centroidAvg * 0.4
        switch (valence > 0.45, arousal > 0.5) {
        case (true, true): state.mood = .euphoric
        case (false, true): state.mood = .intense
        case (true, false): state.mood = .chill
        case (false, false): state.mood = .melancholic
        }

        let recentKicks = beatK.suffix(32)
        let fourOnFloor = recentKicks.isEmpty ? 0 : Float(recentKicks.filter { $0 }.count) / Float(recentKicks.count)
        let bpm = state.bpm
        state.style = switch true {
        case bpm == 0: "—"
        case bpm >= 160 && hatRate > 0.4: "Drum & Bass"
        case fourOnFloor > 0.75 && bpm >= 118 && bpm < 135: centroidAvg < 0.35 ? "Techno" : "House"
        case fourOnFloor > 0.75 && bpm >= 135: "Trance / Hard"
        case bpm < 105 && kickRate > 0.3: "Hip-Hop / Trap"
        case arousal < 0.35: "Ambient / Chill"
        case fourOnFloor > 0.5: "Pop / Dance"
        default: "Rock / Acoustique"
        }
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
