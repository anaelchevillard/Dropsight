import XCTest
@testable import ShowCore

final class LibraryTests: XCTestCase {
    /// A made-up track: chords of one tone per fingerprint band, a new chord every 1/4 s (at 120 BPM).
    /// `stretch` > 1 plays it faster; `keyLock` false raises the pitch with it, like a turntable.
    func track(_ seed: UInt64, from: Double, seconds: Double, stretch: Double = 1, keyLock: Bool = true) -> [Float] {
        var rng = seed
        func next() -> Double { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return Double(rng >> 11) / Double(1 << 53) }
        let chords = (0..<400).map { _ in AudioPrint.bands.map { Double($0.lo) + next() * Double($0.hi - $0.lo - 1) + 0.5 } }
        let sr = AudioPrint.sampleRate, hz = sr / Double(AudioPrint.n), pitch = keyLock ? 1 : stretch
        return (0..<Int(seconds * sr)).map { i in
            let t = from + Double(i) / sr * stretch           // time in the original track
            let c = chords[Int(t / 0.25) % chords.count]
            return Float(c.reduce(0) { $0 + sin(2 * .pi * $1 * hz * pitch * Double(i) / sr) } * 0.1 + (next() - 0.5) * 0.02)
        }
    }

    func library() -> LibraryIndex {
        LibraryIndex((1...3).map { s in
            LibraryTrack(path: "\(s)", name: "\(s)", stamp: 0, bpm: 120, duration: 60, sections: [],
                         prints: AudioPrint.hashes(track(UInt64(s), from: 0, seconds: 60)))
        })
    }

    func testFindsTrackAndPosition() {
        let lib = library()
        let m = lib.match(track(2, from: 30, seconds: 10), bpm: 120)
        XCTAssertEqual(m?.track, 1)
        XCTAssertEqual(m?.time ?? 0, 40, accuracy: 0.3)
    }

    func testFasterWithAndWithoutKeyLock() {
        let lib = library()
        for lock in [true, false] {
            let m = lib.match(track(3, from: 20, seconds: 10, stretch: 1.04, keyLock: lock), bpm: 124.8)
            XCTAssertEqual(m?.track, 2, "key lock \(lock)")
            XCTAssertEqual(m?.time ?? 0, 30.4, accuracy: 0.3, "key lock \(lock)")
        }
    }

    func testUnknownTrackIsNotMatched() {
        XCTAssertNil(library().match(track(9, from: 0, seconds: 10), bpm: 120))
    }

    func testKnownDropCountdown() {
        let t = LibraryTrack(path: "", name: "", stamp: 0, bpm: 120, duration: 60,
                             sections: [.init(t: 0, section: .intro), .init(t: 20, section: .buildup), .init(t: 40, section: .drop)], prints: [])
        var s = MusicState()
        s.time = 100; s.period = 0.5; s.section = .verse
        t.apply(to: &s, at: 30, rate: 1)
        XCTAssertEqual(s.section, .buildup)
        XCTAssertEqual(s.sectionStart, 90, accuracy: 1e-9)
        XCTAssertTrue(s.dropKnown)
        XCTAssertEqual(s.dropETA, 20, accuracy: 1e-9)
        t.apply(to: &s, at: 41, rate: 1)
        XCTAssertEqual(s.section, .drop)
        XCTAssertFalse(s.dropKnown)
    }
}

final class LibraryDemoTests: XCTestCase {
    /// The real chain on the built-in demo set: whole-file analysis, then a 10 s excerpt found again.
    func testDemoSetIsRecognised() {
        let sr = 22050.0, x = DemoSet.render(sampleRate: sr)
        let tr = LibraryTrack(path: "demo", name: "demo", stamp: 0, samples: x, sampleRate: sr)
        XCTAssertTrue(tr.sections.contains { $0.section == .drop })
        let from = Int(tr.duration / 2 * sr)
        let q = BeatThis.resample(Array(x[from..<from + Int(10 * sr)]), from: sr, to: AudioPrint.sampleRate)
        let m = LibraryIndex([tr]).match(q, bpm: tr.bpm)
        XCTAssertEqual(m?.track, 0)
        XCTAssertEqual(m?.time ?? 0, tr.duration / 2 + 10, accuracy: 0.3)
    }
}
