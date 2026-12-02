import Foundation
#if canImport(simd)
import simd
#endif
struct Pixel {
    let zone: Int
    var u: Float          // position along the zone 0...1
    var h: Float          // position along the room axis the zone follows: same way for strips wired in S
    let gy: Float         // position across that axis: with parallel strips, (h, gy) maps the ceiling like a screen
    let strip: Int        // index of the zone among the strips of its WLED chain (0 for a lone zone)
    let strips: Int       // number of strips in that chain
    let v: Float          // row in a matrix 0...1 (0 = top)
    let pos: SIMD3<Float> // room position
    let d: Float          // distance to the room center 0...1
    let role: ZoneRole
    let index: Int
    let isMatrix: Bool
    let segs: Int         // number of segments the zone is cut into for "negative space" patterns
}

/// One scene: an animation (possibly borrowed from another moment) and its twist bits:
/// 1 reversed, 2/4 speed, 8 locked to the beat, 16 flash on the 1, 32 colours turned, 64 copies the kick.
struct SceneKey: Equatable { let section: Section; let variant: Int; var anim: Anim = .pool; var twist = 0 }

/// Everything shared by all pixels for one frame.
struct Ctx {
    var s: MusicState
    var t: Double
    var dom: RGB          // dominant color of the track's look
    var acc: RGB          // accent color
    var alt: RGB          // third colour of the look
    var mb: Double        // continuous beat count for moving shapes (half-time on fast tracks, shifted per strip)
    var period: Double
    var beats: Double
    var phase: Float
    var beatIdx: Int
    var barBeat: Int
    var bar: Int
    var barPhase: Float
    var pulse: Float, kick: Float, kickDip: Float, snare: Float, hat: Float, hit: Float, crash: Float
    var shock: Float
    var sinceSection: Double
    var sectionBeats: Float
    var seed: UInt64
    var strobeOn: Bool
    var strobeRate: Double
    var strobeAllowed: Bool
    var blackoutBeforeDrop: Bool
    var subPhase: Float
    var coverage: Float   // share of segments lit, scaled by the darkness setting
    var zoneCount: Int
    var width: Float      // width of moving shapes
    var drive: Float      // kick-loop track: copy every kick
    var kickHit: Float    // sharp envelopes of the real onsets (not the beat grid)
    var snareHit: Float
    var sinceImpact: Double
}

/// Turns a `MusicState` into colors for every zone, like a festival LD busking a set:
/// dark by default, few lights at a time, one 2-color look per track, full-room hits kept for the big moments.
public final class ShowEngine {
    public var settings = EngineSettings()
    public var manual = ManualState()
    public private(set) var zones: [Zone] = []
    public private(set) var ranges: [Range<Int>] = []
    public private(set) var positions: [SIMD3<Float>] = []
    public private(set) var info = FrameInfo()
    var pixels: [Pixel] = []
    var buf: [RGB] = [], last: [RGB] = [], dither: [SIMD4<Float>] = []
    var director = Director()
    var key = SceneKey(section: .silence, variant: 0), prevKey: SceneKey?
    var transitionStart = -10.0
    var lastT: Double?
    // Per-track look (main, accent, third colour); on a track change the new look flows over the ceiling
    typealias Look = (dom: RGB, acc: RGB, alt: RGB)
    var lookFrom: Look = (hex(0xFF0080), hex(0x00E5FF), hex(0xFFE600))
    var lookTarget: Look = (hex(0xFF0080), hex(0x00E5FF), hex(0xFFE600))
    var transitionStyle = 0
    var occurrences: [Section: Int] = [:], occTrack = -1, lastSection = Section.silence
    var lookStart = -10.0
    var lookTrack = -1, lookShift = 0
    var lookName = ""
    /// What the hand picked, as played: copied from `manual` on the next bar when quantized.
    var hand: (section: Section?, scene: Int?, look: Int?) = (nil, nil, nil), handBar = Int.min
    var flashStart = -Double.infinity, seenFlash: Double?   // hand flash, capped like the strobe
    var themeIdx = -1, themeDue = false, tracksOnTheme = 0, lookFast = false
    var forced: Section?, forcedAt = 0.0
    var lastFlash = -1, lastStrobeKick = -10.0, strobeKicks = 0, lastHoldFlash = -1, flashLeft = 0, holdLeft = 0, longDrop = -1.0
    // "Mega drop": the one full-on, all-colours dazzle, kept for the biggest drop of a track and rare over the night
    var buildPeak: Float = 0, buildLength: Float = 0
    var lightAvg: Float = 0.2, smoothScale: Float = 1
    var wide = 0.0, quiet = 0.0      // seconds of "whole ceiling lit" / "nothing on" while music plays
    var megaChecked = -1.0, megaStart: Double?, lastMega = -1e9, megaTrack = -1, seenMega = -1.0

    public init(zones: [Zone] = [Zone()]) { setZones(zones) }

    enum Family { case neon, candy, sunset, acid, ice, deep }

    /// Families that fit the track's feel: techno → acid / ice / deep, chill → sunset / deep / candy, euphoric → neon / candy.
    static func feel(_ s: MusicState) -> [Family] {
        s.drive > 0.6 || s.style == "Techno" || s.style == "Trance / Hard" ? [.acid, .ice, .deep]
            : (s.bpm > 0 && s.bpm < 100) || s.mood == .chill || s.mood == .melancholic ? [.sunset, .deep, .candy]
            : s.mood == .euphoric ? [.neon, .candy, .sunset] : [.neon, .acid, .ice, .deep]
    }

