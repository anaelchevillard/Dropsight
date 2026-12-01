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
        var z = Zone(); z.ledCount = 150
        var w = Zone(); w.ledCount = 20; w.rgbw = true; w.offset = 150
        let e = ShowEngine(zones: [z, w])
        var s = MusicState(); s.section = .drop; s.bpm = 128; s.period = 60 / 128
        for sec in Section.allCases {
            s.section = sec
            let c = e.render(s, at: 0.5)
            XCTAssertEqual(c.count, 170)
            XCTAssertTrue(c.allSatisfy { $0.x.isFinite && $0.x >= 0 && $0.x <= 1 }, "\(sec)")
        }
        let c = e.render(s, at: 0.6)
        XCTAssertEqual(e.bytes(zone: 0, from: c).count, 450)
        XCTAssertEqual(e.bytes(zone: 1, from: c).count, 80)
    }

    func testTimelineAnticipatesDrop() {
        let s = synth(bpm: 128, seconds: 24) { $0 < 14 ? 0.1 : 0.9 }
        let tl = Timeline.analyze(samples: s, sampleRate: 48000)
        let first = tl.states.first { $0.section == .drop }
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.sectionStart ?? 0, 14, accuracy: 0.6)
    }

    func testProtocols() {
        let art = ArtNet.dmx(universe: 3, sequence: 1, data: [1, 2, 3])
        XCTAssertEqual(art.count, 18 + 4)
        XCTAssertEqual(Array(art[14..<16]), [3, 0])
        let sacn = SACN.dmx(universe: 1, sequence: 0, data: [9], cid: UUID())
        XCTAssertEqual(sacn.count, 638)
        XCTAssertEqual(sacn[126], 9)
        XCTAssertEqual(WLEDAudioSync.packet(MusicState(), counter: 1, peak: false).count, 44)
        var osc = Data("/show/bpm".utf8) + [0, 0, 0]
        osc += Data(",f".utf8) + [0, 0]
        osc += withUnsafeBytes(of: Float(128).bitPattern.bigEndian) { Data($0) }
        XCTAssertEqual(OSC.parse(osc)?.address, "/show/bpm")
        XCTAssertEqual(OSC.parse(osc)?.args, [128])
        XCTAssertEqual(DDP.packets([1, 2, 3, 4], sequence: 1, rgbw: true, pixelOffset: 10)[0][7], 40)
    }

    func testBeatEval() {
        XCTAssertEqual(BeatEval.fMeasure(estimated: [1, 2, 3], reference: [1.02, 2.5, 3]), 2.0 / 3, accuracy: 1e-9)
        let r = BeatEval.track(samples: synth(bpm: 120, seconds: 15) { _ in 0.8 }, sampleRate: 48000)
        let ref = stride(from: 0.0, to: 15, by: 0.5).map { $0 }
        let late = r.beats.filter { $0 > 6 }
        XCTAssertGreaterThan(BeatEval.fMeasure(estimated: late, reference: ref.filter { $0 > 6 }, tolerance: 0.07), 0.8)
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
