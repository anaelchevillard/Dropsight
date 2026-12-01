import ShowCore
import XCTest

final class EngineTests: XCTestCase {
    /// Every scene variant (incl. ceiling-grid ones and solid breathers), with and without diffuser, stays dark and valid.
    func testAllVariantsKeepTheRoomDark() {
        var z = Zone(); z.ledCount = 300; z.host = "x"
        for diffuser in [false, true] {
            let e = ShowEngine(zones: z.split(into: 3))
            e.settings.diffuser = diffuser
            var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.8
            for sec in Section.allCases {
                for seed in 0..<12 {
                    s.section = sec; s.sectionStart = -60; s.sectionStartBeat = -128; s.trackSeed = seed
                    var lit: Float = 0
                    for f in 0..<60 {
                        let c = e.render(s, at: Double(f) / 30 + Double(seed) * 15)   // spans several 8-bar phrases
                        XCTAssertTrue(c.allSatisfy { $0.x.isFinite && $0.x >= 0 && $0.x <= 1 }, "\(sec) \(seed)")
                        lit += c.reduce(0) { $0 + max($1.x, $1.y, $1.z) } / Float(c.count)
                    }
                    XCTAssertLessThan(lit / 60, 0.45, "\(sec) seed \(seed) diffuser \(diffuser)")
                }
            }
        }
    }

    func testDemoSetLength() {
        XCTAssertEqual(Double(DemoSet.render(sampleRate: 8000).count) / 8000, 122.48, accuracy: 0.5)
    }
}