    /// Night themes (club-rig style): a colour and two neighbours far enough apart to tell (±40-60° of hue), white
    /// kept for the flashes. Not multicolour, not mono: the lead colour moves between the three (see `palette`).
    static let themes: [(name: String, dom: RGB, acc: RGB, alt: RGB, family: Family)] = [
        ("Rouge", hex(0xFF1000), hex(0xFF6A00), hex(0xFF0070), .acid),
        ("Ambre", hex(0xFF8000), hex(0xFFC800), hex(0xFF2A10), .sunset),
        ("Bleu nuit", hex(0x0030FF), hex(0x00B0FF), hex(0x6000FF), .deep),
        ("Violet UV", hex(0x7000FF), hex(0xE000FF), hex(0x2040FF), .deep),
        ("Magenta", hex(0xFF0090), hex(0xC000FF), hex(0xFF2840), .neon),
        ("Cyan glacé", hex(0x00D8FF), hex(0x0060FF), hex(0x00FFA0), .ice),
        ("Vert acide", hex(0x50FF00), hex(0x00FF90), hex(0xD0FF00), .acid),
        ("Rose & ambre", hex(0xFF2E88), hex(0xFF8A00), hex(0xFF0040), .candy),
        ("Rouge & violet", hex(0xFF0020), hex(0x8000FF), hex(0xFF0090), .deep),
    ]

    /// Festival looks: a saturated main colour, its complement / split-complement as accent, and a third colour
    /// for 3-colour scenes. No whites (white is the strobe), no red main colour (red is kept for drops).
    /// Families let the track's feel pick: techno → acid / ice / deep, chill → sunset / deep / candy, euphoric → neon / candy.
    /// Order matters: skipped looks are remembered by index.
    public static let looks: [(RGB, RGB, RGB)] = palette.map { ($0.0, $0.1, $0.2) }
    /// `manual.look` value for the rainbow: every colour of the wheel along the strips instead of a trio.
    public static let rainbow = -1
    /// `manual.look` value for plain white, the same cold white as the flashes.
    public static let white = -2
    static let palette: [(RGB, RGB, RGB, Family)] = [
        (hex(0xFF1493), hex(0x00E5FF), hex(0xFFE600), .neon), (hex(0xFFD000), hex(0xFF00A0), hex(0x00E5FF), .candy),
        (hex(0x7CFF00), hex(0x8000FF), hex(0xFF1493), .acid), (hex(0x00FF60), hex(0xFF2D95), hex(0xFFD000), .neon),
        (hex(0xFF6A00), hex(0x0050FF), hex(0xFF0080), .sunset), (hex(0x00FFC8), hex(0xFF00C8), hex(0x7A00FF), .ice),
        (hex(0x9000FF), hex(0xFFC800), hex(0xFF0060), .deep), (hex(0x1E40FF), hex(0xFFA000), hex(0x00E5FF), .deep),
        (hex(0xFF00FF), hex(0x00FF80), hex(0x0080FF), .neon), (hex(0x00D0FF), hex(0xFF7A00), hex(0xFF00A0), .ice),
        (hex(0xFF0070), hex(0xFFE000), hex(0xFF7A00), .sunset), (hex(0x00E070), hex(0x7A00FF), hex(0x00D0FF), .acid),
        (hex(0xB000FF), hex(0xA0FF00), hex(0xFF00A0), .acid), (hex(0x0020FF), hex(0xFF3CB4), hex(0x00E5FF), .deep),
        (hex(0xFFB000), hex(0x00C8B4), hex(0xFF3C64), .sunset), (hex(0xFF4FD8), hex(0x3DFFB0), hex(0xFFE600), .candy),
        (hex(0xFF7A00), hex(0xFF0090), hex(0xFFD000), .sunset), (hex(0xFFC000), hex(0xFF2E63), hex(0x7A00FF), .sunset),
        (hex(0xFF8C42), hex(0x8C1EFF), hex(0xFF2E88), .sunset), (hex(0x00B4FF), hex(0x00FFD0), hex(0x6A00FF), .ice),
        (hex(0x3D5AFE), hex(0x00FFFF), hex(0xFF00C8), .ice), (hex(0x00FFEA), hex(0x0066FF), hex(0xB0FF00), .ice),
        (hex(0xB6FF00), hex(0xFF00E6), hex(0x00FFC8), .acid), (hex(0x00FF3C), hex(0xFFEE00), hex(0x9000FF), .acid),
        (hex(0xE6FF00), hex(0x00A0FF), hex(0xFF0080), .acid), (hex(0x5A00FF), hex(0x00E5FF), hex(0xFF006A), .deep),
        (hex(0x2000FF), hex(0xFF00B4), hex(0x00FF9C), .deep), (hex(0x7000FF), hex(0xFF6A00), hex(0x00C8FF), .deep),
        (hex(0xFF00B4), hex(0xB6FF00), hex(0x00C8FF), .neon), (hex(0x00FFF0), hex(0xFF0090), hex(0xFFE000), .neon),
        (hex(0xFFE600), hex(0x0040FF), hex(0xFF00C8), .neon), (hex(0xFF2A6D), hex(0x05D9E8), hex(0xFFC600), .neon),
        (hex(0xFF7AD9), hex(0x7AF0FF), hex(0xFFF27A), .candy), (hex(0xB48CFF), hex(0xFFB4DC), hex(0x7AFFC8), .candy),
        (hex(0xFF9F5A), hex(0xFF5AC8), hex(0x5AD2FF), .candy), (hex(0x7AFF9E), hex(0xFF7AC8), hex(0xB47AFF), .candy),
    ]

