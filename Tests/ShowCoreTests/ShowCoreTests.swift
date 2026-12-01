import XCTest
@testable import ShowCore

final class ShowCoreTests: XCTestCase {
    /// Synthetic track: kick on every beat, hi-hat on off-beats.
    func synth(bpm: Double, seconds: Double, amp: (Double) -> Float) -> [Float] {
        let sr = 48000.0
        var rng = SystemRandomNumberGenerator()
        return (0..<Int(seconds * sr)).map { i in
            let t = Double(i) / sr
            let beat = t * bpm / 60
            let tb = (beat - floor(beat)) * 60 / bpm
            let th = ((beat + 0.5) - floor(beat + 0.5)) * 60 / bpm
            let kick = Float(sin(2 * .pi * 55 * tb) * exp(-tb / 0.08))
            let hat = Float.random(in: -1...1, using: &rng) * Float(exp(-th / 0.02)) * 0.1
            return amp(t) * kick + hat
        }
    }

    func feed(_ a: MusicAnalyzer, _ s: [Float], onChunk: (MusicState) -> Void = { _ in }) {
        var i = 0
        while i < s.count { a.process(Array(s[i..<min(i + 1024, s.count)])); onChunk(a.state); i += 1024 }
    }

    func testTempo() {
        for bpm in [100.0, 128, 140] {
            let a = MusicAnalyzer()
            feed(a, synth(bpm: bpm, seconds: 15) { _ in 0.8 })
            XCTAssertEqual(a.state.bpm, bpm, accuracy: 2, "bpm \(bpm)")
        }
    }

    func testDropDetected() {
        let a = MusicAnalyzer()
        var firstDrop: Double?
        feed(a, synth(bpm: 128, seconds: 20) { $0 < 13 ? 0.1 : 0.9 }) {
            if $0.section == .drop, firstDrop == nil { firstDrop = $0.time }
        }
        XCTAssertEqual(firstDrop ?? 0, 13.5, accuracy: 1.5)
    }

    func testRenderSize() {
        let e = ShowEngine(ledCount: 150)
        var s = MusicState(); s.section = .drop; s.bpm = 128; s.period = 60 / 128
        XCTAssertEqual(e.render(s, at: 0.1).count, 450)
    }

    func testDDPSplitsPackets() {
        let p = DDP.packets([UInt8](repeating: 7, count: 500 * 3), sequence: 3)
        XCTAssertEqual(p.count, 2)
        XCTAssertEqual(p[0].count, 10 + 1440)
        XCTAssertEqual(p[0][0], 0x40)            // no push on first
        XCTAssertEqual(p[1][0], 0x41)            // push on last
        XCTAssertEqual(Array(p[1][4..<8]), [0, 0, 0x05, 0xA0])   // offset 1440
        XCTAssertEqual(Array(p[1][8..<10]), [0, 60])             // 60 bytes left
    }
}
