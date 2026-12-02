#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation

/// Whole-track pre-analysis: two passes (the 2nd starts with tempo, loudness and key already known),
/// then fixes with hindsight: drops snapped to their exact beat, exact countdown to every drop.
public struct Timeline {
    public let hop: Double
    public private(set) var states: [MusicState]

    public static func analyze(samples: [Float], sampleRate: Double, vocalsAt: (Double) -> Float = { _ in 0 },
                               progress: (Double) -> Void = { _ in },
                               beatNet: BeatThis? = BeatThis(), styleNet: StyleNet? = StyleNet()) -> Timeline {
        let a = MusicAnalyzer(sampleRate: sampleRate)
        let hopN = 512
        // Beat This! on the whole track (with hindsight): its beats re-anchor the analyzer's grid every second
        let nb = beatNet.map { $0.track(samples: BeatThis.resample(samples, from: sampleRate)) }
        // Discogs-EffNet on the whole track: its style replaces the guess from tempo and kicks
        if let net = styleNet, let act = net.activations(samples: BeatThis.resample(samples, from: sampleRate, to: StyleNet.sampleRate)) {
            a.netStyle = net.style(act).style
        }
        progress(0.1)
        var nextGrid = 0.0
        func anchor() {
            guard let nb, a.state.time >= nextGrid else { return }
            nextGrid = a.state.time + 1
            if let g = BeatGrid.fit(beats: nb.beats, downbeats: nb.downbeats, from: a.state.time - 8, to: a.state.time + 4) { a.applyGrid(g) }
        }
        stride(from: 0, to: samples.count, by: 8192).forEach { a.process(Array(samples[$0..<min($0 + 8192, samples.count)])); anchor() }
        progress(0.5)
        nextGrid = 0
        a.rewind()
        var states: [MusicState] = []
        states.reserveCapacity(samples.count / hopN + 1)
        var i = 0
        while i < samples.count {
            a.vocals = vocalsAt(a.state.time)
            a.process(Array(samples[i..<min(i + hopN, samples.count)]))
            anchor()
            states.append(a.output)
            i += hopN
            if states.count % 2000 == 0 { progress(0.5 + 0.5 * Double(i) / Double(samples.count)) }
        }
        var tl = Timeline(hop: Double(hopN) / sampleRate, states: states)
        tl.refine()
        progress(1)
        return tl
    }

    /// Hindsight corrections only possible offline.
    mutating func refine() {
        guard states.count > 1 else { return }
        var drops: [Int] = []
        for i in 1..<states.count where states[i].section == .drop && states[i - 1].section != .drop {
            // Snap back to the beat where the energy jumped
            let s = states[i]
            let t0 = s.sectionStart
            let j = max(0, min(i, Int(t0 / hop)))
            for k in j..<i {
                states[k].section = .drop
                states[k].sectionStart = t0
                states[k].sectionStartBeat = s.sectionStartBeat
            }
            drops.append(j)
        }
        // Exact countdown to the next drop, for every frame of the preceding build-up / break
        var next = drops.makeIterator(), target = next.next()
        for i in states.indices {
            while let d = target, d <= i { target = next.next() }
            guard let d = target, states[i].section == .buildup || states[i].section == .breakdown else {
                if states[i].section != .buildup { states[i].dropETA = .infinity }
                continue
            }
            let beats = (states[d].sectionStart - states[i].time) / states[i].period
            states[i].dropETA = beats <= 64 ? beats : .infinity
            states[i].dropKnown = beats <= 64
        }
    }

    public func state(at t: Double) -> MusicState {
        guard !states.isEmpty else { return MusicState() }
        return states[min(states.count - 1, max(0, Int(t / hop)))]
    }

    public var duration: Double { Double(states.count) * hop }
}

public enum AudioFile {
    #if canImport(AVFoundation)
    /// Decodes any file AVFoundation reads into mono Float32.
    public static func mono(url: URL) throws -> (samples: [Float], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "AudioFile", code: 1)
        }
        try file.read(into: buf)
        let n = Int(buf.frameLength), ch = Int(fmt.channelCount)
        var mono = [Float](repeating: 0, count: n)
        if let data = buf.floatChannelData {
            for c in 0..<ch { for i in 0..<n { mono[i] += data[c][i] } }
            if ch > 1 { for i in 0..<n { mono[i] /= Float(ch) } }
        }
        return (mono, fmt.sampleRate)
    }
    #else
    /// Decodes any file ffmpeg reads into mono Float32 at 44.1 kHz (ffmpeg must be installed).
    public static func mono(url: URL) throws -> (samples: [Float], sampleRate: Double) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["ffmpeg", "-v", "error", "-i", url.path, "-f", "f32le", "-ac", "1", "-ar", "44100", "-"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw NSError(domain: "AudioFile", code: Int(p.terminationStatus)) }
        return (data.withUnsafeBytes { b in (0..<b.count / 4).map { b.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }, 44100)
    }
    #endif
}

/// Beat-tracking evaluation (MIREX-style F-measure with a ±70 ms window).
public enum BeatEval {
    public static func fMeasure(estimated: [Double], reference: [Double], tolerance: Double = 0.07) -> Double {
        guard !estimated.isEmpty, !reference.isEmpty else { return 0 }
        var used = Set<Int>(), hits = 0
        for r in reference {
            if let j = estimated.indices.first(where: { !used.contains($0) && abs(estimated[$0] - r) <= tolerance }) {
                used.insert(j); hits += 1
            }
        }
        let p = Double(hits) / Double(estimated.count), rc = Double(hits) / Double(reference.count)
        return p + rc > 0 ? 2 * p * rc / (p + rc) : 0
    }

    /// Runs the analyzer over a file and returns detected beat and downbeat times.
    /// With `neural`, simulates the live app: the model re-anchors the grid every 2 s from the last 30 s heard.
    public static func track(samples: [Float], sampleRate: Double, neural: BeatThis? = nil) -> (beats: [Double], downbeats: [Double], bpm: Double) {
        let a = MusicAnalyzer(sampleRate: sampleRate)
        let follower = neural.map { NeuralFollower(net: $0, sampleRate: sampleRate) }
        let every = Int(2 * sampleRate)
        var beats: [Double] = [], downs: [Double] = []
        var lastCount = 0, i = 0
        while i < samples.count {
            let chunk = Array(samples[i..<min(i + 512, samples.count)])
            a.process(chunk)
            if let f = follower {
                f.push(chunk)
                if (i / 512) % (every / 512) == 0, let g = f.grid(window: f.snapshot(), endTime: a.state.time) { a.applyGrid(g) }
            }
            let o = a.output
            if o.beatCount != lastCount, o.bpm > 0 {
                beats.append(o.beatTime)
                if o.beatInBar == 0 { downs.append(o.beatTime) }
            }
            lastCount = o.beatCount
            i += 512
        }
        return (beats, downs, a.output.bpm)
    }
}