    public func setZones(_ z: [Zone]) {
        zones = z.filter(\.enabled)
        pixels = []; ranges = []
        let center = SIMD3<Float>(0.5, 0.5, 0.5)
        for (zi, zone) in zones.enumerated() {
            let chain = zones.chain(of: zone.id)
            let strip = chain.firstIndex { $0.id == zone.id } ?? 0
            let startIdx = pixels.count
            let n = max(1, zone.ledCount)
            let w = zone.matrixWidth > 0 ? zone.matrixWidth : n
            let h = max(1, n / w)
            let segs = max(3, min(24, w / 8))
            let dir = zone.end - zone.start
            let ax = abs(dir.x) >= max(abs(dir.y), abs(dir.z)) ? 0 : (abs(dir.y) >= abs(dir.z) ? 1 : 2)
            let flipped = dir[ax] < 0
            for i in 0..<n {
                let col = i % w, row = i / w
                let u = w > 1 ? Float(col) / Float(w - 1) : 0.5
                let v = h > 1 ? Float(row) / Float(h - 1) : 0
                var p = zone.start + (zone.end - zone.start) * u
                if zone.matrixWidth > 0 { p.z = min(1, p.z + 0.25 * (1 - v)) }
                let d = min(1, simd_distance(p, center) / 0.866)
                pixels.append(Pixel(zone: zi, u: u, h: flipped ? 1 - u : u, gy: ax == 0 ? p.y : p.x, strip: strip, strips: chain.count, v: v, pos: p, d: d, role: zone.role,
                                    index: pixels.count, isMatrix: zone.matrixWidth > 0, segs: segs))
            }
            ranges.append(startIdx..<pixels.count)
        }
        positions = pixels.map(\.pos)
        buf = .init(repeating: .zero, count: pixels.count)
        last = buf
        dither = .init(repeating: .zero, count: pixels.count)
    }

