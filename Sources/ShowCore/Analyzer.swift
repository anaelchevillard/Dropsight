import Accelerate
import Foundation

public enum Section: String {
    case silence = "Silence", intro = "Intro", verse = "Couplet", chorus = "Refrain",
         buildup = "Montée", drop = "DROP", breakdown = "Break"
}

public enum Mood: String {
    case euphoric = "Euphorique", intense = "Sombre / Intense", chill = "Chill", melancholic = "Mélancolique"
}

/// Snapshot of everything the light show needs. Times are in analyzer seconds (sample clock).
public struct MusicState {
    public var time: Double = 0
    public var bpm: Double = 0
    public var period: Double = 0.5
    public var beatTime: Double = 0          // time of the last beat on the grid
    public var beatCount = 0
    public var downbeat = 0                  // beatCount % 4 slot that is "1" of the bar
    public var level: Float = 0              // loudness 0...1 (auto-gain)
    public var bass: Float = 0, mid: Float = 0, high: Float = 0
    public var lastKick: Double = -10, kickStrength: Float = 0
    public var lastHat: Double = -10
    public var section: Section = .silence
    public var sectionStart: Double = 0
    public var sectionStartBeat = 0
    public var mood: Mood = .chill
    public var key = "—"
    public var style = "—"
    public init() {}
    public var beatInBar: Int { ((beatCount - downbeat) % 4 + 4) % 4 }
}

/// Real-time music analysis: spectrum, onsets (kick / hi-hat), tempo, beat grid,
/// song sections (verse / chorus / build-up / drop / break), key, mood and a style guess.
public final class MusicAnalyzer {
    public private(set) var state = MusicState()

    private let sr: Double
    private let n = 2048, hop = 512, log2n: vDSP_Length = 11
    private let fps: Double
    private let setup: FFTSetup
    private let window: [Float]
    private var fifo: [Float] = []
    private var prevLog: [Float]
    private var real: [Float], imag: [Float], mags: [Float]
    private let b0, b1, b2, b3: Int           // 30 Hz, 150 Hz, 2 kHz, 10 kHz bins
    private let pitchClass: [Int]             // bin -> 0...11, -1 when outside 80 Hz...5 kHz

    private var odf: [Float] = []             // onset strength history for tempo
    private var bassHist: [Float] = [], hiHist: [Float] = []
    private var bassFluxMax: Float = 1e-3
    private var levelMax: Float = 1e-3, bassMax: Float = 1e-3, midMax: Float = 1e-3, highMax: Float = 1e-3
    private var frames = 0, silentFrames = 0
    private var bpmCandidate = 0.0, candidateHits = 0

    private var accE: Float = 0, accB: Float = 0, accH: Float = 0, accAll: Float = 0, accN: Float = 0
    private var beatE: [Float] = [], beatB: [Float] = [], beatH: [Float] = [], kickOnBeat: [Bool] = []
    private var kickSinceBeat = false
    private var refE: Float = 0, refB: Float = 0
    private var slots = [Float](repeating: 0, count: 4)
    private var pending: Section?, pendingCount = 0
    private var everLoud = false
    private var chroma = [Float](repeating: 0, count: 12)
    private var kickTimes: [Double] = [], hatTimes: [Double] = []

