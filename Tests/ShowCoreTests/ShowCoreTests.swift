import ShowCore
import XCTest

/// One part of a synthetic DJ set.
struct Part {
    var seconds: Double
    var kick: Float = 0.8
    var kicksPerBeat = 1.0      // 2 = 8th-note kicks, 4 = 16ths (kick rolls)
    var bass: Float = 0.3
    var hats: Float = 0.1
    var roll = false            // accelerating snare roll (build-up)
    var riser: Float = 0        // white-noise riser growing over the part
    var chord: [Double] = [261.6, 329.6, 392.0]
    var kickHz = 55.0
    var bassHz = 50.0
}

/// Seeded so the synthetic sets (and the tests on them) are identical on every run.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class ShowCoreTests: XCTestCase {
    let sr = 48000.0

    /// `ramp`: tempo drift in BPM per second (DJ pitch-bending into the next track).
    func render(_ parts: [Part], bpm: Double = 126, ramp: Double = 0) -> [Float] {
        var out: [Float] = []
        var rng = SplitMix64(state: 42)
        var t0 = 0.0
        for p in parts {
            let n = Int(p.seconds * sr)
            for i in 0..<n {
                let t = t0 + Double(i) / sr
                let beat = (bpm * t + ramp * t * t / 2) / 60
                let bpm = bpm + ramp * t
                let tb = (beat - floor(beat)) * 60 / bpm
                let th = ((beat + 0.5) - floor(beat + 0.5)) * 60 / bpm
                let kb = beat * p.kicksPerBeat, tk = (kb - floor(kb)) * 60 / bpm / p.kicksPerBeat
                var x = p.kick * Float(sin(2 * .pi * p.kickHz * tk) * exp(-tk / 0.08))
                x += p.bass * Float(sin(2 * .pi * p.bassHz * t)) * Float(min(1, tb / 0.1))   // sidechained sub
                x += Float.random(in: -1...1, using: &rng) * Float(exp(-th / 0.02)) * p.hats
                for f in p.chord { x += 0.06 * Float(sin(2 * .pi * f * t)) }
                if p.roll {
                    let prog = Double(i) / Double(n)
                    let div = prog < 0.5 ? 2.0 : 4.0
                    let ts = ((beat * div) - floor(beat * div)) * 60 / bpm / div
                    x += Float.random(in: -1...1, using: &rng) * Float(exp(-ts / 0.03)) * Float(0.1 + 0.4 * prog)
                }
                if p.riser > 0 { x += Float.random(in: -1...1, using: &rng) * p.riser * Float(Double(i) / Double(n)) }
                out.append(x)
            }
            t0 += p.seconds
        }
        return out
    }

    /// Kick rush: a passage of fast kicks (8ths / 16ths) is seen as such, the plain four-on-the-floor is not.
    func testKickRushDetected() {
        for perBeat in [2.0, 4.0] {
            var plain = false, rush = false
            _ = run(render([Part(seconds: 20), Part(seconds: 10, kicksPerBeat: perBeat)])) { st in
                if st.time > 12 && st.time < 19.5 && st.kickRush { plain = true }
                if st.time > 23 && st.kickRush { rush = true }
            }
            XCTAssertFalse(plain, "four on the floor: no kick rush")
            XCTAssertTrue(rush, "\(perBeat) kicks per beat: kick rush")
        }
    }

    /// Linear DJ cross-fade between two renders.
    func mix(_ a: [Float], _ b: [Float], fade: Double) -> [Float] {
        let f = Int(fade * sr)
        var out = Array(a[0..<(a.count - f)])
        for i in 0..<f { let k = Float(i) / Float(f); out.append(a[a.count - f + i] * (1 - k) + b[i] * k) }
        out += b[f...]
        return out
    }

    func run(_ s: [Float], each: (MusicState) -> Void = { _ in }) -> MusicAnalyzer {
        let a = MusicAnalyzer(sampleRate: sr)
        var i = 0
        while i < s.count { a.process(Array(s[i..<min(i + 1024, s.count)])); each(a.state); i += 1024 }
        return a
    }

    func firstTime(_ s: [Float], _ cond: (MusicState) -> Bool) -> Double? {
        var t: Double?
        _ = run(s) { if t == nil, cond($0) { t = $0.time } }
        return t
    }

    func testTempo() {
        for bpm in [100.0, 128, 140] {
            let a = run(render([Part(seconds: 15)], bpm: bpm))
            XCTAssertEqual(a.state.bpm, bpm, accuracy: 2, "bpm \(bpm)")
        }
    }

    /// groove → break (no kick) → build (snare roll) → drop: one drop, right where the kick comes back.
    func testDropAfterBreakdown() {
        let s = render([Part(seconds: 16), Part(seconds: 12, kick: 0, bass: 0), Part(seconds: 8, kick: 0, bass: 0, hats: 0.2, roll: true),
                        Part(seconds: 10, kick: 0.9, bass: 0.4)])
        let drop = firstTime(s) { $0.section == .drop }
        XCTAssertNotNil(drop)
        XCTAssertEqual(drop ?? 0, 36, accuracy: 1)
        // the roll starts at 28 s: the build-up must show within ~3 beats, and not during the plain break
        let build = firstTime(s) { $0.section == .buildup }
        XCTAssertEqual(build ?? 0, 29, accuracy: 1)
    }

    /// Kicks coming back after a 1-bar cut inside a groove are not a drop (classic DJ trick / transition).
    func testNoDropOnShortCut() {
        let s = render([Part(seconds: 14), Part(seconds: 1.9, kick: 0, bass: 0), Part(seconds: 10)])
        XCTAssertNil(firstTime(s) { $0.section == .drop })
    }

    /// Fake drop: one hit, then the build goes on, then the real drop.
    func testFakeDrop() {
        let s = render([Part(seconds: 16), Part(seconds: 12, kick: 0, bass: 0), Part(seconds: 8, kick: 0, bass: 0, hats: 0.2, roll: true),
                        Part(seconds: 0.48, kick: 0.9, bass: 0.4), Part(seconds: 4, kick: 0, bass: 0, hats: 0.2, roll: true),
                        Part(seconds: 10, kick: 0.9, bass: 0.4)])
        let a = run(s)
        XCTAssertGreaterThan(a.state.lastFakeDrop, 30, "fake drop flagged")
        XCTAssertEqual(a.state.section, .drop, "real drop after the fake one")
    }

    /// Two tracks mixed by a DJ (same tempo, different key and sound): exactly one track change, after the blend.
    func testTrackChangeInMix() {
        let a = render([Part(seconds: 60)])
        let b = render([Part(seconds: 60, kick: 0.8, bass: 0.5, hats: 0.03, chord: [370.0, 440.0, 554.4], kickHz: 45, bassHz: 73)])
        let s = mix(a, b, fade: 16)
        var idAt50 = -1
        let an = run(s) { if idAt50 < 0, $0.time > 50 { idAt50 = $0.trackID } }
        let start = an.state.trackID - (an.state.trackID - idAt50)
        XCTAssertEqual(idAt50, start)
        XCTAssertEqual(an.state.trackID - idAt50, 1, "one change after the blend")
    }

    /// Share of the time between `from` and `to` spent in `section`, and the sections seen there.
    func share(_ s: [Float], _ section: Section, from: Double, to: Double) -> (Float, Set<Section>) {
        var n = 0, hit = 0
        var seen = Set<Section>()
        _ = run(s) { st in
            guard st.time >= from, st.time < to else { return }
            n += 1; seen.insert(st.section)
            if st.section == section { hit += 1 }
        }
        return (Float(hit) / Float(max(1, n)), seen)
    }

    /// Festival-style long build (≈ 30 s, 16 bars) without kick: stays a build-up until the drop, never a verse.
    func testLongBuildWithoutKick() {
        let s = render([Part(seconds: 16), Part(seconds: 8, kick: 0, bass: 0),
                        Part(seconds: 30, kick: 0, bass: 0, hats: 0.15, roll: true, riser: 0.25),
                        Part(seconds: 10, kick: 0.9, bass: 0.4)])
        let (k, seen) = share(s, .buildup, from: 30, to: 54)
        XCTAssertGreaterThan(k, 0.9, "sections seen: \(seen)")
        XCTAssertFalse(seen.contains(.verse) || seen.contains(.chorus), "\(seen)")
        XCTAssertEqual(firstTime(s) { $0.section == .drop } ?? 0, 54, accuracy: 1)
        // Keeps climbing over the 30 s, and no drop countdown in its first half
        var early: Float = -1, late: Float = -1, etaEarly = 0.0
        _ = run(s) { st in
            if early < 0, st.time >= 34 { early = st.buildup; etaEarly = st.dropETA }
            if late < 0, st.time >= 52 { late = st.buildup }
        }
        XCTAssertLessThan(early, 0.85)
        XCTAssertGreaterThanOrEqual(late, 0.85)
        XCTAssertFalse(etaEarly.isFinite, "no countdown 20 s before the drop")
    }

    /// Long build with the kick going on and the bass filtered out, a riser and a snare roll on top.
    /// The player's track change: a new track, the seed from the title, the genre's style kept over the analysis.
    func testPlayerTrackChange() {
        let s = render([Part(seconds: 20, kick: 0.9, bass: 0.4)])
        let a = run(s) { _ in }
        let id = a.state.trackID
        a.trackChanged(seed: 42, style: "Techno")
        XCTAssertEqual(a.state.trackID, id + 1)
        XCTAssertEqual(a.state.trackSeed, 42)
        a.process([Float](repeating: 0.01, count: 44100 * 3))
        XCTAssertEqual(a.state.style, "Techno")
    }

    func testLongBuildWithKick() {
        let s = render([Part(seconds: 20), Part(seconds: 30, kick: 0.8, bass: 0.08, hats: 0.15, roll: true, riser: 0.25),
                        Part(seconds: 10, kick: 0.9, bass: 0.4)])
        let (k, seen) = share(s, .buildup, from: 30, to: 50)
        XCTAssertGreaterThan(k, 0.8, "sections seen: \(seen)")
    }

    /// Techno: a relentless kick loop turns "drive" on; a 2-bar kick cut gives an impact when the kick slams back.
    func testKickLoopDriveAndImpact() {
        let s = render([Part(seconds: 40, kick: 0.9, bass: 0.4, hats: 0.15), Part(seconds: 3.81, kick: 0, bass: 0, hats: 0.15),
                        Part(seconds: 10, kick: 0.9, bass: 0.4, hats: 0.15)])
        var driveAt38: Float = 0
        let a = run(s) { if driveAt38 == 0, $0.time >= 38 { driveAt38 = $0.drive } }
        XCTAssertGreaterThan(driveAt38, 0.8)
        XCTAssertEqual(a.state.lastImpact, 43.81, accuracy: 0.6)
        // a break with no kick lets go of drive
        let b = render([Part(seconds: 40, kick: 0.9, bass: 0.4), Part(seconds: 12, kick: 0, bass: 0)])
        XCTAssertLessThan(run(b).state.drive, 0.3)
    }

    func testTimelineAnticipatesDrop() {
        let s = render([Part(seconds: 16), Part(seconds: 12, kick: 0, bass: 0), Part(seconds: 8, kick: 0, bass: 0, hats: 0.2, roll: true),
                        Part(seconds: 10, kick: 0.9, bass: 0.4)])
        let tl = Timeline.analyze(samples: s, sampleRate: sr)
        let first = tl.states.first { $0.section == .drop }
        XCTAssertEqual(first?.sectionStart ?? 0, 36, accuracy: 0.6)
        let before = tl.state(at: 34)
        XCTAssertTrue(before.dropETA.isFinite, "countdown known before the drop")
    }

    func testRenderKeepsTheRoomDark() {
        var z = Zone(); z.ledCount = 150
        var w = Zone(); w.ledCount = 20; w.rgbw = true; w.offset = 150
        let e = ShowEngine(zones: [z, w])
        var s = MusicState(); s.bpm = 128; s.period = 60 / 128; s.level = 0.8
        for sec in Section.allCases {
            s.section = sec
            s.sectionStart = -10
            var lit: Float = 0
            for f in 0..<120 {
                let c = e.render(s, at: Double(f) / 60)
                XCTAssertEqual(c.count, 170)
                XCTAssertTrue(c.allSatisfy { $0.x.isFinite && $0.x >= 0 && $0.x <= 1 }, "\(sec)")
                lit += c.reduce(0) { $0 + max($1.x, $1.y, $1.z) } / Float(c.count)
            }
            XCTAssertLessThan(lit / 120, 0.4, "\(sec) floods the room")
        }
        let c = e.render(s, at: 3)
        XCTAssertEqual(e.bytes(zone: 0, from: c).count, 450)
        XCTAssertEqual(e.bytes(zone: 1, from: c).count, 80)
    }

    /// 3 strips wired in S (one way, back, one way) from one WLED.
    func testSplitSerpentine() {
        var z = Zone(); z.ledCount = 301; z.offset = 10
        var s = z.split(into: 3)
        XCTAssertEqual(s.map(\.offset), [10, 110, 210])
        XCTAssertEqual(s.map(\.ledCount), [100, 100, 101])
        XCTAssertEqual(s.map { $0.end.x > $0.start.x }, [true, false, true])
        XCTAssertEqual(s[0].id, z.id)
        XCTAssertEqual(Set(s.map(\.id)).count, 3)
        s[0].ledCount = 90
        XCTAssertEqual(Zone.chain(s).map(\.offset), [10, 100, 200])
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

    /// BS.1770: a 997 Hz sine of peak A reads 20·log10(A) − 3.01 LUFS (K-weighting is +0.69 dB there,
    /// cancelling the −0.691 offset), at every sample rate.
    func testLoudnessCalibration() {
        for rate in [44100.0, 48000] {
            let s = (0..<Int(4 * rate)).map { Float(0.1 * sin(2 * .pi * 997 * Double($0) / rate)) }
            let a = MusicAnalyzer(sampleRate: rate)
            a.process(s)
            XCTAssertEqual(a.state.loudness, -23.01, accuracy: 0.1, "\(rate) Hz")
        }
    }

    func testBeatEval() {
        XCTAssertEqual(BeatEval.fMeasure(estimated: [1, 2, 3], reference: [1.02, 2.5, 3]), 2.0 / 3, accuracy: 1e-9)
        let r = BeatEval.track(samples: render([Part(seconds: 15)], bpm: 120), sampleRate: sr)
        let ref = stride(from: 6.0, to: 15, by: 0.5).map { $0 }
        XCTAssertGreaterThan(BeatEval.fMeasure(estimated: r.beats.filter { $0 > 6 }, reference: ref), 0.8)
    }

    /// Tempo drifting 124 → 128 BPM: the grid must follow the drift, not just the average tempo.
    func testBeatTrackingFollowsDrift() {
        let (b0, ramp, dur) = (124.0, 4.0 / 40, 40.0)
        let r = BeatEval.track(samples: render([Part(seconds: dur)], bpm: b0, ramp: ramp), sampleRate: sr)
        // beat k is at the root of (b0·t + ramp·t²/2) / 60 = k
        let ref = (1...Int((b0 * dur + ramp * dur * dur / 2) / 60)).map { k in (-b0 + sqrt(b0 * b0 + 120 * ramp * Double(k))) / ramp }
            .filter { $0 > 10 }
        let f = BeatEval.fMeasure(estimated: r.beats.filter { $0 > 10 }, reference: ref)
        XCTAssertGreaterThan(f, 0.8)
        XCTAssertEqual(r.bpm, 128, accuracy: 1.5)
    }

    /// A DJ mixes a 124 BPM track into a 130 BPM one over 16 s: one clean tempo switch, no flip-flop in the blend.
    func testTempoSwitchInMix() {
        let a = render([Part(seconds: 60)], bpm: 124)
        let b = render([Part(seconds: 60, kick: 0.8, bass: 0.5, hats: 0.03, chord: [370.0, 440.0, 554.4], kickHz: 45, bassHz: 73)], bpm: 130)
        var at40 = 0.0, at70 = 0.0, last = 0.0, changes = 0
        _ = run(mix(a, b, fade: 16)) {
            if at40 == 0, $0.time > 40 { at40 = $0.bpm }
            if at70 == 0, $0.time > 70 { at70 = $0.bpm }
            if last == 0 { last = $0.bpm } else if abs($0.bpm - last) > 2 { changes += 1; last = $0.bpm }
        }
        XCTAssertEqual(at40, 124, accuracy: 1.5)
        XCTAssertEqual(at70, 130, accuracy: 1.5)
        XCTAssertEqual(changes, 1, "one switch, no glide through the blend's mixed tempo")
    }

    func testDDPSplitsPackets() {
        let p = DDP.packets([UInt8](repeating: 7, count: 500 * 3), sequence: 3)
        XCTAssertEqual(p.count, 2)
        XCTAssertEqual(p[0].count, 10 + 1440)
        XCTAssertEqual(p[0][0], 0x40)
        XCTAssertEqual(p[1][0], 0x41)
        XCTAssertEqual(Array(p[1][4..<8]), [0, 0, 0x05, 0xA0])
        XCTAssertEqual(Array(p[1][8..<10]), [0, 60])
    }

    /// Kicks stop after 10 s (offbeat hats only): the grid phase must stay tight from the onset pulse alone (PLP).
    func testBeatPhaseWithoutKicks() {
        let r = BeatEval.track(samples: render([Part(seconds: 10), Part(seconds: 30, kick: 0, bass: 0, hats: 0.3)], bpm: 126), sampleRate: sr)
        let ref = stride(from: 60.0 / 126, to: 40, by: 60.0 / 126).filter { $0 > 12 }
        XCTAssertGreaterThan(BeatEval.fMeasure(estimated: r.beats.filter { $0 > 12 }, reference: ref, tolerance: 0.025), 0.65)
    }
}