    /// `t` is analyzer time (already shifted by latency compensation). Returns colors 0...1 (gamma applied in `bytes`).
    public func render(_ s0: MusicState, at t: Double) -> [RGB] {
        let dt = min(0.1, max(0, t - (lastT ?? t)))
        lastT = t
        if manual.freeze { return last }
        guard !pixels.isEmpty else { return [] }

        var s = s0
        // Hard styles (trance, hardstyle, hard techno: four-on-the-floor ≥ 135 BPM) get the kick-copying mode
        // straight away, as long as the kick is actually playing (breaks keep the normal scenes)
        if s.style == "Trance / Hard", s.kickDensity >= 0.5 { s.drive = max(s.drive, 1) }
        let period = s.bpm > 0 ? s.period : 0.5
        let barNow = Int(floor(Double(s.beatCount + Int(max(0, (t - s.beatTime) / period)) - s.downbeat) / 4))
        if !manual.quantize || s.bpm == 0 || barNow != handBar { hand = (manual.section, manual.scene, manual.look) }
        handBar = barNow

        if let d = manual.dropAt {
            if t - d < 16 * period, t >= d {
                s.section = .drop; s.sectionStart = d
                s.sectionStartBeat = s.beatCount - Int((s.time - d) / period)
            } else if t - d >= 16 * period { manual.dropAt = nil }
        }
        // Moment forced from the desk: it starts when picked; a forced build-up grows over 4 bars
        if hand.section != forced { forced = hand.section; forcedAt = t }
        if let f = forced, f != s.section || s.sectionStart > forcedAt {
            s.section = f; s.sectionStart = forcedAt
            s.sectionStartBeat = s.beatCount - Int(max(0, s.time - forcedAt) / period)
            if f == .buildup { s.buildup = Float(min(1, (t - forcedAt) / (16 * period))); s.dropETA = .infinity }
        }

        let beats = max(0, (t - s.beatTime) / period)
        let phase = Float(beats - floor(beats))
        let beatIdx = s.beatCount + Int(beats)
        let barBeat = ((beatIdx - s.downbeat) % 4 + 4) % 4
        let bar = max(0, beatIdx - s.downbeat) / 4
        let sectionBeats = Float(beatIdx - s.sectionStartBeat) + phase
        // Like a light operator busking the track: each moment of the track gets its cue (kept for the whole track, so
        // the 2nd chorus looks like the 1st), and how often it moves depends on the energy: calm = one scene held,
        // groove = a slow variation every 8 bars, chorus = 8-bar blocks with a variation every 4, peak (a drop,
        // a fast loud track) = 4-bar blocks A B A C and a variation every bar (half bar on slow tracks).
        // C = the surprise, borrowed from the neighbouring moment. The contrast is the point: calm makes the peak hit.
        let pace = Self.pace(s, sectionBeats: sectionBeats)
        var (varyBars, blockBars) = pace < 0.25 ? (0, 0) : pace < 0.5 ? (8, 16) : pace < 0.75 ? (4, 8) : pace < 0.95 ? (1, 4) : (1, 2)
        // A drop lasts minutes: a change every bar there (direction, colours, speed, scene) tires the eyes. 4 / 8 bars.
        if s.section == .drop, varyBars > 0 { varyBars = max(varyBars, 4); blockBars = max(blockBars, 8) }
        let secBeats = max(0, beatIdx - s.sectionStartBeat)
        let varyBeats = varyBars == 1 && (4 * period > 3 || pace >= 0.95) ? 2 : 4 * varyBars
        let block = blockBars == 0 ? 0 : secBeats / (4 * blockBars)
        let v = varyBeats == 0 ? 0 : secBeats / varyBeats
        if s.section != lastSection || s.trackID != occTrack {
            if s.trackID != occTrack { occTrack = s.trackID; occurrences = [:] }
            if s.section != lastSection { occurrences[s.section, default: -1] += 1; lastSection = s.section }
        }
        let occ = occurrences[s.section] ?? 0
        let pool = Self.pool(s.section), ownCount = Self.anims(s.section).count
        func cue(_ i: Int, from range: Range<Int>, not ex: Int = -1) -> Int {
            let ids = range.filter { $0 != ex }
            guard !ids.isEmpty else { return range.lowerBound }
            let total = ids.reduce(0) { $0 + pool[$1].1 }
            var r = Int(mix64(UInt64(s.trackSeed) &* 0x9E37_79B9 &+ UInt64(i) &+ UInt64(Section.allCases.firstIndex(of: s.section)!) << 20) % UInt64(total))
            for j in ids { r -= pool[j].1; if r < 0 { return j } }
            return ids[0]
        }
        let cueA = cue(0, from: 0..<ownCount), cueB = cue(1, from: 0..<ownCount, not: cueA)
        let cueC = pool.count > ownCount ? cue(2, from: ownCount..<pool.count) : cue(2, from: 0..<ownCount, not: cueA)
        var variant = blockBars == 0 ? cueA : [cueA, cueB, cueA, cueC][block % 4]
        var twist = 0
        if s.section != .buildup, varyBeats > 0 {
            switch varyBars > 4 ? (v % 2) * 1 : v % 4 {
            case 1: twist = 1                                   // the other way
            case 2: twist = 32                                  // colours turned
            case 3: twist = s.section == .drop ? 8 : 2 | 8      // the fill into the next block: double speed, on the beat (drop: no double-time flicker)
            default: break
            }
            if occ > 0 && pace >= 0.5 && s.section != .drop { twist |= 16 }   // back again: a flash on every 1
        }
        // Strips playing against each other, per block: together, odd strips reversed, staggered, middle strip mirrored.
        // Together for the first 8 bars of a drop (unity hits).
        let desync = s.section == .drop && sectionBeats < 32 ? 0 : [0, 1, 2, 4][(block + s.trackSeed) % 4]
        if let k = hand.scene { variant = min(max(0, k), Self.anims(s.section).count - 1); twist = 0 }
        if manual.speed == 2 { twist = (twist & ~6) | 2 } else if manual.speed == 0.5 { twist = (twist & ~6) | 6 }   // hand speed, every scene
        updateLook(s, t: t)

        let lookK = Float(min(1, max(0, (t - lookStart) / (lookFast ? 0.4 : 6))))   // 6 s to flow over the ceiling, or on the drop
        var to = palette(lookTarget, s, sectionBeats: sectionBeats)
        if hand.look == Self.white { to = (coldWhite, coldWhite, coldWhite) }
        let from = hand.look == Self.white ? to : palette(lookFrom, s, sectionBeats: sectionBeats)
        let dom = to.dom, acc = to.acc

        let progress = s.buildup
        // Build-ups accelerate (1, 2, 4 steps per beat); the real white strobe is kept for two short moments:
        // the end of the build and the first beats of the drop. Rare = it hits, and the eyes rest the rest of the time.
        let accel: Double = s.section == .buildup ? (progress < 0.5 ? 1 : progress < 0.8 ? 2 : 4) : 1
        let sub = Float((beats * accel).truncatingRemainder(dividingBy: 1))
        // last bar before a phrase ends: in a long build, a short burst every 4 bars instead of a minute of strobe
        // Only when the drop is known (file analysed ahead): live, the countdown is a guess and a DJ who holds the
        // drop back left the room with flashes for nothing. Live, the strobe waits for the drop itself.
        let buildEnd = s.section == .buildup && s.dropKnown && progress >= 0.85 && s.dropETA <= 4 && !s.stop && !(settings.blackoutBeforeDrop && s.dropETA <= 1)
        // After a real build-up (decided at the start of the drop, below) the drop strobe lasts 12 beats (~5 s), else 4
        let dropStrobeBeats: Double = longDrop == s.sectionStart ? 12 : 4
        let dropStart = s.section == .drop && t - s.sectionStart > 0.35 && t - s.sectionStart < 0.35 + dropStrobeBeats * period
        let fader = settings.strobe < 0.05 ? 0 : settings.strobe < 0.35 ? 0.5 : settings.strobe > 0.75 ? 2 : 1
        // Kick-loop tracks: the kick slamming back after a cut, and the last beat of every 4th bar of a groove
        let driving = s.drive > 0.6 && [.verse, .chorus, .drop].contains(s.section)
        let impactStrobe = t - s.lastImpact > 0.3 && t - s.lastImpact < 0.3 + 2 * period && s.drive > 0.3
        let barEnd = driving && barBeat == 3 && bar % 4 == 3

        // Mega drop asked by hand: at once, whatever the build was, and it counts as the night's last one
        if let m = manual.megaAt, m != seenMega, t >= m {
            seenMega = m; megaChecked = m; megaStart = m; lastMega = t; megaTrack = s.trackID
        }
        // Mega drop: decided once, a quarter second into a drop. Needs a long build that went all the way, a loud drop,
        // a club / festival profile, no other one on this track and none in the last 10 minutes.
        switch s.section {
        case .buildup: buildPeak = max(buildPeak, s.buildup); buildLength = max(buildLength, sectionBeats)
        case .drop:
            if megaChecked != s.sectionStart, t - s.sectionStart >= 0.25 {
                megaChecked = s.sectionStart
                let big = buildPeak >= 0.85 && buildLength >= 32 && s.level >= 0.7 && director.strobeAllowed
                    && (settings.profile == .club || settings.profile == .festival) && s.trackID != megaTrack && t - lastMega > 600
                if big { megaStart = s.sectionStart; lastMega = t; megaTrack = s.trackID }
                else if buildPeak >= 0.85 && buildLength >= 16 { longDrop = s.sectionStart }
                buildPeak = 0; buildLength = 0
            }
        default: buildPeak = 0; buildLength = 0
        }
        // beats into the mega drop (4 bars from the drop's first beat), nil outside it
        let megaX = megaStart.flatMap { m -> Double? in
            let x = (t - m) / period
            return x >= 0 && x < 16 && s.section == .drop ? x : nil
        }
        let mega = megaX != nil
        let rate = (buildEnd || dropStart || impactStrobe || barEnd) && director.strobeAllowed
            ? director.rate(period: period, wanted: 4 * fader) : 0
        // A real strobe is a very short flash: one frame per flash. Freezes the motion, dazzles, but adds little
        // light to the room, so the dancers stay in the dark.
        // Flashes counted on the whole beat count (counting from the last beat only gave one flash at 1 per beat).
        // Colour sequence main → accent → third → cold white; the build end stays cold white.
        // A white flash lasts one frame; a colour flash two, or the eye can't tell the colour.
        // While kicks play (drop, impacts), one flash on each kick, exactly on it: on the beat grid alone it looked random
        // whenever the grid drifted from the drums. The build end (no steady kick, accelerating) stays on the grid.
        let themeFlash = [dom, acc, to.alt].first { !isRed($0) } ?? coldWhite     // never saturated red
        let seq: [RGB] = (buildEnd ? [coldWhite] : settings.setTheme || s.section == .drop ? [themeFlash, coldWhite] : [dom, acc, to.alt, coldWhite]).map { isRed($0) ? coldWhite : $0 }
        let onKicks = !buildEnd && t - s.lastKick < 2 * period
        var trigger = false
        if rate > 0, onKicks {
            if s.lastKick != lastStrobeKick, t - s.lastKick < 0.05, s.lastKick - lastStrobeKick >= 1 / director.maxFlashHz {
                lastStrobeKick = s.lastKick; strobeKicks += 1; trigger = true
            }
        } else if rate > 0 {
            let idx = Int((Double(beatIdx) + Double(phase)) * max(rate, 0.5))
            if idx != lastFlash { lastFlash = idx; trigger = true }
        }
        let strobeColor = seq[max(0, onKicks ? strobeKicks : lastFlash) % seq.count]
        if trigger { flashLeft = strobeColor == coldWhite ? 1 : 2 }
        let strobeOn = rate > 0 && flashLeft > 0
        if flashLeft > 0 { flashLeft -= 1 }
        director.update(s, profile: settings.profile, strobing: rate > 0, dt: dt, sectionBeats: sectionBeats)

        let dark = settings.darkness
        let baseCoverage: Float = switch s.section {
        case .silence: 0
        case .intro, .breakdown: 0.15
        case .verse: 0.25
        case .chorus: 0.4
        case .buildup: 0.1 + 0.9 * progress
        case .drop: 0.5
        }
        let sinceKick = t - s.lastKick
        let absBeats = Double(beatIdx) + Double(phase)
        let half = s.bpm >= 150      // drum & bass, hardcore: shapes move at half-time, the eye can't follow more
        let c = Ctx(
            s: s, t: t, dom: dom, acc: acc, alt: to.alt, mb: half ? absBeats / 2 : absBeats, period: period, beats: beats, phase: phase,
            beatIdx: beatIdx, barBeat: barBeat, bar: bar, barPhase: (Float(barBeat) + phase) / 4,
            // Slow-ish envelopes: light swells and fades instead of blinking (easier on the eyes over a long night)
            // drops: hard hits for 16 bars, then softer (a whole ceiling blinking black / full for minutes tires the eyes)
            pulse: Float(exp(-Double(phase) * period / (s.section == .drop ? (sectionBeats < 64 ? 0.12 : 0.2) : 0.3))),
            kick: s.kickStrength * Float(exp(-sinceKick / 0.25)),
            kickDip: sinceKick < 1 ? Float(exp(-sinceKick / 0.2)) : 0,
            snare: s.snareStrength * Float(exp(-(t - s.lastSnare) / 0.18)),
            hat: Float(exp(-(t - s.lastHat) / 0.06)),
            hit: Float(exp(-(t - s.lastHit) / 0.3)),
            crash: Float(exp(-(t - s.lastCrash) / 0.4)),
            shock: Float(sinceKick) * 1.8,
            sinceSection: t - s.sectionStart, sectionBeats: sectionBeats,
            seed: UInt64(max(0, s.lastHat * 1000)),
            strobeOn: strobeOn, strobeRate: accel, strobeAllowed: director.strobeAllowed,
            blackoutBeforeDrop: settings.blackoutBeforeDrop, subPhase: sub,
            coverage: min(1, baseCoverage * (1.3 - 0.6 * dark)),
            zoneCount: zones.count, width: 0.1,
            drive: s.drive, kickHit: s.kickStrength * Float(exp(-sinceKick / 0.07)),
            snareHit: s.snareStrength * Float(exp(-(t - s.lastSnare) / 0.07)), sinceImpact: t - s.lastImpact)

        // Scene cross-fades (hard cut into a drop, like a real show)
        let newKey = SceneKey(section: s.section, variant: variant, anim: variant >= 0 ? pool[variant].0 : .pool, twist: twist)
        info.scene = mega ? "mega" : "\(newKey.anim)/\(twist)"
        info.harmony = harmony(s)?.rawValue ?? ""
        info.look = hand.look == Self.rainbow ? "Arc-en-ciel" : hand.look == Self.white ? "Blanc" : lookName
        if newKey != key {
            prevKey = key; key = newKey
            transitionStart = s.section == .drop && prevKey?.section != .drop ? -10 : t   // hard cut into the drop only
            transitionStyle = Int(mix64(UInt64(beatIdx) &+ 7) % 4)
        }
        let fade = Float(min(1, (t - transitionStart) / max(0.5, period)))   // one beat

        // Build end: cold-white strobe. Drop: colour strobe (main / accent, a cold-white flash every 4th),
        // never saturated red (seizure risk of its own, BT.1702)
        var frame = [RGB](repeating: .zero, count: pixels.count)
        let white = RGB(1, 1, 1)
        var holdOn = false, holdColor = coldWhite
        // hand flash: a short hit, never faster than the flash cap (MIDI / OSC / keys hammered); calm profiles: a soft glow
        if let f = manual.flashAt, f != seenFlash { seenFlash = f; if f - flashStart >= 1 / director.maxFlashHz { flashStart = f } }
        let softFlash = !director.strobeAllowed
        let flash = t >= flashStart ? Float(exp(-(t - flashStart) / (softFlash ? 0.4 : 0.12))) * (softFlash ? 0.5 : 1) : 0
        if manual.strobeHold {
            let idx = Int(t * min(director.maxFlashHz, 2 + 8 * Double(settings.strobe)))
            if manual.colorStrobe { holdColor = [dom, acc, to.alt][idx % 3] }
            if idx != lastHoldFlash { lastHoldFlash = idx; holdLeft = manual.colorStrobe ? 2 : 1 }   // whole ceiling at once
            holdOn = holdLeft > 0
            if holdLeft > 0 { holdLeft -= 1 }
        }
        for p0 in pixels {
            var p = p0, cp = c
            if p.strips > 1, desync != 0 {
                let odd = p.strip % 2 == 1, mid = p.strip == 1
                if (desync == 1 || desync == 3) && odd || desync == 4 && mid { p.h = 1 - p.h }
                cp.mb += desync == 2 || desync == 3 ? Double(p.strip) * 4 / 3 : desync == 4 && mid ? 2 : 0
            }
            if lookK < 1 {      // the new track's colours sweep in along the strips
                let k = max(0, min(1, lookK * 1.6 - p.h * 0.6))
                cp.dom = mixOKLCH(from.dom, to.dom, k); cp.acc = mixOKLCH(from.acc, to.acc, k); cp.alt = mixOKLCH(from.alt, to.alt, k)
            }
            if hand.look == Self.rainbow {   // the whole wheel along the strips, turning slowly; the 3 colours a third apart
                let h = frac(Double(p.h) * 0.5 + Double(p.strip) / 3 + t / 12)
                cp.dom = hsv(h, 1, 1); cp.acc = hsv(frac(Double(h) + 1.0 / 3), 1, 1); cp.alt = hsv(frac(Double(h) + 2.0 / 3), 1, 1)
            }
            var col = shade(cp, p, key)
            if fade < 1, let pk = prevKey {
                var c2 = cp; c2.s.section = pk.section
                // scene changes: crossfade, wipe along the strips, strip after strip, or from the middle out
                let edge: Float = switch transitionStyle {
                case 1: p.h
                case 2: p.strips > 1 ? Float(p.strip) / Float(p.strips - 1) : p.h
                case 3: abs(p.h - 0.5) * 2
                default: 0
                }
                col = lerp(shade(c2, p, pk), col, max(0, min(1, fade * 1.6 - edge * 0.6)))
            }
            if rate > 0 { col = strobeOn ? strobeColor : col * 0.15 }
            if let x = megaX { col = megaColor(x, p, period: period, dom: cp.dom, acc: cp.acc) }
            if flash > 0 { col = pointwiseMax(col, (softFlash ? dom : themeFlash) * flash) }
            if manual.strobeHold { col = director.strobeAllowed ? (holdOn ? holdColor : .zero) : dom * (holdOn ? 1 : 0.1) }
            frame[p.index] = col.clamped(lowerBound: .zero, upperBound: white)
        }

        // Light budget: the room is never flooded, except for the short "big moments"
        let bigMoment = mega || (s.section == .drop && (c.sinceSection < 0.4 || phraseHit(c) > 0.3)) || c.crash > 0.5 || manual.strobeHold || rate > 0 || c.sinceImpact < 0.3 || flash > 0.05
        var budget: Float = switch s.section {
        case .silence: 0.5       // no music: the room lit, softly (the darkness setting is for the show, not this)
        case .intro, .breakdown: 0.10
        case .verse: 0.15
        case .chorus: 0.25
        case .buildup: 0.08 + 0.4 * progress
        case .drop: sectionBeats < 64 ? 0.7 : 0.45   // full power for 16 bars, then a level the eyes can hold
        }
        budget = bigMoment ? 1 : s.section == .silence ? budget : budget * (1.5 - dark)
        // The budget holds the light averaged over ~1 s: a short hit on the beat can go full, lasting light can't.
        func avgOf(_ f: [RGB]) -> Float { f.reduce(Float(0)) { $0 + max($1.x, $1.y, $1.z) } / Float(f.count) }
        func scaleFor(_ f: [RGB]) -> Float {
            let a = avgOf(f), held = max(lightAvg, a * 0.25)
            return bigMoment ? 1 : min(held > budget ? budget / held : 1, a > 0 ? 3 * budget / a : 1)
        }
        let raw = scaleFor(frame)
        // Never nothing while music plays: when the scene stays near black, a few segments pulse on the beat.
        let playing = s.level > 0.15 && s.section != .silence && !s.stop && !manual.blackout
            && !(s.section == .buildup && settings.blackoutBeforeDrop && s.dropKnown && s.dropETA <= 1)
        let peak = frame.reduce(Float(0)) { max($0, max($1.x, $1.y, $1.z)) } * raw
        quiet = playing && peak < 0.12 ? quiet + dt : 0
        if quiet > 0.5 {
            for p in pixels {
                frame[p.index] = pointwiseMax(frame[p.index], pal(c, lane(p)) * mask(c, p, step: c.beatIdx, coverage: 0.3) * (0.25 + 0.5 * c.pulse))
            }
        }
        // No long even wash: when most of the ceiling stays lit for more than ~1 s, even dimly (trails included: eyes
        // used to the dark see it all), the light gathers into a few slow-moving patches and the rest goes black.
        let gather = bigMoment || s.section == .silence ? 0 : Float(min(1, max(0, (wide - 0.75) / 0.5)))
        // The budget eases in and out (a crash or a phrase start used to switch it full / dim from one frame to the next);
        // only deliberate flashes and the drop's first hit jump.
        let target = scaleFor(frame)
        let jump = rate > 0 || mega || manual.strobeHold || flash > 0.05 || (s.section == .drop && c.sinceSection < 0.4)
        smoothScale = jump ? target : smoothScale + (target - smoothScale) * Float(min(1, dt / (target > smoothScale ? 0.15 : 0.5)))
        let scale = smoothScale
        lightAvg += (avgOf(frame) - lightAvg) * Float(min(1, dt / 0.8))

        // Per-60-fps-frame fade of what was lit: trails behind moving shapes (frame-rate independent)
        var decay: Float = switch s.section {
        case .silence: 0.9
        case .intro, .breakdown: 0.94
        case .verse, .chorus: 0.9
        case .buildup: 0.85
        case .drop: 0.8           // punchy: hits, then black
        }
        if rate > 0 || manual.strobeHold || mega { decay = 0 }                                  // a flash leaves no glow
        let fadeOut = pow(decay, Float(max(dt, 1.0 / 120) * 60))
        var out = [RGB](repeating: .zero, count: pixels.count)
        let k = director.intensity * settings.brightness
        for i in frame.indices {
            buf[i] = pointwiseMax(frame[i] * scale, buf[i] * fadeOut)
            if gather > 0 {
                let p = pixels[i]
                let x: Float = p.h * 2 + Float(p.strip) * 0.37 - Float(c.mb) / 8
                let m: Float = pow(0.5 + 0.5 * sin(2 * .pi * x), 6)
                buf[i] *= 1 - gather * (1 - m)
            }
            out[i] = buf[i] * k
        }
        if manual.blackout { out = .init(repeating: .zero, count: pixels.count); buf = out }
        let share = Float(out.filter { max($0.x, $0.y, $0.z) > 0.03 }.count) / Float(out.count)
        wide = share > 0.55 && !bigMoment ? wide + dt : max(0, wide - 3 * dt)   // only light that never lets go counts

        // DMX extras
        info.intensity = director.intensity
        info.strobe = rate > 0 || mega
        info.fog = s.section == .drop && c.sinceSection < 3 && (settings.profile == .club || settings.profile == .festival)
        let speed: Float = s.section == .drop ? 4 : 1
        info.pan = 0.5 + 0.4 * sin(2 * .pi * c.barPhase * speed / 4 + Float(bar / 8))
        info.tilt = 0.5 + 0.3 * sin(4 * .pi * c.barPhase * speed / 4)

        last = out
        return out
    }

