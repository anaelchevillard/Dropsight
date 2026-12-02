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

    /// No scene looks switched off next to another of the same moment, nor like the room lights are on:
    /// mean light per scene over 15 s, the brightest at most 2.5× the dimmest (was 4.5× in verses).
    func testScenesAreBalanced() {
        var z = Zone(); z.ledCount = 300; z.host = "x"
        for sec in [Section.intro, .verse, .chorus, .buildup, .drop] {
            var avgs: [String: Float] = [:]
            for (i, name) in ShowEngine.sceneNames(sec).enumerated() {
                let e = ShowEngine(zones: z.split(into: 3))
                e.manual.scene = i
                var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.8; s.section = sec
                s.sectionStart = -60; s.sectionStartBeat = -128; s.buildup = 0.6; s.dropETA = 30
                s.mid = 0.5; s.bass = 0.6; s.high = 0.4; s.kickStrength = 1
                var sum: Float = 0
                for f in 120..<900 {
                    let t = Double(f) / 60
                    s.beatCount = Int(t / s.period); s.beatTime = Double(s.beatCount) * s.period; s.lastKick = s.beatTime; s.time = t
                    let c = e.render(s, at: t)
                    sum += c.reduce(0) { $0 + max($1.x, $1.y, $1.z) } / Float(c.count)
                }
                avgs[name] = sum / 780
            }
            XCTAssertLessThan(avgs.values.max()! / avgs.values.min()!, 2.5, "\(sec): \(avgs)")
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
                _ = e.render(s, at: d + Double(f) / 60)
                if e.info.scene == "mega" { n += 1 }
            }
            return n
        }
        let first = megaFrames(from: 0), second = megaFrames(from: 100)
        XCTAssertGreaterThan(first, 200, "4 bars at 120 BPM = 8 s, the 5 s watched almost all in it")
        XCTAssertEqual(second, 0, "not twice on the same track")
    }

    /// The desk's Mega drop fires at once, with no build before it, even right after the automatic one.
    func testManualMegaDrop() {
        var z = Zone(); z.ledCount = 105; z.host = "x"
        let e = ShowEngine(zones: z.split(into: 3))
        var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.9; s.trackID = 1; s.section = .verse
        e.manual.dropAt = 10; e.manual.megaAt = 10
        var n = 0, white = 0, lit: Set<Int> = []
        for f in 0..<(9 * 60) {
            let t = 10 + Double(f) / 60
            s.time = t
            let c = e.render(s, at: t)
            guard e.info.scene == "mega" else { continue }
            n += 1
            if f < 10, c.allSatisfy({ min($0.x, $0.y, $0.z) > 0.5 }) { white += 1 }          // the white impact
            if (8 * 30..<12 * 30).contains(f) {                                              // bar 3: strips take turns
                let on = (0..<3).filter { i in max(c[i * 35 + 17].x, c[i * 35 + 17].y, c[i * 35 + 17].z) > 0.3 }
                if on.count == 1 { lit.insert(on[0]) }
            }
        }
        XCTAssertGreaterThan(n, 400, "4 bars")
        XCTAssertGreaterThan(white, 3)
        XCTAssertEqual(lit, [0, 1, 2], "each strip gets its turn")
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
            // > 0.15: after its first 16 bars a drop settles to a softer level
            XCTAssertTrue(ends.allSatisfy { $0 > 0.15 }, "seed \(seed): ends \(ends) \(e.info.scene)")
        }
    }

    /// After a real build-up the drop strobes for ~5 s, in the track's colours (not one white flash).
    func testLongColourStrobeOnDrop() {
        var z = Zone(); z.ledCount = 60; z.host = "x"
        let e = ShowEngine(zones: [z])
        e.settings.brightness = 1
        var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.9; s.trackID = 1
        s.section = .buildup; s.sectionStart = 0; s.sectionStartBeat = 0; s.buildup = 0.95
        var t = 0.0
        while t < 10 { s.beatCount = Int(t / s.period); s.beatTime = Double(s.beatCount) * s.period; _ = e.render(s, at: t); t += 1.0 / 60 }   // ~21 beats
        s.section = .drop; s.sectionStart = t; s.sectionStartBeat = s.beatCount
        var flashes = 0, coloured = 0, last = false, lastFlashAt = 0.0
        let d = t
        while t < d + 6.5 {
            s.beatCount = Int(t / s.period); s.beatTime = Double(s.beatCount) * s.period
            let c = e.render(s, at: t)[30]
            let on = max(c.x, c.y, c.z) > 0.6 && e.info.strobe
            if on && !last { flashes += 1; lastFlashAt = t - d; if !(c.x > 0.5 && c.y > 0.6 && c.z > 0.8) { coloured += 1 } }
            last = on; t += 1.0 / 60
        }
        XCTAssertGreaterThanOrEqual(flashes, 9, "a strobe, not one flash")
        XCTAssertGreaterThan(lastFlashAt, 4.5, "lasts ~5 s")
        XCTAssertGreaterThan(coloured, flashes / 3, "colour flashes")
    }

    private func hueKey(_ c: RGB) -> String {
        let m = max(c.x, c.y, c.z)
        return "\(Int((c.x / m * 5).rounded()))\(Int((c.y / m * 5).rounded()))\(Int((c.z / m * 5).rounded()))"
    }

    /// A long silence restarts the analyzer's track count: the colours must stay.
    func testLookSurvivesAnalyzerReset() {
        let e = ShowEngine(zones: [Zone()])
        var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.8; s.section = .breakdown; s.trackID = 3; s.trackSeed = 5
        s.beatCount = 100; s.trackStartBeat = 0
        _ = e.render(s, at: 0); _ = e.render(s, at: 7)
        e.manual.colorStrobe = true; e.manual.strobeHold = true
        let before = Set((0..<40).map { e.render(s, at: 7 + Double($0) / 60).first! }.filter { max($0.x, $0.y, $0.z) > 0.5 }.map { hueKey($0) })
        s.trackID = 0; s.trackSeed = 77
        _ = e.render(s, at: 20); _ = e.render(s, at: 30)
        let after = Set((0..<40).map { e.render(s, at: 30 + Double($0) / 60).first! }.filter { max($0.x, $0.y, $0.z) > 0.5 }.map { hueKey($0) })
        XCTAssertFalse(before.isEmpty)
        XCTAssertEqual(before, after)
    }

    /// Desk: a forced moment and scene are played whatever the music says.
    func testManualMomentAndScene() {
        var z = Zone(); z.ledCount = 60; z.host = "x"
        let e = ShowEngine(zones: [z])
        var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.8; s.section = .intro; s.sectionStart = -100
        e.manual.section = .drop
        e.manual.scene = ShowEngine.sceneNames(.drop).firstIndex(of: "Claque")
        var lit = [Float]()
        for f in 0..<240 {
            let t = 1 + Double(f) / 60
            s.beatCount = Int(t / 0.5); s.beatTime = Double(s.beatCount) * 0.5
            lit.append(e.render(s, at: t).map { max($0.x, $0.y, $0.z) }.max()!)
        }
        XCTAssertGreaterThan(lit.max()!, 0.5, "drop hits")
        XCTAssertLessThan(lit.suffix(120).min()!, 0.15, "dark between the hits")
    }

    /// Live, the end of a build is a guess: no strobe until the drop really lands. Known ahead (file): strobe.
    func testNoStrobeOnAGuessedDrop() {
        var z = Zone(); z.ledCount = 60; z.host = "x"
        for known in [false, true] {
            let e = ShowEngine(zones: [z])
            var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.8; s.section = .buildup
            s.sectionStart = -30; s.sectionStartBeat = -60; s.buildup = 0.95; s.dropETA = 3; s.dropKnown = known
            var strobed = false
            for f in 0..<90 {
                let t = Double(f) / 60
                s.beatCount = Int(t / 0.5); s.beatTime = Double(s.beatCount) * 0.5
                _ = e.render(s, at: t); strobed = strobed || e.info.strobe
            }
            XCTAssertEqual(strobed, known, known ? "known drop: build-end strobe" : "guessed drop: no strobe")
        }
    }

    /// A long drop changes its look every 4 bars at most (it used to change every bar: tiring), and its light
    /// never jumps from dim to full outside the beats themselves.
    func testDropIsEasyOnTheEyes() {
        var z = Zone(); z.ledCount = 120; z.host = "x"
        let e = ShowEngine(zones: z.split(into: 3))
        var s = MusicState(); s.bpm = 128; s.period = 60.0 / 128; s.level = 0.9; s.section = .drop; s.drive = 0.2
        s.sectionStart = 0; s.sectionStartBeat = 0
        var changes = 0, last = "", jumps = 0, prev: Float = 0
        for f in 0..<(80 * 60) {                      // 80 s ≈ 170 beats
            let t = Double(f) / 60
            s.beatCount = Int(t / s.period); s.beatTime = Double(s.beatCount) * s.period
            s.lastKick = s.beatTime; s.kickStrength = 1
            if s.beatCount % 32 == 0 { s.lastCrash = s.beatTime }
            let c = e.render(s, at: t), m = c.reduce(Float(0)) { $0 + max($1.x, $1.y, $1.z) } / Float(c.count)
            if s.beatCount >= 64 && s.beatCount < 160 {            // bars 16…40
                if e.info.scene != last { changes += 1 }
                if t - s.beatTime > 0.1, m - prev > 0.15 { jumps += 1 }   // light jumping up between kicks
            }
            last = e.info.scene; prev = m
        }
        XCTAssertLessThanOrEqual(changes, 7, "a change every 4 bars at most")
        XCTAssertEqual(jumps, 0, "no sudden brightening between the kicks")
    }

    /// The drop strobe flashes on the kicks themselves, even when the beat grid is off from the drums.
    func testStrobeOnTheKicks() {
        var z = Zone(); z.ledCount = 60; z.host = "x"
        let e = ShowEngine(zones: [z])
        e.settings.brightness = 1
        var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.9; s.trackID = 1
        s.section = .buildup; s.sectionStart = 0; s.sectionStartBeat = 0; s.buildup = 0.95
        var t = 0.0
        while t < 10 { s.beatCount = Int(t / s.period); s.beatTime = Double(s.beatCount) * s.period; _ = e.render(s, at: t); t += 1.0 / 60 }
        s.section = .drop; s.sectionStart = t; s.sectionStartBeat = s.beatCount
        var flashes = 0, last = false
        let d = t
        while t < d + 6 {
            s.beatCount = Int(t / s.period); s.beatTime = Double(s.beatCount) * s.period
            let kick = s.beatTime + 0.15                                   // drums 150 ms after the grid
            if t >= kick { s.lastKick = kick; s.kickStrength = 1 }
            let on = e.render(s, at: t).contains { max($0.x, $0.y, $0.z) > 0.6 } && e.info.strobe
            if on && !last { flashes += 1; XCTAssertLessThan(t - s.lastKick, 0.05, "flash at \(t - d) s: on a kick") }
            last = on; t += 1.0 / 60
        }
        XCTAssertGreaterThanOrEqual(flashes, 6, "strobing")
    }

    /// Wells of light: hard-edged blocks, a new set on every beat, never a block lit two beats in a row.
    func testWellsOfLight() {
        var z = Zone(); z.ledCount = 64; z.host = "x"
        let e = ShowEngine(zones: [z])
        e.manual.section = .drop; e.manual.scene = ShowEngine.sceneNames(.drop).firstIndex(of: "Puits de lumière")
        var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.8; s.section = .drop; s.sectionStart = -100; s.sectionStartBeat = -199
        var sets = [Set<Int>]()
        for f in 0..<(12 * 60) {
            let t = Double(f) / 60
            s.beatCount = Int(t / 0.5); s.beatTime = Double(s.beatCount) * 0.5
            let c = e.render(s, at: t)
            guard f % 30 == 15, s.beatCount > 0 else { continue }            // middle of each beat
            let lit = Set(c.indices.filter { max(c[$0].x, c[$0].y, c[$0].z) > 0.2 })
            sets.append(lit)
            for i in 1..<c.count where lit.contains(i) != lit.contains(i - 1) {   // edges are cuts, no gradient
                XCTAssertTrue(min(max(c[i].x, c[i].y, c[i].z), max(c[i - 1].x, c[i - 1].y, c[i - 1].z)) < 0.05, "hard edge at \(i)")
            }
        }
        XCTAssertGreaterThan(sets.filter { !$0.isEmpty }.count, sets.count / 2, "mostly something lit")
        // (the drop's phrase accent lights the whole ceiling once every 16 beats: not compared)
        for (a, b) in zip(sets, sets.dropFirst()) where a.count < 64 && b.count < 64 { XCTAssertTrue(a.isDisjoint(with: b), "a new set every beat") }
    }

    /// Rainbow: the whole colour wheel along the strips, not a trio.
    func testRainbowLook() {
        var z = Zone(); z.ledCount = 120; z.host = "x"
        let e = ShowEngine(zones: [z])
        e.manual.look = ShowEngine.rainbow; e.manual.section = .chorus; e.manual.scene = ShowEngine.sceneNames(.chorus).firstIndex(of: "Vagues 2 couleurs")
        var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.8; s.section = .chorus; s.sectionStart = -100
        var hues = Set<String>()
        for f in 0..<240 {
            let t = Double(f) / 60
            s.beatCount = Int(t / 0.5); s.beatTime = Double(s.beatCount) * 0.5
            for c in e.render(s, at: t) where max(c.x, c.y, c.z) > 0.2 { hues.insert(hueKey(c)) }
        }
        XCTAssertGreaterThanOrEqual(hues.count, 5, "rainbow shows many hues: \(hues)")
        XCTAssertEqual(e.info.look, "Arc-en-ciel")
    }

    /// No music: the room is not dead, a very soft pool of light drifts.
    func testSilenceLightsTheRoomSoftly() {
        var z = Zone(); z.ledCount = 120; z.host = "x"
        let e = ShowEngine(zones: z.split(into: 3))
        let s = MusicState()                                  // silence, no tempo
        var lit: [Float] = [], first: [RGB] = []
        for f in 0..<(20 * 30) {
            let c = e.render(s, at: Double(f) / 30)
            if f == 300 { first = c }
            if f >= 300 { lit.append(c.reduce(Float(0)) { $0 + max($1.x, $1.y, $1.z) } / Float(c.count)) }
            if f == 599 { XCTAssertNotEqual(c, first, "it moves") }
        }
        XCTAssertGreaterThan(lit.min()!, 0.2, "the room lit")
        XCTAssertLessThan(lit.max()!, 0.45, "but softly")
        let c = e.render(s, at: 20)
        XCTAssertGreaterThan(Float(c.filter { max($0.x, $0.y, $0.z) > 0.15 }.count) / Float(c.count), 0.9, "everywhere, not a few spots")
    }

    /// Harmonies around one colour: contrast faces it, close stays near, mono keeps its hue.
    func testHarmonies() {
        let red = RGB(1, 0, 0)
        func near(_ a: RGB, _ b: RGB) -> Bool { ((a - b) * (a - b)).sum() < 0.0025 }
        XCTAssertTrue(near(Harmony.duoContrast.apply(red).1, RGB(0, 1, 1)), "red ↔ cyan")
        let tri = Harmony.trioContrast.apply(red)
        XCTAssertTrue(near(tri.1, RGB(0, 1, 0)) && near(tri.2, RGB(0, 0, 1)), "red, green, blue")
        let close = Harmony.trioClose.apply(red)
        XCTAssertGreaterThan(close.1.x, 0.9); XCTAssertGreaterThan(close.2.x, 0.9)          // still reddish both sides
        XCTAssertTrue(close.1.y > 0.4 && close.2.z > 0.4, "one towards orange, one towards pink")
        let mono = Harmony.mono.apply(red)
        XCTAssertEqual(mono.1.x, 1, accuracy: 0.01); XCTAssertEqual(mono.1.y, mono.1.z, accuracy: 0.01)   // paler red
        XCTAssertEqual(Harmony.auto(.drop), .trioContrast)
        XCTAssertEqual(Harmony.auto(.buildup), .mono)
    }

    /// White: every lit LED is the flash's cold white.
    func testWhiteLook() {
        var z = Zone(); z.ledCount = 60; z.host = "x"
        let e = ShowEngine(zones: [z])
        e.manual.look = ShowEngine.white
        var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.8; s.section = .chorus; s.sectionStart = -100
        var palest: Float = 1
        for f in 0..<240 {
            let t = Double(f) / 60
            s.beatCount = Int(t / 0.5); s.beatTime = Double(s.beatCount) * 0.5
            for c in e.render(s, at: t) where max(c.x, c.y, c.z) > 0.2 { palest = min(palest, min(c.x, c.y, c.z) / max(c.x, c.y, c.z)) }
        }
        XCTAssertGreaterThan(palest, 0.6, "only white (cold white of the flashes, white sparkles)")
        XCTAssertEqual(e.info.look, "Blanc")
    }

    /// A scene picked by hand mid-bar starts on the next bar (quantize), not at once.
    func testHandCueWaitsForTheBar() {
        var z = Zone(); z.ledCount = 60; z.host = "x"
        let e = ShowEngine(zones: [z])
        var s = MusicState(); s.bpm = 120; s.period = 0.5; s.level = 0.8; s.section = .chorus; s.sectionStart = -100
        func frame(_ t: Double) { s.beatCount = Int(t / 0.5); s.beatTime = Double(s.beatCount) * 0.5; _ = e.render(s, at: t) }
        for f in 0..<60 { frame(Double(f) / 60) }                     // bar 0 runs 0…2 s
        let playing = { ShowEngine.sceneIndex(.chorus, playing: e.info.scene) }
        let target = ((playing() ?? 0) + 1) % ShowEngine.sceneNames(.chorus).count
        e.manual.scene = target
        frame(1.5); XCTAssertNotEqual(playing(), target, "waits for the bar")
        frame(2.01); XCTAssertEqual(playing(), target, "starts on the 1")
    }

    /// Trance / Hard: the light copies the kick (black between kicks) even before the analyzer's own loop detector agrees.
    func testHardStyleFollowsKick() {
        var z = Zone(); z.ledCount = 60; z.host = "x"
        func darkShare(style: String) -> Float {
            let e = ShowEngine(zones: z.split(into: 3))
            var s = MusicState(); s.bpm = 145; s.period = 60 / 145; s.level = 0.9; s.section = .chorus; s.sectionStart = -100
            s.style = style; s.kickDensity = 1; s.kickStrength = 1
            var lit = [Float]()
            for f in 0..<1800 {     // 30 s: every 4-bar block of the phrase plan
                let t = 10 + Double(f) / 60
                s.beatCount = Int(t / s.period); s.beatTime = Double(s.beatCount) * s.period; s.lastKick = s.beatTime
                let c = e.render(s, at: t)
                lit.append(c.reduce(0) { $0 + max($1.x, $1.y, $1.z) } / Float(c.count))
            }
            let w = lit.suffix(1680)
            return Float(w.filter { $0 < 0.02 }.count) / Float(w.count)
        }
        let hard = darkShare(style: "Trance / Hard"), house = darkShare(style: "House")   // looks are drawn at random
        XCTAssertGreaterThan(hard, 0.1, "black between kicks")
        XCTAssertGreaterThan(hard, house * 1.5, "normal scenes keep more light (\(house))")
    }

    /// The pace follows the energy: a calm passage holds one scene, a chorus moves every 4 bars, a drop every bar.
    /// The same few cues come back (a plan, not a random mix).
    func testPaceFollowsTheEnergy() {
        var z = Zone(); z.ledCount = 60; z.host = "x"
        for (bpm, sec, lo, hi) in [(100.0, Section.breakdown, 59.0, 61.0), (128, .chorus, 7.0, 7.6), (174, .drop, 5.3, 5.7)] {
            let e = ShowEngine(zones: z.split(into: 3))
            var s = MusicState(); s.bpm = bpm; s.period = 60 / bpm; s.level = 0.8; s.section = sec; s.mood = .euphoric
            s.sectionStart = -100; s.sectionStartBeat = -400
            var run = 0.0, longest = 0.0, last = "", seen = Set<String>()
            for f in 0..<(60 * 60) {
                let t = Double(f) / 60
                s.beatCount = Int(t / s.period); s.beatTime = Double(s.beatCount) * s.period
                _ = e.render(s, at: t)
                let name = e.info.scene
                seen.insert(name)
                run = name == last ? run + 1.0 / 60 : 0; last = name
                longest = max(longest, run)
            }
            XCTAssertTrue((lo...hi).contains(longest), "\(sec) at \(bpm) BPM: one look lasts \(longest) s")
            XCTAssertLessThan(Set(seen.map { $0.split(separator: "/")[0] }).count, 5, "\(sec): a few scenes, not a random mix")
        }
    }

    /// Night theme: the colours stay over several tracks, then change on a drop.
    func testThemeKeptAcrossTracks() {
        var z = Zone(); z.ledCount = 30
        let e = ShowEngine(zones: [z])
        e.settings.brightness = 1
        var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.8; s.section = .verse; s.style = "Techno"
        func colour(track: Int, at t: Double, drop: Bool = false) -> (RGB, String) {
            s.trackID = track; s.trackSeed = track * 7; s.trackStartBeat = 0
            s.section = drop ? .drop : .verse; s.sectionStart = drop ? t - 0.5 : 0
            var c = RGB.zero
            for f in 0..<480 {     // 8 s for the colours to settle
                let tt = t + Double(f) / 60
                s.beatCount = Int(tt / s.period); s.beatTime = Double(s.beatCount) * s.period
                let fr = e.render(s, at: tt)
                c = fr.max { max($0.x, $0.y, $0.z) < max($1.x, $1.y, $1.z) }!
            }
            return (c / max(c.x, c.y, c.z, 1e-3), e.info.look)
        }
        let first = colour(track: 0, at: 100)
        let second = colour(track: 1, at: 200)
        XCTAssertEqual(first.1, second.1, "same theme on the next track")
        _ = colour(track: 2, at: 300); _ = colour(track: 3, at: 400)
        let changed = colour(track: 4, at: 500, drop: true)
        XCTAssertNotEqual(first.1, changed.1, "a new theme after 3 tracks, on a drop")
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
