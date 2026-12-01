import Foundation

/// A 2-minute synthetic DJ set to try the show without music: groove, break, snare-roll build,
/// fake drop, drop, then a mix into a second track (other key and sound) with its own drop.
public enum DemoSet {
    struct Part {
        var seconds: Double
        var kick: Float = 0.8, bass: Float = 0.3, hats: Float = 0.1
        var roll = false
        var chord: [Double]
        var kickHz = 55.0, bassHz = 50.0
    }

    public static func render(sampleRate sr: Double = 48000, bpm: Double = 126) -> [Float] {
        let a = [261.6, 329.6, 392.0], b = [370.0, 440.0, 554.4]
        let trackA = [Part(seconds: 16, chord: a), Part(seconds: 12, kick: 0, bass: 0, chord: a),
                      Part(seconds: 8, kick: 0, bass: 0, hats: 0.2, roll: true, chord: a),
                      Part(seconds: 0.48, kick: 0.9, bass: 0.4, chord: a),
                      Part(seconds: 4, kick: 0, bass: 0, hats: 0.2, roll: true, chord: a),
                      Part(seconds: 30, kick: 0.9, bass: 0.4, chord: a)]
        let trackB = [Part(seconds: 30, bass: 0.5, hats: 0.03, chord: b, kickHz: 45, bassHz: 73),
                      Part(seconds: 10, kick: 0, bass: 0, hats: 0.03, chord: b),
                      Part(seconds: 8, kick: 0, bass: 0, hats: 0.2, roll: true, chord: b),
                      Part(seconds: 20, kick: 0.9, bass: 0.6, hats: 0.05, chord: b, kickHz: 45, bassHz: 73)]
        let x = render(trackA, sr: sr, bpm: bpm), y = render(trackB, sr: sr, bpm: bpm)
        let fade = Int(16 * sr)                                   // DJ cross-fade
        var out = Array(x[0..<(x.count - fade)])
        for i in 0..<fade { let k = Float(i) / Float(fade); out.append(x[x.count - fade + i] * (1 - k) + y[i] * k) }
        out += y[fade...]
        return out.map { $0 * 0.5 }
    }

    private static func render(_ parts: [Part], sr: Double, bpm: Double) -> [Float] {
        var out: [Float] = []
        var rng = SystemRandomNumberGenerator()
        var t0 = 0.0
        for p in parts {
            let n = Int(p.seconds * sr)
            out.reserveCapacity(out.count + n)
            for i in 0..<n {
                let t = t0 + Double(i) / sr
                let beat = t * bpm / 60
                let tb = (beat - floor(beat)) * 60 / bpm
                let th = ((beat + 0.5) - floor(beat + 0.5)) * 60 / bpm
                var v = p.kick * Float(sin(2 * .pi * p.kickHz * tb) * exp(-tb / 0.08))
                v += p.bass * Float(sin(2 * .pi * p.bassHz * t)) * Float(min(1, tb / 0.1))
                v += Float.random(in: -1...1, using: &rng) * Float(exp(-th / 0.02)) * p.hats
                for f in p.chord { v += 0.06 * Float(sin(2 * .pi * f * t)) }
                if p.roll {
                    let prog = Double(i) / Double(n)
                    let div = prog < 0.5 ? 2.0 : 4.0
                    let ts = ((beat * div) - floor(beat * div)) * 60 / bpm / div
                    v += Float.random(in: -1...1, using: &rng) * Float(exp(-ts / 0.03)) * Float(0.1 + 0.4 * prog)
                }
                out.append(v)
            }
            t0 += p.seconds
        }
        return out
    }
}
