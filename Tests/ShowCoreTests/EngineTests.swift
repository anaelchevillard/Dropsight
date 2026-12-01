import ShowCore
import XCTest

final class EngineTests: XCTestCase {
    /// Every scene variant (incl. ceiling-grid ones and solid breathers), stays dark and valid.
    func testAllVariantsKeepTheRoomDark() {
        var z = Zone(); z.ledCount = 300; z.host = "x"
        do {
            let e = ShowEngine(zones: z.split(into: 3))
            var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.8
            for sec in Section.allCases {
                for seed in 0..<30 {   // ~30 phrases: every scene of every section comes up
                    s.section = sec; s.sectionStart = -60; s.sectionStartBeat = -128; s.trackSeed = seed
                    var lit: Float = 0
                    for f in 0..<60 {
                        let c = e.render(s, at: Double(f) / 30 + Double(seed) * 15)   // spans several 8-bar phrases
                        XCTAssertTrue(c.allSatisfy { $0.x.isFinite && $0.x >= 0 && $0.x <= 1 }, "\(sec) \(seed)")
                        lit += c.reduce(0) { $0 + max($1.x, $1.y, $1.z) } / Float(c.count)
                    }
                    XCTAssertLessThan(lit / 60, 0.45, "\(sec) seed \(seed)")
                }
            }
        }
    }

    /// The three strips don't always play the same thing in the same direction.
    func testStripsDesync() {
        var z = Zone(); z.ledCount = 105; z.host = "x"
        let e = ShowEngine(zones: z.split(into: 3))
        var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.8; s.section = .chorus
        s.sectionStart = -600; s.sectionStartBeat = -1280
        var differ = 0, frames = 0
        for f in stride(from: 0, to: 120 * 60, by: 7) {      // 2 minutes
            let c = e.render(s, at: Double(f) / 60)
            let a = c[0..<35].map(\.x), b = c[70..<105].map(\.x)
            if zip(a, b).contains(where: { abs($0 - $1) > 0.1 }) { differ += 1 }
            frames += 1
        }
        XCTAssertGreaterThan(Float(differ) / Float(frames), 0.3)
    }

    /// The all-colours dazzle comes after a big build-up, once per track only.
    func testMegaDropIsRare() {
        var z = Zone(); z.ledCount = 105; z.host = "x"
        let e = ShowEngine(zones: z.split(into: 3))
        var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.9; s.trackID = 1
        func megaFrames(from t0: Double) -> Int {
            s.section = .buildup; s.sectionStart = t0; s.sectionStartBeat = Int(t0 * 2); s.buildup = 0.95
            for f in 0..<(20 * 60) { _ = e.render(s, at: t0 + Double(f) / 60) }      // 20 s = 40 beats of build
            let d = t0 + 20
            s.section = .drop; s.sectionStart = d; s.sectionStartBeat = Int(d * 2)
            var n = 0
            for f in 0..<(5 * 60) {
                let c = e.render(s, at: d + Double(f) / 60)
                guard f > 30 else { continue }                                           // after the drop's entry hit
                let hues = Set([c[10], c[50], c[90]].map { (q: RGB) -> Int in
                    let r = Int(q.x * 4), g = Int(q.y * 4), b = Int(q.z * 4)
                    return r * 100 + g * 10 + b
                })
                if [c[10], c[50], c[90]].allSatisfy({ max($0.x, $0.y, $0.z) > 0.6 }), hues.count == 3 { n += 1 }   // bright, each strip its own colour
            }
            return n
        }
        let first = megaFrames(from: 0), second = megaFrames(from: 100)
        XCTAssertGreaterThan(first, 40)
        XCTAssertLessThan(second, first / 4, "not twice on the same track")
    }

