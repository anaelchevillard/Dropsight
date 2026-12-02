#if canImport(Accelerate)
import Accelerate
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CoreML)
import CoreML
#endif
import Foundation

/// Neural beat / downbeat tracking with "Beat This!" (Foscarin, Schlüter & Widmer, ISMIR 2024, MIT licence),
/// converted to Core ML. Input: log-mel spectrogram of 22.05 kHz mono audio, 50 frames per second, 30 s windows.
/// Output: beat and downbeat logits per frame. Used to recalibrate the analyzer's own beat grid.
public final class BeatThis {
    public static let sampleRate = 22050.0, fps = 50.0, frames = 1500
    static let hop = 441, nFFT = 1024, nMels = 128, bins = 513

    #if canImport(CoreML)
    let model: MLModel

    /// nil when the model files are not found (the analyzer then runs on its own).
    public init?() {
        guard let url = Self.modelURL(), let m = try? MLModel(contentsOf: url) else { return nil }
        model = m
    }
    #else
    // shortcut: no Core ML off Apple platforms, so no neural beats there yet; an ONNX Runtime port of the model is next.
    public init?() { return nil }
    #endif

    /// The app ships the model in Contents/Resources; dev builds, tests and ShowEval use the repo's Models folder.
    static func modelURL() -> URL? {
        var c: [URL] = []
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("BeatThis.mlmodelc")) }
        c.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Models/BeatThis.mlmodelc"))
        return c.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Spectrogram (same as torchaudio MelSpectrogram + log1p(1000 x) in the original)

    static let window: [Float] = (0..<nFFT).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(nFFT)) }   // periodic Hann
    static let fbank: [Float] = {        // bins × mels, Slaney mel scale, no normalisation, 30 Hz ... 11 kHz
        func mel(_ f: Double) -> Double { f < 1000 ? 3 * f / 200 : 15 + 27 * log(f / 1000) / log(6.4) }
        func hz(_ m: Double) -> Double { m < 15 ? 200 * m / 3 : 1000 * exp((m - 15) * log(6.4) / 27) }
        let lo = mel(30), hi = mel(11000)
        let f = (0..<(nMels + 2)).map { hz(lo + (hi - lo) * Double($0) / Double(nMels + 1)) }
        var fb = [Float](repeating: 0, count: bins * nMels)
        for k in 0..<bins {
            let fk = Double(k) * sampleRate / 2 / Double(bins - 1)
            for m in 0..<nMels {
                let down = (fk - f[m]) / (f[m + 1] - f[m]), up = (f[m + 2] - fk) / (f[m + 2] - f[m + 1])
                fb[k * nMels + m] = Float(max(0, min(down, up)))
            }
        }
        return fb
    }()
    static let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)!

    /// Log-mel frames (row-major, `nMels` per frame) of 22.05 kHz audio, centred frames like torchaudio.
    public static func logMel(_ x: [Float]) -> [Float] {
        let n = x.count, half = nFFT / 2
        guard n > half else { return [] }
        let count = 1 + n / hop
        func at(_ i: Int) -> Float {            // reflect padding
            var j = i
            if j < 0 { j = -j }
            if j >= n { j = 2 * (n - 1) - j }
            return x[max(0, min(n - 1, j))]
        }
        let norm = 1 / sqrt(Float(nFFT))      // torchaudio's normalized="frame_length"
        var mags = [Float](repeating: 0, count: count * bins)
        var frame = [Float](repeating: 0, count: nFFT)
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        for t in 0..<count {
            let start = t * hop - half
            if start >= 0, start + nFFT <= n {
                vDSP.multiply(x[start..<(start + nFFT)], window, result: &frame)
            } else {
                for i in 0..<nFFT { frame[i] = at(start + i) * window[i] }
            }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &sc, 1, vDSP_Length(half)) }
                    }
                    fft.forward(input: sc, output: &sc)
                    // zrip output is 2× the DFT; DC and Nyquist are packed in [0]
                    let o = t * bins
                    mags[o] = abs(rp[0]) / 2 * norm
                    mags[o + half] = abs(ip[0]) / 2 * norm
                    for k in 1..<half { mags[o + k] = sqrt(rp[k] * rp[k] + ip[k] * ip[k]) / 2 * norm }
                }
            }
        }
        var mel = [Float](repeating: 0, count: count * nMels)
        vDSP_mmul(mags, 1, fbank, 1, &mel, 1, vDSP_Length(count), vDSP_Length(nMels), vDSP_Length(bins))
        return mel.map { log1p(1000 * $0) }
    }

    /// Resamples mono audio (to 22.05 kHz by default).
    public static func resample(_ x: [Float], from sr: Double, to sampleRate: Double = sampleRate) -> [Float] {
        guard sr != sampleRate, !x.isEmpty else { return x }
        #if !canImport(AVFoundation)
        return PortableDSP.resample(x, from: sr, to: sampleRate)
        #else
        guard let inF = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1),
              let outF = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let conv = AVAudioConverter(from: inF, to: outF),
              let inB = AVAudioPCMBuffer(pcmFormat: inF, frameCapacity: AVAudioFrameCount(x.count)) else { return [] }
        inB.frameLength = inB.frameCapacity
        x.withUnsafeBufferPointer { inB.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        let cap = AVAudioFrameCount(Double(x.count) * sampleRate / sr) + 1024
        guard let outB = AVAudioPCMBuffer(pcmFormat: outF, frameCapacity: cap) else { return [] }
        var fed = false
        _ = conv.convert(to: outB, error: nil) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true; status.pointee = .haveData; return inB
        }
        return Array(UnsafeBufferPointer(start: outB.floatChannelData![0], count: Int(outB.frameLength)))
        #endif
    }

    // MARK: - Model

    #if canImport(CoreML)
    /// Logits for up to 1500 frames of log-mel (padded with silence on the left).
    func logits(_ spect: ArraySlice<Float>) -> (beat: [Float], down: [Float])? {
        let T = spect.count / Self.nMels, F = Self.frames
        guard T > 0, T <= F, let a = try? MLMultiArray(shape: [1, NSNumber(value: F), NSNumber(value: Self.nMels)], dataType: .float32) else { return nil }
        let p = a.dataPointer.bindMemory(to: Float.self, capacity: F * Self.nMels)
        p.initialize(repeating: 0, count: F * Self.nMels)
        spect.withUnsafeBufferPointer { (p + (F - T) * Self.nMels).update(from: $0.baseAddress!, count: spect.count) }
        guard let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["spect": a])),
              let b = out.featureValue(for: "beat")?.multiArrayValue, let d = out.featureValue(for: "downbeat")?.multiArrayValue else { return nil }
        func read(_ m: MLMultiArray) -> [Float] { (F - T..<F).map { m[$0].floatValue } }
        return (read(b), read(d))
    }
    #else
    func logits(_ spect: ArraySlice<Float>) -> (beat: [Float], down: [Float])? { nil }
    #endif

    /// Beats and downbeats (seconds from the start of the audio) of a whole piece, in 30 s chunks overlapping by
    /// the 6-frame border the model was not trained on (as in the original inference code).
    public func track(samples x: [Float]) -> (beats: [Double], downbeats: [Double]) {
        let spect = Self.logMel(x)
        let n = spect.count / Self.nMels, F = Self.frames, M = Self.nMels, border = 6
        guard n > 0 else { return ([], []) }
        var beat = [Float](repeating: -1000, count: n), down = beat
        var starts = Array(stride(from: -border, to: n - border, by: F - 2 * border))
        if n > F - 2 * border { starts[starts.count - 1] = n - (F - border) }
        var chunk = [Float](repeating: 0, count: F * M)
        for s in starts.reversed() {              // earlier chunks win where they overlap
            for i in 0..<F { let f = s + i; for m in 0..<M { chunk[i * M + m] = f >= 0 && f < n ? spect[f * M + m] : 0 } }
            guard let (b, d) = logits(chunk[...]) else { continue }
            for i in border..<(F - border) where s + i >= 0 && s + i < n { beat[s + i] = b[i]; down[s + i] = d[i] }
        }
        return Self.peaks(beat: beat, down: down)
    }

    /// Beats of the last 30 s of audio (22.05 kHz), times relative to the end of the audio (negative).
    public func recent(samples x: [Float]) -> (beats: [Double], downbeats: [Double]) {
        let spect = Self.logMel(x)
        let n = spect.count / Self.nMels, use = min(n, Self.frames)
        guard use > 0, let (b, d) = logits(spect[((n - use) * Self.nMels)...]) else { return ([], []) }
        let p = Self.peaks(beat: b, down: d)
        let shift = Double(n - use) / Self.fps - Double(x.count) / Self.sampleRate   // frame f is at f × hop / sr
        return (p.beats.map { $0 + shift }, p.downbeats.map { $0 + shift })
    }

    /// Local maxima over ±3 frames with logit > 0; downbeats snapped to the nearest beat.
    static func peaks(beat: [Float], down: [Float]) -> (beats: [Double], downbeats: [Double]) {
        func pick(_ a: [Float]) -> [Int] {
            var out: [Int] = []
            for i in a.indices where a[i] > 0 {
                let w = a[max(0, i - 3)...min(a.count - 1, i + 3)]
                if a[i] == w.max()!, out.last.map({ i - $0 > 1 }) ?? true { out.append(i) }
            }
            return out
        }
        let b = pick(beat).map { Double($0) / fps }
        var d = pick(down).map { Double($0) / fps }
        if !b.isEmpty { d = Array(Set(d.map { t in b.min { abs($0 - t) < abs($1 - t) }! })).sorted() }
        return (b, d)
    }
}

