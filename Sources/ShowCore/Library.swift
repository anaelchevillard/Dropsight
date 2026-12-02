#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// Audio fingerprint: one hash per frame, made of the strongest frequency in each of 5 bands (86 Hz – 2.8 kHz).
/// A hash looks at one frame only, so a DJ's tempo change with key lock (time stretched, pitch kept) keeps them;
/// without key lock the pitch moves with the tempo, which `pitch` undoes.
public enum AudioPrint {
    public static let sampleRate = 11025.0
    static let n = 1024, hop = 512
    public static let frame = Double(hop) / sampleRate
    static let bands: [(lo: Int, hi: Int, shift: Int)] = [(8, 16, 0), (16, 32, 0), (32, 64, 1), (64, 128, 2), (128, 256, 3)]

    /// One hash per frame of mono audio at `sampleRate`; 0 = too quiet to say. `pitch`: how much higher the audio
    /// sounds than the original (1.03 = played 3 % faster without key lock).
    public static func hashes(_ x: [Float], pitch: Double = 1) -> [UInt32] {
        guard x.count >= n, let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self) else { return [] }
        let win = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        var re = [Float](repeating: 0, count: n / 2), im = re, mag = re, out: [UInt32] = []
        out.reserveCapacity(x.count / hop)
        for start in stride(from: 0, through: x.count - n, by: hop) {
            let f = vDSP.multiply(x[start..<start + n], win)
            if vDSP.rootMeanSquare(f) < 0.002 { out.append(0); continue }
            re.withUnsafeMutableBufferPointer { r in
                im.withUnsafeMutableBufferPointer { i in
                    var sc = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    f.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &sc, 1, vDSP_Length(n / 2)) }
                    fft.forward(input: sc, output: &sc)
                    vDSP.squareMagnitudes(sc, result: &mag)
                }
            }
            var h: UInt32 = 0
            for b in bands {
                // the band of the original pitch, read where it sits now
                let lo = Int((Double(b.lo) * pitch).rounded()), hi = min(n / 2, Int((Double(b.hi) * pitch).rounded()))
                let peak = vDSP.indexOfMaximum(mag[lo..<hi]).0
                let bin = min(b.hi - b.lo - 1, Int(Double(Int(peak) + lo) / pitch) - b.lo)
                h = h << 5 | UInt32(max(0, bin) >> b.shift)
            }
            out.append(h | 1 << 31)     // never 0
        }
        return out
    }
}

/// One analysed track of the DJ's library: its sections from the whole-file analysis, and its fingerprint.
public struct LibraryTrack: Codable, Sendable {
    public struct Mark: Codable, Sendable, Equatable {
        public var t: Double
        public var section: Section
    }
    public var path: String
    public var name: String
    public var stamp: Double           // file's modification date: changed file = analysed again
    public var bpm: Double
    public var duration: Double
    public var sections: [Mark]
    public var prints: [UInt32]

    public init(path: String, name: String, stamp: Double, bpm: Double, duration: Double, sections: [Mark], prints: [UInt32]) {
        self.path = path; self.name = name; self.stamp = stamp; self.bpm = bpm; self.duration = duration
        self.sections = sections; self.prints = prints
    }

    /// Analyses mono audio: sections with hindsight (Timeline) and fingerprint. `nets`: the AI models, loaded once
    /// by the caller when it analyses many files.
    public init(path: String, name: String, stamp: Double, samples: [Float], sampleRate: Double,
                nets: (BeatThis?, StyleNet?) = (BeatThis(), StyleNet())) {
        let tl = Timeline.analyze(samples: samples, sampleRate: sampleRate, beatNet: nets.0, styleNet: nets.1)
        var marks: [Mark] = []
        for s in tl.states where s.section != marks.last?.section {
            marks.append(Mark(t: max(marks.last?.t ?? 0, s.sectionStart), section: s.section))
        }
        let bpms = tl.states.map(\.bpm).filter { $0 > 0 }.sorted()
        self.init(path: path, name: name, stamp: stamp, bpm: bpms.isEmpty ? 0 : bpms[bpms.count / 2], duration: tl.duration,
                  sections: marks, prints: AudioPrint.hashes(BeatThis.resample(samples, from: sampleRate, to: AudioPrint.sampleRate)))
    }

