import ShowCore
import XCTest

final class BeatThisTests: XCTestCase {
    /// A synthetic 4/4 loop at 128 BPM (kick on every beat, clap on 2 and 4, off-beat hats), 22.05 kHz.
    private func loop(seconds: Double, bpm: Double = 128) -> [Float] {
        let sr = BeatThis.sampleRate, n = Int(seconds * sr), period = 60 / bpm
        var x = [Float](repeating: 0, count: n)
        var rng = SystemRandomNumberGenerator()
        var b = 0
        while Double(b) * period < seconds {
            let t0 = Int(Double(b) * period * sr)
            for i in 0..<Int(0.15 * sr) where t0 + i < n {           // kick: falling sine
                let t = Double(i) / sr
                x[t0 + i] += Float(0.9 * exp(-t * 25) * sin(2 * .pi * (50 + 80 * exp(-t * 40)) * t))
            }
            if b % 2 == 1 { for i in 0..<Int(0.08 * sr) where t0 + i < n { x[t0 + i] += Float.random(in: -0.4...0.4, using: &rng) * Float(exp(-Double(i) / sr * 30)) } }
            let h = t0 + Int(period / 2 * sr)
            for i in 0..<Int(0.03 * sr) where h + i < n { x[h + i] += Float.random(in: -0.15...0.15, using: &rng) }
            b += 1
        }
        return x
    }

    func testLogMelShape() {
        let x = (0..<22050).map { Float(sin(2 * .pi * 1000 * Double($0) / 22050)) }
        let s = BeatThis.logMel(x)
        XCTAssertEqual(s.count, (1 + 22050 / 441) * 128)
        let mid = Array(s[(25 * 128)..<(26 * 128)])
        let peak = mid.indices.max { mid[$0] < mid[$1] }!
        XCTAssertEqual(peak, 37, accuracy: 1, "1 kHz is mel band 37 of 128 (30 Hz–11 kHz, Slaney)")
    }

    func testModelFindsTheBeat() throws {
        guard let net = BeatThis() else { throw XCTSkip("model files missing") }
        let r = net.track(samples: loop(seconds: 20))
        XCTAssertGreaterThan(r.beats.count, 35)
        let g = try XCTUnwrap(BeatGrid.fit(beats: r.beats, downbeats: r.downbeats, from: 4, to: 18))
        XCTAssertEqual(60 / g.period, 128, accuracy: 1)
        let off = (g.beat / g.period - (g.beat / g.period).rounded()) * g.period    // kicks are at k × period
        XCTAssertEqual(off, 0, accuracy: 0.03)
    }

    /// The neural grid drives what the lights see; the analysis keeps its own beat clock; tap wins.
    func testGridDrivesTheLightsOnly() {
        let a = MusicAnalyzer(sampleRate: 22050)
        a.process([Float](repeating: 0, count: 22050 * 2))
        let own = a.state
        a.applyGrid(BeatGrid(period: 60.0 / 140, beat: 1.0, downbeat: 1.0))
        let o = a.output
        XCTAssertEqual(o.bpm, 140, accuracy: 0.01)
        XCTAssertEqual(o.tempoSource, "IA")
        let phase = (o.beatTime - 1.0) / (60.0 / 140)
        XCTAssertEqual(phase, phase.rounded(), accuracy: 0.01, "on the grid")
        XCTAssertEqual(o.beatInBar, 2, "the grid's downbeat at 1.0 s, now ~2 s = 3rd beat of the bar")
        XCTAssertEqual(a.state.beatTime, own.beatTime, "analysis clock untouched")
        XCTAssertGreaterThanOrEqual(o.beatCount, own.beatCount - 1, "beat count carries on")
        // tap tempo wins over the model
        a.tap(at: 2.0); a.tap(at: 2.5); a.tap(at: 3.0)
        a.applyGrid(BeatGrid(period: 60.0 / 140, beat: 1.0, downbeat: nil))
        XCTAssertEqual(a.output.bpm, 120, accuracy: 0.5)
    }

    func testFitRejectsLooseBeats() {
        let jitter = (0..<16).map { Double($0) * 0.5 + ($0 % 2 == 0 ? 0.06 : -0.06) }
        XCTAssertNil(BeatGrid.fit(beats: jitter, downbeats: [], from: 0, to: 10))
        let steady = (0..<16).map { Double($0) * 0.5 }
        XCTAssertEqual(BeatGrid.fit(beats: steady, downbeats: [0, 2], from: 0, to: 10)?.period ?? 0, 0.5, accuracy: 0.001)
    }
}