    /// One look per track, picked from the families that fit its feel, then kept.
    func updateLook(_ s: MusicState, t: Double) {
        var target: Look
        if let i = hand.look, Self.palette.indices.contains(i) {
            target = (Self.palette[i].0, Self.palette[i].1, Self.palette[i].2)
        } else if let p = settings.customPalette, p.count >= 2 {
            target = (p[0], p[1], p.count > 2 ? p[2] : p[1])
        } else if let p = settings.artworkPalette, p.count >= 2 {
            target = (p[0], p[1], p.count > 2 ? p[2] : p[1])
        } else if settings.setTheme {
            // Night theme: a few colours kept over several tracks, like a club rig. It only moves on after 3 tracks or
            // when the music changes feel, and then at a key moment (the drop, or a minute into a track with no drop).
            let skipped = manual.paletteShift != lookShift
            if s.trackID < lookTrack, !skipped { lookTrack = s.trackID; return }   // analyzer restart: same music
            if s.trackID != lookTrack, s.beatCount - s.trackStartBeat >= 16 || lookTrack == -1 {
                if lookTrack != -1 { tracksOnTheme += 1 }
                lookTrack = s.trackID
                if themeIdx < 0 || tracksOnTheme >= 3 || !Self.feel(s).contains(Self.themes[themeIdx].family) { themeDue = true }
            }
            let moment = themeIdx < 0 || (s.section == .drop && s.time - s.sectionStart < 1) || s.beatCount - s.trackStartBeat > 128
            guard skipped || (themeDue && moment && !(manual.lockLook && themeIdx >= 0)) else { return }
            if skipped, themeIdx >= 0 { settings.dislikedLooks.insert("theme#\(themeIdx)") }
            var pool = Self.themes.indices.filter { $0 != themeIdx && !settings.dislikedLooks.contains("theme#\($0)") }
            if pool.isEmpty { pool = Self.themes.indices.filter { $0 != themeIdx } }
            let fit = pool.filter { Self.feel(s).contains(Self.themes[$0].family) }
            if !fit.isEmpty { pool = fit }
            themeIdx = pool[((s.trackSeed + manual.paletteShift) % pool.count + pool.count) % pool.count]
            themeDue = false; tracksOnTheme = 0
            let th = Self.themes[themeIdx]
            target = (th.dom, th.acc, th.alt)
            lookName = th.name
            lookFast = s.section == .drop          // changed on a drop: it lands with the hit
        } else {
            let established = s.beatCount - s.trackStartBeat >= 16 || lookTrack == -1
            let skipped = manual.paletteShift != lookShift
            // The analyzer restarts its count after a long silence (an audio drop-out, a pause): same music, same look.
            // Only a detected new track (the count going up) changes it.
            if s.trackID < lookTrack, !skipped { lookTrack = s.trackID; return }
            guard s.trackID != lookTrack || skipped, established, !(manual.lockLook && !skipped && lookTrack != -1) else { return }
            if skipped, !lookName.isEmpty { settings.dislikedLooks.insert(lookName) }   // "other colours" = don't show me that one again
            let fam = Self.palette
            let liked = fam.indices.filter { !settings.dislikedLooks.contains("look#\($0)") }
            var pool = liked.isEmpty ? Array(fam.indices) : liked
            let theme = Self.feel(s)
            let themed = pool.filter { theme.contains(fam[$0].3) }
            if !themed.isEmpty { pool = themed }
            // A new track never keeps the previous track's main colour
            if !skipped, lookTrack != -1 {
                let other = pool.filter { hueDistance(fam[$0].0, lookTarget.dom) > 45 }
                if !other.isEmpty { pool = other }
            }
            let idx = pool[((s.trackSeed + manual.paletteShift) % pool.count + pool.count) % pool.count]
            lookName = "look#\(idx)"
            target = (fam[idx].0, fam[idx].1, fam[idx].2)
        }
        lookTrack = s.trackID
        lookShift = manual.paletteShift
        if target.dom != lookTarget.dom || target.acc != lookTarget.acc || target.alt != lookTarget.alt {
            if !settings.setTheme { lookFast = false }
            lookFrom = lookTarget
            lookTarget = target
            lookStart = t
        }
    }