    /// Puts what the file analysis knows about `pos` (s into the track, played `rate` × faster) into the live state:
    /// the section, and the exact countdown to the drop.
    public func apply(to s: inout MusicState, at pos: Double, rate: Double) {
        guard let i = sections.lastIndex(where: { $0.t <= pos }) else { return }
        let m = sections[i], since = (pos - m.t) / rate
        if s.section != m.section {
            s.section = m.section
            s.sectionStart = s.time - since
            s.sectionStartBeat = s.beatCount - Int((since / s.period).rounded())
        }
        s.dropETA = .infinity; s.dropKnown = false
        guard m.section == .buildup || m.section == .breakdown,
              let d = sections[(i + 1)...].first(where: { $0.section != .buildup && $0.section != .breakdown }), d.section == .drop
        else { return }
        let beats = (d.t - pos) / rate / s.period
        if beats <= 64 { s.dropETA = beats; s.dropKnown = true }
    }
}

/// The whole library, searchable by sound.
public struct LibraryIndex: Sendable {
    public let tracks: [LibraryTrack]
    let index: [UInt32: [UInt64]]       // hash → track << 32 | frame

    public init(_ tracks: [LibraryTrack]) {
        self.tracks = tracks.map { var t = $0; t.prints = []; return t }    // only the index needs them: half the memory
        var ix: [UInt32: [UInt64]] = [:]
        for (t, tr) in tracks.enumerated() {
            for (f, h) in tr.prints.enumerated() where h != 0 { ix[h, default: []].append(UInt64(t) << 32 | UInt64(f)) }
        }
        index = ix
    }

    public struct Match: Equatable, Sendable {
        public var track: Int
        public var time: Double      // s into the track at the end of what was heard
        public var rate: Double      // track seconds per second heard
        public var votes: Int
    }

    /// The track heard in `x` (mono at AudioPrint.sampleRate, the last seconds) when the live tempo is `bpm`
    /// (0 = unknown), or nil when no track stands out.
    public func match(_ x: [Float], bpm: Double) -> Match? {
        guard !tracks.isEmpty else { return nil }
        // Key lock on (pitch kept) or off (pitch follows the tempo): a few pitches tried
        var tries: [Double: [UInt32]] = [1: AudioPrint.hashes(x)]
        if bpm > 0 {
            for p in Set(tracks.map { (Self.rate(bpm, $0.bpm) * 50).rounded() / 50 }) where p != 1 { tries[p] = AudioPrint.hashes(x, pitch: p) }
        }
        var votes: [Int: [Int: Int]] = [:]          // track → offset bucket (3 frames) → votes
        for (pitch, q) in tries {
            for (i, h) in q.enumerated() where h != 0 {
                guard let hits = index[h], hits.count < 300 else { continue }   // too common (silence, a sustained note)
                for e in hits {
                    let t = Int(e >> 32), f = Double(e & 0xFFFF_FFFF), r = Self.rate(bpm, tracks[t].bpm)
                    if pitch != 1, abs(r - pitch) > 0.011 { continue }
                    votes[t, default: [:]][Int(((f - Double(i) * r) / 3).rounded()), default: 0] += 1
                }
            }
        }
        var best: [(track: Int, bucket: Int, votes: Int)] = votes.map { t, b in
            let top = b.keys.map { k in (k, (b[k - 1] ?? 0) + b[k]! + (b[k + 1] ?? 0)) }.max { $0.1 < $1.1 }!
            return (t, top.0, top.1)
        }
        best.sort { $0.votes > $1.votes }
        let heard = tries[1]!.filter { $0 != 0 }.count
        guard let top = best.first, top.votes >= max(10, heard / 8), top.votes >= 2 * (best.dropFirst().first?.votes ?? 0) else { return nil }
        let r = Self.rate(bpm, tracks[top.track].bpm)
        return Match(track: top.track, time: (Double(top.bucket * 3) + Double(tries[1]!.count) * r) * AudioPrint.frame,
                     rate: r, votes: top.votes)
    }

    /// Track seconds per second heard: live tempo over the file's, read as half or double time when that is closer.
    static func rate(_ live: Double, _ file: Double) -> Double {
        guard live > 0, file > 0 else { return 1 }
        let r = [0.5, 1, 2].map { live * $0 / file }.min { abs(log($0)) < abs(log($1)) }!
        return abs(r - 1) <= 0.12 ? r : 1
    }
}