/// A beat grid fitted on neural beats: tempo, one beat time, the latest downbeat.
public struct BeatGrid: Equatable {
    public var period: Double
    public var beat: Double
    public var downbeat: Double?

    public init(period: Double, beat: Double, downbeat: Double?) { self.period = period; self.beat = beat; self.downbeat = downbeat }

    /// Least-squares fit on the beats in [t0, t1]; nil when there are too few or they don't form a steady pulse.
    public static func fit(beats: [Double], downbeats: [Double], from t0: Double, to t1: Double) -> BeatGrid? {
        let b = beats.filter { $0 >= t0 && $0 <= t1 }
        guard b.count >= 8 else { return nil }
        let ibi = zip(b.dropFirst(), b).map { $0 - $1 }.sorted()
        let med = ibi[ibi.count / 2]
        guard med > 60.0 / 210, med < 60.0 / 55, Double(ibi.filter { abs($0 - med) / med < 0.1 }.count) >= 0.75 * Double(ibi.count) else { return nil }
        // beat numbers counted step by step (the median is quantised to 20 ms frames: dividing the whole span by it
        // drifts by a beat after ~25 beats)
        var idx = [0.0]
        for (t, p) in zip(b.dropFirst(), b) { idx.append(idx.last! + max(1, ((t - p) / med).rounded())) }
        let mi = idx.reduce(0, +) / Double(idx.count), mt = b.reduce(0, +) / Double(b.count)
        var sxy = 0.0, sxx = 0.0
        for (i, t) in zip(idx, b) { sxy += (i - mi) * (t - mt); sxx += (i - mi) * (i - mi) }
        guard sxx > 0 else { return nil }
        let period = sxy / sxx, a0 = mt - mi * period
        // the beats must sit on the grid (breakbeats and rubato give a loose fit: better no grid than a wrong one)
        let rms = sqrt(zip(idx, b).reduce(0) { $0 + pow($1.1 - (a0 + $1.0 * period), 2) } / Double(b.count))
        guard rms < 0.035 else { return nil }
        let d = downbeats.filter { $0 >= t0 && $0 <= t1 }.last
        return BeatGrid(period: period, beat: a0, downbeat: d)
    }
}

/// Live use: keeps the last 30 s of audio and turns the model's beats into a grid for the analyzer.
public final class NeuralFollower {
    public let net: BeatThis
    let rate: Double
    private var raw: [Float] = []

    public init(net: BeatThis, sampleRate: Double) { self.net = net; rate = sampleRate }

    public func push(_ x: [Float]) {
        raw += x
        let cap = Int(rate * 30)
        if raw.count > cap + Int(rate * 5) { raw.removeFirst(raw.count - cap) }
    }

    /// The last 30 s, to hand to `grid` on another thread.
    public func snapshot() -> [Float] { Array(raw.suffix(Int(rate * 30))) }

    /// Grid from the beats of the last 12 s of `window` (the model is unsure at the very end), `endTime` = analyzer time
    /// of the window's last sample. ~0.1 s of work: call it off the audio thread.
    public func grid(window: [Float], endTime: Double) -> BeatGrid? {
        guard window.count >= Int(rate * 8) else { return nil }
        let r = net.recent(samples: BeatThis.resample(window, from: rate))
        return BeatGrid.fit(beats: r.beats.map { $0 + endTime }, downbeats: r.downbeats.map { $0 + endTime },
                            from: endTime - 12, to: endTime - 0.3)
    }
}