    /// The mega drop: 4 bars harder than any drop, in the track's own two colours (no rainbow), hits on black.
    /// Bar 1-2: on every beat a full hit of the whole ceiling cut short, a cold-white strobe on the off-beat, and a
    /// shockwave running from the middle of each strip to its ends; bar 3 the strips taking turns on the 8ths with
    /// a white hit on the beat; bar 4 a strobe speeding up to 16ths. Flashes never pass the profile's cap; profiles
    /// without strobe get the hits without the white flashes. `x`: beats since it started.
    func megaColor(_ x: Double, _ p: Pixel, period: Double, dom: RGB, acc: RGB) -> RGB {
        let n = Int(x), ph = Float(x - Double(n))
        let hit = n % 2 == 0 ? dom : acc, other = n % 2 == 0 ? acc : dom
        let strobe = director.strobeAllowed
        func flashes(_ perBeat: Double) -> Double { strobe ? min(perBeat, director.maxFlashHz * period) : 0 }
        switch n {
        case 0..<8:
            if n == 0, ph < 0.3 { return coldWhite }                        // the impact: a white blinder, cut dry
            if flashes(2) >= 2, ph >= 0.5, ph < 0.58 { return coldWhite }   // off-beat strobe
            let punch = hit * (ph < 0.25 ? 1 : exp(-(ph - 0.25) * 12))       // full, then gone well before the next beat
            let wave = max(0, 1 - abs(abs(p.h - 0.5) * 2 - ph * 1.6) / 0.1)  // middle → ends, once per beat
            return pointwiseMax(punch, other * wave)
        case 8..<12:
            if strobe, ph < 0.08 { return coldWhite }                       // white hit on every beat
            let m = Int(x * 2), lanes = p.strips > 1 ? p.strips : 3
            let lane = p.strips > 1 ? p.strip : min(2, Int(p.h * 3))
            let k = Float(x * 2 - Double(m))
            return m % lanes == lane && k < 0.6 ? (m / lanes % 2 == 0 ? dom : acc) : .zero
        default:      // last bar: 4 then 8 flashes a beat (as fast as the cap allows), white and colour, black between
            let perBeat = flashes(n < 14 ? 4 : 8)
            guard perBeat > 0 else { return hit * (ph < 0.25 ? 1 : exp(-(ph - 0.25) * 12)) }
            let y = x * perBeat, i = Int(y)
            return y - Double(i) < 0.35 ? (i % 2 == 0 ? coldWhite : dom) : .zero
        }
    }