    /// With music on, the ceiling is never lit evenly for long (eyes used to the dark see the whole room)
    /// and never goes dead.
    func testNoLongWashAndNeverDead() {
        var z = Zone(); z.ledCount = 106; z.host = "x"
        for sec in Section.allCases where sec != .silence {
            for seed in 0..<30 {
                let e = ShowEngine(zones: z.split(into: 3))
                var s = MusicState(); s.bpm = 124; s.period = 60 / 124; s.level = 0.8; s.mid = 0.5; s.bass = 0.6; s.high = 0.4
                s.section = sec; s.sectionStart = -600; s.sectionStartBeat = -1240; s.trackSeed = seed; s.buildup = 0.5
                var washRun = 0, deadRun = 0, maxWash = 0, maxDead = 0
                for f in 0..<(8 * 30) {     // 8 s at 30 fps, inside one phrase per seed
                    let c = e.render(s, at: Double(seed) * 16 + Double(f) / 30)
                    let lit = c.filter { max($0.x, $0.y, $0.z) > 0.04 }.count
                    washRun = Float(lit) / Float(c.count) > 0.6 ? washRun + 1 : 0
                    deadRun = (c.map { max($0.x, $0.y, $0.z) }.max() ?? 0) < 0.03 ? deadRun + 1 : 0
                    maxWash = max(maxWash, washRun); maxDead = max(maxDead, deadRun)
                }
                XCTAssertLessThan(maxWash, 75, "\(sec) seed \(seed): whole ceiling lit for \(maxWash / 30) s")
                XCTAssertLessThan(maxDead, 45, "\(sec) seed \(seed): dark for \(maxDead / 30) s")
            }
        }
    }

    /// Every drop scene uses the whole length of every strip (no light stopping half-way).
    func testDropScenesReachBothEnds() {
        var z = Zone(); z.ledCount = 106; z.host = "x"
        for seed in 0..<30 {
            let e = ShowEngine(zones: z.split(into: 3))
            let ranges = e.ranges
            var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.8; s.kickStrength = 1
            s.section = .drop; s.sectionStart = -600; s.sectionStartBeat = -1280; s.trackSeed = seed
            var ends = [Float](repeating: 0, count: ranges.count * 2)
            let t0 = Double(seed) * 16 + 2
            for f in 0..<(6 * 60) {
                let t = t0 + Double(f) / 60
                s.lastKick = floor(t / s.period) * s.period                      // a kick on every beat
                let c = e.render(s, at: t)
                for (i, r) in ranges.enumerated() {
                    ends[2 * i] = max(ends[2 * i], c[r.lowerBound..<r.lowerBound + 3].map { max($0.x, $0.y, $0.z) }.max()!)
                    ends[2 * i + 1] = max(ends[2 * i + 1], c[r.upperBound - 3..<r.upperBound].map { max($0.x, $0.y, $0.z) }.max()!)
                }
            }
            XCTAssertTrue(ends.allSatisfy { $0 > 0.2 }, "seed \(seed): ends \(ends)")
        }
    }

    func testStripEditing() {
        var dmx = Zone(); dmx.kind = .artnet
        var w = Zone(); w.host = "10.0.0.2"; w.ledCount = 300
        var zones = [dmx, w].settingStripCount(3, of: w.id)
        XCTAssertEqual(zones.count, 4)
        XCTAssertEqual(zones[0].id, dmx.id, "other zones keep their place")
        let mid = zones.chain(of: w.id)[1].id
        zones = zones.settingLEDs(90, of: mid)
        XCTAssertEqual(zones.chain(of: w.id).map(\.ledCount), [100, 90, 110])
        XCTAssertEqual(zones.chain(of: w.id).map(\.offset), [0, 100, 190])
        XCTAssertEqual(zones.settingLEDs(300, of: mid).chain(of: w.id).map(\.ledCount), [100, 90, 110], "next strip can't go below 1")
        XCTAssertEqual(zones.settingStripCount(1, of: mid).chain(of: w.id).map(\.ledCount), [300])
    }

    /// Strobe = one-frame flashes: dazzles without lighting the room up.
    func testStrobeFlashesAreSingleFrames() {
        var z = Zone(); z.ledCount = 60
        let e = ShowEngine(zones: [z])
        e.settings.brightness = 1
        e.manual.strobeHold = true
        var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.section = .chorus
        var lit = [Bool]()
        for f in 0..<120 {
            let c = e.render(s, at: Double(f) / 60)
            let on = c.filter { $0.z > 0.5 }.count
            XCTAssertTrue(on == 0 || on == c.count, "a flash lights every LED")
            lit.append(on == c.count)
        }
        let flashes = lit.indices.filter { lit[$0] }.count
        XCTAssertGreaterThan(flashes, 3)
        XCTAssertFalse(lit.indices.dropFirst().contains { lit[$0] && lit[$0 - 1] }, "no flash lasts two frames")
    }

    func testDemoSetLength() {
        XCTAssertEqual(Double(DemoSet.render(sampleRate: 8000).count) / 8000, 122.48, accuracy: 0.5)
    }
}