    public init(sampleRate: Double = 48000) {
        sr = sampleRate
        fps = sampleRate / Double(hop)
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        prevLog = .init(repeating: 0, count: n / 2)
        real = prevLog; imag = prevLog; mags = prevLog
        let binHz = sampleRate / 2048
        let half = 2048 / 2
        func bin(_ f: Double) -> Int { min(half - 1, max(1, Int(f / binHz))) }
        b0 = bin(30); b1 = bin(150); b2 = bin(2000); b3 = bin(10000)
        pitchClass = (0..<half).map { k in
            let f = Double(k) * binHz
            guard f >= 80, f <= 5000 else { return -1 }
            return (Int((12 * log2(f / 440)).rounded()) + 69) % 12
        }
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Feed mono samples at `sampleRate`.
    public func process(_ samples: [Float]) {
        fifo.append(contentsOf: samples)
        while fifo.count >= n {
            analyzeFrame()
            fifo.removeFirst(hop)
        }
    }

    // MARK: - Per frame

    private func analyzeFrame() {
        frames += 1
        state.time += Double(hop) / sr
        let t = state.time

        var frame = Array(fifo[0..<n])
        let rms = vDSP.rootMeanSquare(frame)
        vDSP.multiply(frame, window, result: &frame)
        fft(frame)

        // Bands + half-wave rectified log spectral flux
        var bass: Float = 0, mid: Float = 0, high: Float = 0
        var fluxB: Float = 0, fluxH: Float = 0, fluxAll: Float = 0
        for k in b0..<b3 {
            let m = mags[k]
            let l = log1p(m)
            let d = max(0, l - prevLog[k])
            prevLog[k] = l
            fluxAll += d
            if k < b1 { bass += m; fluxB += d } else if k < b2 { mid += m } else { high += m; fluxH += d }
            let pc = pitchClass[k]
            if pc >= 0 { chroma[pc] += m * 1e-3 }
        }

        // Silence: a few seconds of nothing resets tempo/sections (new track)
        silentFrames = rms < 0.001 ? silentFrames + 1 : 0
        let silent = Double(silentFrames) > fps * 1.5
        if Double(silentFrames) > fps * 3 { resetTrack() }

        // Auto-gain so visuals don't depend on the system volume
        let decay: Float = 0.9997
        levelMax = max(rms, levelMax * decay, 1e-4); state.level = rms / levelMax
        bassMax = max(bass, bassMax * decay, 1e-3); state.bass = bass / bassMax
        midMax = max(mid, midMax * decay, 1e-3); state.mid = mid / midMax
        highMax = max(high, highMax * decay, 1e-3); state.high = high / highMax

        accE += rms; accB += bass; accH += high; accAll += bass + mid + high; accN += 1

        odf.append(fluxAll)
        if odf.count > 560 { odf.removeFirst() }

        // Onsets
        bassFluxMax = max(fluxB, bassFluxMax * 0.999)
        if !silent, isOnset(fluxB, &bassHist, last: state.lastKick, gap: 0.12) {
            onKick(t: t, strength: min(1, fluxB / bassFluxMax))
        }
        if !silent, isOnset(fluxH, &hiHist, last: state.lastHat, gap: 0.06) {
            state.lastHat = t
            hatTimes.append(t)
        }

        if frames % 24 == 0, !silent { estimateTempo() }

        // Beat grid
        if state.bpm > 0 {
            while t >= state.beatTime + state.period {
                state.beatTime += state.period
                state.beatCount += 1
                onBeat(silent: silent)
            }
        }
        if frames % 188 == 0 { estimateKeyMoodStyle() }
        if silent, state.section != .silence { setSection(.silence) }
    }

    private func fft(_ frame: [Float]) {
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                mags.withUnsafeMutableBufferPointer { mp in
                    vDSP_zvabs(&split, 1, mp.baseAddress!, 1, vDSP_Length(n / 2))
                }
            }
        }
    }

    private func isOnset(_ v: Float, _ hist: inout [Float], last: Double, gap: Double) -> Bool {
        defer { hist.append(v); if hist.count > 43 { hist.removeFirst() } }
        guard hist.count >= 10, state.time - last > gap else { return false }
        let m = mean(hist)
        let sd = sqrt(mean(hist.map { ($0 - m) * ($0 - m) }))
        return v > m + 1.5 * sd && v > 1.3 * m && v > 1e-3
    }

    private func onKick(t: Double, strength: Float) {
        state.lastKick = t
        state.kickStrength = max(0.3, strength)
        kickSinceBeat = true
        kickTimes.append(t)
        if state.bpm > 0 {
            // Phase-lock the beat grid on kicks close to a predicted beat
            let k = ((t - state.beatTime) / state.period).rounded()
            let err = t - (state.beatTime + k * state.period)
            if abs(err) < 0.25 * state.period {
                state.beatTime += 0.25 * err
                let slot = ((state.beatCount + Int(k)) % 4 + 4) % 4
                slots[slot] += strength
            }
        } else {
            state.beatTime = t
            state.beatCount += 1
            onBeat(silent: false)
        }
    }

    // MARK: - Tempo (autocorrelation of the onset envelope)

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
            let w = Float(exp(-0.5 * pow(log2(bpm / 120), 2)))   // prefer ~120 BPM, 1 octave wide
            return (ac[lag] + 0.5 * ac[2 * lag]) * w
        }
        var best = minLag
        for lag in minLag...maxLag where score(lag) > score(best) { best = lag }
        guard ac[best] / ac[0] > 0.05, best > minLag, best < maxLag else { return }
        // Parabolic interpolation for sub-frame precision
        let a = score(best - 1), b = score(best), c = score(best + 1)
        let denom = a - 2 * b + c
        let lagF = Double(best) + (denom != 0 ? Double(0.5 * (a - c) / denom) : 0)
        var raw = 60 * fps / lagF
        while raw < 80 { raw *= 2 }
        while raw >= 180 { raw /= 2 }

        if state.bpm == 0 {
            state.bpm = raw
            state.beatTime = state.lastKick > 0 ? state.lastKick : state.time
        } else if abs(raw - state.bpm) / state.bpm < 0.05 {
            state.bpm += 0.15 * (raw - state.bpm)
            candidateHits = 0
        } else if abs(raw - bpmCandidate) / raw < 0.05 {
            candidateHits += 1
            if candidateHits >= 6 { state.bpm = raw; candidateHits = 0 }
        } else {
            bpmCandidate = raw; candidateHits = 1
        }
        state.period = 60 / state.bpm
    }

    // MARK: - Beats & sections

    private func onBeat(silent: Bool) {
        let e = accN > 0 ? accE / accN : 0
        let b = accN > 0 ? accB / accN : 0
        let h = accAll > 0 ? accH / accAll : 0
        accE = 0; accB = 0; accH = 0; accAll = 0; accN = 0
        beatE.append(e); beatB.append(b); beatH.append(h); kickOnBeat.append(kickSinceBeat)
        kickSinceBeat = false
        if beatE.count > 64 { beatE.removeFirst(); beatB.removeFirst(); beatH.removeFirst(); kickOnBeat.removeFirst() }

        for i in 0..<4 { slots[i] *= 0.98 }
        if let m = slots.indices.max(by: { slots[$0] < slots[$1] }), slots[m] > 0 { state.downbeat = m }

        if !silent {
            refE = refE == 0 ? e : refE + (e - refE) / 48
            refB = refB == 0 ? b : refB + (b - refB) / 48
        }
        classify(silent: silent)
    }

    private func setSection(_ s: Section) {
        pending = nil
        guard s != state.section else { return }
        state.section = s
        state.sectionStart = state.time
        state.sectionStartBeat = state.beatCount
    }

    private func classify(silent: Bool) {
        if silent { return setSection(.silence) }
        let c = beatE.count
        guard c >= 10 else { return setSection(.intro) }
        let recent = mean(beatE.suffix(2)), prev = mean(beatE[(c - 10)..<(c - 2)])
        let bRecent = mean(beatB.suffix(2)), bPrev = mean(beatB[(c - 10)..<(c - 2)])
        let last8 = Array(beatE.suffix(8))
        let eSlope = slope(last8) / max(mean(last8), 1e-6)
        let hSlope = slope(Array(beatH.suffix(8)))
        let cur = state.section
        let since = state.beatCount - state.sectionStartBeat
        if recent > refE * 1.1 { everLoud = true }

        // Drop: sudden jump of energy AND bass, easier right after a build-up / break
        let dropRatio: Float = (cur == .buildup || cur == .breakdown) ? 1.3 : 1.7
        if cur != .drop, recent > prev * dropRatio, bRecent > bPrev * 1.5, recent > refE * 0.9 {
            return setSection(.drop)
        }
        if cur == .drop, since < 32, recent > refE * 0.75 { return }
        if cur == .buildup, since < 32, eSlope > -0.02, recent < refE * 1.4 { return }

        let cand: Section
        if (eSlope > 0.05 && recent < refE * 1.3) || (hSlope > 0.01 && bRecent < refB * 0.5) {
            cand = .buildup
        } else if recent < refE * 0.6 {
            cand = .breakdown
        } else if recent > refE * 1.1 {
            cand = .chorus
        } else {
            cand = everLoud ? .verse : .intro
        }
        // Hysteresis: a new section must hold 2 beats
        if cand == cur { pending = nil; return }
        if cand == pending {
            pendingCount += 1
            if pendingCount >= 2 { setSection(cand) }
        } else {
            pending = cand; pendingCount = 1
        }
    }

    private func resetTrack() {
        state.bpm = 0; odf.removeAll(); beatE.removeAll(); beatB.removeAll(); beatH.removeAll()
        kickOnBeat.removeAll(); refE = 0; refB = 0; everLoud = false; candidateHits = 0
        chroma = .init(repeating: 0, count: 12)
    }

    // MARK: - Key, mood, style

    private static let majorProfile: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
    private static let noteNames = ["Do", "Do#", "Ré", "Mib", "Mi", "Fa", "Fa#", "Sol", "Lab", "La", "Sib", "Si"]

    private func estimateKeyMoodStyle() {
        let t = state.time
        kickTimes.removeAll { t - $0 > 8 }
        hatTimes.removeAll { t - $0 > 8 }
        guard state.section != .silence else { return }

        // Key (Krumhansl-Schmuckler)
        var bestR: Float = -2, bestKey = 0, minor = false
        for root in 0..<12 {
            let rotated = (0..<12).map { chroma[($0 + root) % 12] }
            for (isMinor, profile) in [(false, Self.majorProfile), (true, Self.minorProfile)] {
                let r = correlation(rotated, profile)
                if r > bestR { bestR = r; bestKey = root; minor = isMinor }
            }
        }
        for i in 0..<12 { chroma[i] *= 0.5 }   // forget slowly: ~2 s half-life per estimate
        state.key = "\(Self.noteNames[bestKey]) \(minor ? "mineur" : "majeur")"

        // Arousal from tempo + rhythmic density
        let bpmN = Float(min(1, max(0, (state.bpm - 70) / 80)))
        let kickRate = min(1, Float(kickTimes.count) / 8 / 2.5)
        let hatRate = min(1, Float(hatTimes.count) / 8 / 6)
        let arousal = 0.4 * bpmN + 0.3 * kickRate + 0.3 * hatRate
        switch (minor, arousal > 0.5) {
        case (false, true): state.mood = .euphoric
        case (true, true): state.mood = .intense
        case (false, false): state.mood = .chill
        case (true, false): state.mood = .melancholic
        }

        // Style guess (heuristic, not a trained classifier)
        let recentKicks = kickOnBeat.suffix(32)
        let fourOnFloor = recentKicks.isEmpty ? 0 : Float(recentKicks.filter { $0 }.count) / Float(recentKicks.count)
        let bpm = state.bpm
        state.style = switch true {
        case bpm == 0: "—"
        case bpm >= 160 && hatRate > 0.4: "Drum & Bass"
        case fourOnFloor > 0.75 && bpm >= 118 && bpm < 135: "House / Techno"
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