    /// The harmony playing: the desk's, else one per moment, except on colours the user chose (a trio, the custom
    /// palette, the artwork's) which are played as they are.
    func harmony(_ s: MusicState) -> Harmony? {
        if hand.look == Self.white || hand.look == Self.rainbow { return nil }
        if let h = manual.harmony { return h }
        return hand.look == nil && settings.customPalette == nil && settings.artworkPalette == nil ? .auto(s.section) : nil
    }

    /// The look as the section plays it. Night theme: each moment leads with its own colour of the three, and the lead
    /// moves on every 8 bars in a chorus or a drop, 16 in a verse (variety inside one homogeneous theme).
    /// Other looks: a drop flips main / accent (back every 8 bars). Breaks stay near mono-colour.
    func palette(_ l: Look, _ s: MusicState, sectionBeats: Float) -> Look {
        var (dom, acc, alt) = l
        if settings.setTheme, hand.look == nil, settings.customPalette == nil, settings.artworkPalette == nil {
            let base = switch s.section { case .chorus: 1; case .drop: 2; default: 0 }
            let step: Float = s.section == .drop || s.section == .chorus ? 32 : s.section == .verse ? 64 : .infinity
            // + tracks played on the theme: each track leads with another colour (an analyzer restart keeps it)
            let k = (base + (step.isFinite ? Int(max(0, sectionBeats) / step) : 0) + tracksOnTheme) % 3
            (dom, acc, alt) = [(dom, acc, alt), (acc, alt, dom), (alt, dom, acc)][k]
        } else if s.section == .drop, Int(sectionBeats / 32) % 2 == 0 { swap(&dom, &acc) }
        if s.section == .breakdown || s.section == .intro { acc = lerp(acc, dom, 0.5) }
        if let h = harmony(s) { (dom, acc, alt) = h.apply(dom) }
        return (dom, acc, alt)    // a track keeps its own colours all the way through: no foreign colour on drops
    }

