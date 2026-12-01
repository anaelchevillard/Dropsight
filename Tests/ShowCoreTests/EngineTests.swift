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
        for f in 0..<120 { lit.append((e.render(s, at: Double(f) / 60).first?.z ?? 0) > 0.5) }
        let flashes = lit.indices.filter { lit[$0] }.count
        XCTAssertGreaterThan(flashes, 3)
        XCTAssertFalse(lit.indices.dropFirst().contains { lit[$0] && lit[$0 - 1] }, "no flash lasts two frames")
    }

    func testDemoSetLength() {
        XCTAssertEqual(Double(DemoSet.render(sampleRate: 8000).count) / 8000, 122.48, accuracy: 0.5)
    }
}