    // MARK: - Output encoding

    /// Gamma + temporal dithering + optional RGBW white extraction for one zone.
    public func bytes(zone i: Int, from colors: [RGB]) -> [UInt8] {
        guard i < ranges.count, colors.count == pixels.count else { return [] }
        let rgbw = zones[i].rgbw
        var out = [UInt8]()
        out.reserveCapacity(ranges[i].count * (rgbw ? 4 : 3))
        for p in ranges[i] {
            var c = colors[p]
            var w: Float = 0
            // The W LED is usually warm white: only warm / neutral colours use it, cold whites stay on RGB
            if rgbw, c.x >= c.z { w = min(c.x, c.y, c.z); c -= w }
            let g = SIMD4<Float>(c.x, c.y, c.z, w)
            var v = SIMD4<Float>(pow(g.x, settings.gamma), pow(g.y, settings.gamma), pow(g.z, settings.gamma), pow(g.w, settings.gamma)) * 255 + dither[p]
            v = v.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 255))
            let q = v.rounded(.toNearestOrAwayFromZero)
            dither[p] = v - q
            out.append(UInt8(q.x)); out.append(UInt8(q.y)); out.append(UInt8(q.z))
            if rgbw { out.append(UInt8(q.w)) }
        }
        return out
    }
}

/// Cold white (≈ 6500 K look on RGB LEDs): the strobe colour, unlike the warm "ceiling lamp" white.
let coldWhite = RGB(0.7, 0.85, 1)

func isRed(_ c: RGB) -> Bool { c.x > 0.6 && c.y < 0.3 && c.z < 0.35 }
