import Foundation
import simd

/// Lighting-designer layer: decides how hard the show may hit right now.
struct Director {
    var fatigue: Double = 0            // seconds of recent strobe
    var intensity: Float = 1
    var maxFlashHz: Double = 6
    var strobeAllowed = true

    mutating func update(_ s: MusicState, profile: Profile, strobing: Bool, dt: Double, sectionBeats: Float) {
        fatigue = max(0, fatigue + (strobing ? dt : -dt / 3))
        let (cap, base, strobe): (Double, Float, Bool) = switch profile {
        // WCAG 2.3.1 / ITU-R BT.1702: no more than 3 large-area flashes per second. Only "Festival" goes past it.
        case .soft: (2, 0.6, false)
        case .club: (3, 0.9, true)
        case .festival: (6, 1, true)
        case .safe: (2, 0.7, false)
        }
        maxFlashHz = cap
        strobeAllowed = strobe && fatigue < 20                // never more than ~20 s of strobe in a row
        let k = base             // a drop keeps full power to its end
        intensity += (k - intensity) * Float(min(1, dt * 2))
    }

    /// Largest strobe subdivision per beat (4, 2, 1, 0.5) that respects the flash cap.
    func rate(period: Double, wanted: Double) -> Double {
        var r = wanted
        while r >= 0.5, r / period > maxFlashHz { r /= 2 }
        return r >= 0.5 ? r : 0
    }
}

private struct Pixel {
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
private struct SceneKey: Equatable { let section: Section; let variant: Int; var anim: Anim = .pool; var twist = 0 }

/// Everything shared by all pixels for one frame.
private struct Ctx {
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
    var kickN = 0         // kicks counted since start: kick mode moves on every kick, not every beat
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
    private var pixels: [Pixel] = []
    private var buf: [RGB] = [], last: [RGB] = [], dither: [SIMD4<Float>] = []
    private var director = Director()
    private var key = SceneKey(section: .silence, variant: 0), prevKey: SceneKey?
    private var transitionStart = -10.0
    private var lastT: Double?
    // Per-track look (main, accent, third colour); on a track change the new look flows over the ceiling
    private typealias Look = (dom: RGB, acc: RGB, alt: RGB)
    private var lookFrom: Look = (hex(0xFF0080), hex(0x00E5FF), hex(0xFFE600))
    private var lookTarget: Look = (hex(0xFF0080), hex(0x00E5FF), hex(0xFFE600))
    private var transitionStyle = 0
    private var occurrences: [Section: Int] = [:], occTrack = -1, lastSection = Section.silence
    private var lookStart = -10.0
    private var lookTrack = -1, lookShift = 0
    private var lookName = ""
    /// What the hand picked, as played: copied from `manual` on the next bar when quantized.
    private var hand: (section: Section?, scene: Int?, look: Int?) = (nil, nil, nil), handBar = Int.min
    private var flashStart = -Double.infinity, seenFlash: Double?   // hand flash, capped like the strobe
    private var themeIdx = -1, themeDue = false, tracksOnTheme = 0, lookFast = false
    private var forced: Section?, forcedAt = 0.0
    private var seenKick = -10.0, kickN = 0
    private var lastFlash = -1, lastStrobeKick = -10.0, strobeKicks = 0, lastHoldFlash = -1, flashLeft = 0, holdLeft = 0, longDrop = -1.0
    // "Mega drop": the one full-on, all-colours dazzle, kept for the biggest drop of a track and rare over the night
    private var buildPeak: Float = 0, buildLength: Float = 0
    private var lightAvg: Float = 0.2, smoothScale: Float = 1
    private var wide = 0.0, quiet = 0.0      // seconds of "whole ceiling lit" / "nothing on" while music plays
    private var megaChecked = -1.0, megaStart: Double?, lastMega = -1e9, megaTrack = -1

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
        if s.lastKick != seenKick { seenKick = s.lastKick; kickN += 1 }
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
        let mega = megaStart.map { t >= $0 + 0.35 && t < $0 + 0.35 + 8 * period && s.section == .drop } ?? false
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
            snareHit: s.snareStrength * Float(exp(-(t - s.lastSnare) / 0.07)), sinceImpact: t - s.lastImpact, kickN: kickN)

        // Scene cross-fades (hard cut into a drop, like a real show)
        let newKey = SceneKey(section: s.section, variant: variant, anim: variant >= 0 ? pool[variant].0 : .pool, twist: twist)
        info.scene = "\(newKey.anim)/\(twist)"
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
            if mega {   // 2 bars of long full flashes, every strip its own colour, the whole wheel in turn, cold white every 3rd
                let fr = director.rate(period: period, wanted: 2)
                let x = absBeats * max(fr, 0.5)
                let n = Int(x), lnI = p.strips > 1 ? p.strip : min(2, Int(p.h * 3))
                let flash = n % 3 == 2 ? coldWhite : hsv(frac(Double(n) * 0.37 + Double(lnI) / 3), 1, 1)
                let run = hsv(frac(Double(p.h) * 0.5 + Double(lnI) / 3 + absBeats / 2), 1, 0.35)   // rainbow racing between flashes
                col = fr > 0 && frac(x) < 0.4 ? flash : run
            }
            if flash > 0 { col = pointwiseMax(col, (softFlash ? dom : themeFlash) * flash) }
            if manual.strobeHold { col = director.strobeAllowed ? (holdOn ? holdColor : .zero) : dom * (holdOn ? 1 : 0.1) }
            frame[p.index] = col.clamped(lowerBound: .zero, upperBound: white)
        }

        // Light budget: the room is never flooded, except for the short "big moments"
        let bigMoment = mega || (s.section == .drop && (c.sinceSection < 0.4 || phraseHit(c) > 0.3)) || c.crash > 0.5 || manual.strobeHold || rate > 0 || c.sinceImpact < 0.3 || flash > 0.05
        var budget: Float = switch s.section {
        case .silence: 0.04
        case .intro, .breakdown: 0.10
        case .verse: 0.15
        case .chorus: 0.25
        case .buildup: 0.08 + 0.4 * progress
        case .drop: sectionBeats < 64 ? 0.7 : 0.45   // full power for 16 bars, then a level the eyes can hold
        }
        budget = bigMoment ? 1 : budget * (1.5 - dark)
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
        let gather = bigMoment ? 0 : Float(min(1, max(0, (wide - 0.75) / 0.5)))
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
    private func updateLook(_ s: MusicState, t: Double) {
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

    /// The look as the section plays it. Night theme: each moment leads with its own colour of the three, and the lead
    /// moves on every 8 bars in a chorus or a drop, 16 in a verse (variety inside one homogeneous theme).
    /// Other looks: a drop flips main / accent (back every 8 bars). Breaks stay near mono-colour.
    private func palette(_ l: Look, _ s: MusicState, sectionBeats: Float) -> Look {
        var (dom, acc, alt) = l
        if settings.setTheme, hand.look == nil, settings.customPalette == nil, settings.artworkPalette == nil {
            let base = switch s.section { case .chorus: 1; case .drop: 2; default: 0 }
            let step: Float = s.section == .drop || s.section == .chorus ? 32 : s.section == .verse ? 64 : .infinity
            // + tracks played on the theme: each track leads with another colour (an analyzer restart keeps it)
            let k = (base + (step.isFinite ? Int(max(0, sectionBeats) / step) : 0) + tracksOnTheme) % 3
            (dom, acc, alt) = [(dom, acc, alt), (acc, alt, dom), (alt, dom, acc)][k]
        } else if s.section == .drop, Int(sectionBeats / 32) % 2 == 0 { swap(&dom, &acc) }
        if s.section == .breakdown || s.section == .intro { acc = lerp(acc, dom, 0.5) }
        return (dom, acc, alt)    // a track keeps its own colours all the way through: no foreign colour on drops
    }

    // MARK: - Scenes

    /// Full-room hit on the first beat of every 4 bars of a drop.
    private func phraseHit(_ c: Ctx) -> Float {
        guard c.s.section == .drop, c.sinceSection > 0.4 else { return 0 }
        let inPhrase = c.sectionBeats.truncatingRemainder(dividingBy: 16)
        return inPhrase < 1 ? c.pulse : 0
    }

    /// Names of the scenes a section can play, for the desk (same order as `anims`).
    /// Index in `sceneNames(section)` of the scene `info.scene` says is playing (nil for a borrowed or breather scene).
    public static func sceneIndex(_ section: Section, playing: String) -> Int? {
        let name = playing.split(separator: "/").first.map(String.init)
        return anims(section).firstIndex { "\($0)" == name }
    }

    public static func sceneNames(_ s: Section) -> [String] {
        anims(s).map { a in
            switch a {
            case .pool: "Flaque de lumière"; case .slowWave: "Vagues lentes"; case .slowBeam: "Phare lent"; case .stars: "Étoiles"
            case .plasma: "Plasma"; case .aurora: "Aurore"; case .drift: "Dérive"
            case .comet: "Comètes"; case .ripple: "Ronds dans l'eau"; case .wave: "Vagues"; case .segments: "Segments"
            case .snake: "Serpent"; case .rain: "Pluie"; case .bounce: "Balle"; case .checker: "Damier"; case .eq: "Égaliseur"
            case .wave2: "Vagues 2 couleurs"; case .chase: "Poursuite"; case .mirrorBeam: "Miroir + phare"; case .segments2: "Segments 2 couleurs"
            case .converge: "Convergence"; case .pingpong: "Ping-pong"; case .spiral: "Spirale"; case .wipe: "Volet de couleur"
            case .stack: "Mesure comptée"; case .trio: "Trio"
            case .rise: "Remplissage"; case .scanner: "Scanner"; case .ladder: "Échelle"; case .squeeze: "Étau"; case .closing: "Fermeture"
            case .slam: "Claque"; case .sweep: "Barre qui traverse"; case .burst: "Éclatement"; case .zipper: "Fermeture éclair"
            case .roll: "Roulement"; case .chase8: "Poursuite des bandes"; case .blocks: "Blocs"; case .snakeFast: "Serpent rapide"
            case .shock: "Onde de choc"; case .rainFast: "Pluie rapide"; case .wells: "Puits de lumière"
            }
        }
    }

    /// Scenes each section can play, one per 8-bar phrase in a per-track order.
    static func anims(_ s: Section) -> [Anim] {
        switch s {
        case .silence: [.pool]
        case .intro, .breakdown: [.pool, .slowWave, .slowBeam, .stars, .plasma, .aurora, .drift]
        case .verse: [.comet, .ripple, .wave, .segments, .snake, .rain, .bounce, .checker, .eq]
        case .chorus: [.wave2, .chase, .mirrorBeam, .segments2, .converge, .pingpong, .spiral, .wipe, .stack, .trio, .eq, .wells]
        case .buildup: [.rise, .scanner, .ladder, .squeeze, .closing]
        case .drop: [.slam, .sweep, .burst, .zipper, .roll, .chase8, .snakeFast, .shock, .rainFast, .blocks, .wells]
        }
    }

    /// How busy the light should be, 0 (one scene held) ... 1 (changes every bar): the moment first, then how loud,
    /// fast and chill the track is. A drop stays at full pace to its end.
    static func pace(_ s: MusicState, sectionBeats: Float) -> Float {
        var p: Float = switch s.section {
        case .silence, .intro, .breakdown: 0
        case .verse: 0.35
        case .chorus, .buildup: 0.55
        case .drop: 1
        }
        p += (s.level - 0.6) * 0.3
        if s.bpm > 0 { p += s.bpm >= 140 ? 0.1 : s.bpm < 100 ? -0.2 : 0 }
        if s.mood == .chill || s.mood == .melancholic { p -= 0.15 }
        return p
    }

    /// What each moment can play, with weights: its own scenes first (moving ones favoured over the fixed / flashing
    /// ones), then the surprise scenes borrowed from the neighbouring moment.
    static func pool(_ s: Section) -> [(Anim, Int)] {
        let own = anims(s).map { a -> (Anim, Int) in
            switch a {
            case .stars, .segments, .checker, .segments2, .pingpong, .stack, .trio, .chase, .slam, .roll, .blocks, .chase8: (a, 1)
            case .pool, .ripple, .bounce, .eq, .wipe, .rise, .ladder, .closing: (a, 2)
            default: (a, 3)
            }
        }
        let borrowed: [Anim] = switch s {      // only from the neighbouring moment: a chorus never looks like a drop
        case .silence, .buildup, .drop: []
        case .intro, .breakdown: [.wave, .comet]
        case .verse: [.wave2, .spiral, .converge, .mirrorBeam]
        case .chorus: [.comet, .snake, .rain, .ripple]
        }
        return own + borrowed.map { ($0, 2) }
    }

    /// The ceiling as a low-res screen: shapes over (h along the strips, gy across them). Returns 0...1.
    private func grid(_ c: Ctx, _ p: Pixel, _ shape: GridShape, speed: Double = 1) -> Float {
        switch shape {
        case .scanner:        // a bar across every strip, ping-pong
            let k = c.mb / 4 * speed
            let f = Float(k - floor(k))
            let x = Int(k) % 2 == 0 ? f : 1 - f
            return max(0, 1 - abs(p.h - x) / c.width)
        case .chase:          // one strip per beat, in cable order (other zones, e.g. DMX, are not part of it)
            guard p.strips > 1 else { return c.pulse }
            return p.strip == c.beatIdx % p.strips ? c.pulse : 0
        case .wave:           // diagonal waves rolling over the ceiling
            return pow(0.5 + 0.5 * sin(2 * .pi * (p.h * 1.5 + p.gy - Float(c.mb * 0.25 * speed))), 6)
        case .ripple:         // a ring from the middle of the ceiling on each beat
            let r = simd_length(SIMD2<Float>(p.h - 0.5, (p.gy - 0.5) * 0.6))
            return max(0, 1 - abs(r - c.phase * 0.8) / c.width) * (1 - c.phase)
        case .mirror:         // two bars leaving the middle towards both ends, once per beat
            let d = abs(p.h - 0.5) * 2
            return max(0, 1 - abs(d - c.phase) / (c.width * 2)) * (1 - 0.5 * c.phase)
        case .beam:           // a lighthouse beam turning once per bar
            let a = atan2(p.gy - 0.5, p.h - 0.5) / (2 * .pi) + 0.5
            let d = abs(a - frac(c.mb / 4 * speed))
            return max(0, 1 - min(d, 1 - d) / (c.width * 0.8))
        }
    }

    /// Soft-edged segments, a different random subset at each `step`: lit share = coverage.
    private func mask(_ c: Ctx, _ p: Pixel, step: Int, coverage: Float, salt: UInt64 = 0) -> Float {
        let segs = p.segs
        let x = p.u * Float(segs)
        let seg = min(segs - 1, Int(x))
        var h = UInt64(seg) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(p.zone + 1) &* 0xC2B2_AE3D_27D4_EB4F
        h ^= UInt64(bitPattern: Int64(step)) &* 0xBF58_476D_1CE4_E5B9 ^ (UInt64(c.s.trackSeed) + salt) &* 0x94D0_49BB_1331_11EB
        h ^= h >> 29; h = h &* 0xBF58_476D_1CE4_E5B9; h ^= h >> 32
        guard Float(h % 1000) / 1000 < coverage else { return 0 }
        return sin(.pi * (x - Float(seg)))
    }

    /// Light moves around the room: one zone leads per bar, the others stay low.
    private func focus(_ c: Ctx, _ p: Pixel, others: Float) -> Float {
        guard c.zoneCount > 1 else { return 1 }
        return p.zone == (c.bar + c.s.trackSeed) % c.zoneCount ? 1 : others
    }

    private func shade(_ c0: Ctx, _ p0: Pixel, _ key: SceneKey) -> RGB {
        var c = c0, p = p0
        let tw = key.twist
        if tw & 1 != 0 { p.h = 1 - p.h; p.u = 1 - p.u }
        let speed = [1, 2, 1.5, 0.5][(tw >> 1) & 3]
        if speed != 1 { c.mb *= speed }
        if speed == 2 {     // shapes driven by the beat phase run twice per beat
            c.phase = frac(Double(c.phase) * 2); c.pulse = Float(exp(-Double(c.phase) * c.period / 0.3))
            c.barPhase = frac(Double(c.barPhase) * 2)
        } else if speed == 0.5 {    // and once every two beats
            let hb = (Double(c.beatIdx) + Double(c.phase)) / 2
            c.phase = frac(hb); c.beatIdx = Int(floor(hb)); c.pulse = Float(exp(-Double(c.phase) * c.period * 2 / 0.3))
            c.barBeat = (c.barBeat + 4 * abs(c.bar % 2)) / 2
            c.barPhase = (Float(abs(c.bar % 2)) + c.barPhase) / 2
        }
        if tw & 32 != 0 { (c.dom, c.acc, c.alt) = (c.acc, c.alt, c.dom) }
        var (base, accent, fx) = layers(c, p, key)
        if tw & 8 != 0 { let g = 0.3 + 0.7 * c.pulse; base *= g; accent *= g }                   // breathes on the beat
        if tw & 16 != 0, c.barBeat == 0 { fx += c.acc * c.pulse * c.pulse * 0.5 }               // a flash on every 1
        // kick-loop tracks: the moving scene only shows on the kicks (black in between), or plain kick copying
        if c.s.kickRush, hand.scene == nil, key.section != .silence { (base, accent, fx) = kickMode(c, p) }
        else if c.drive > 0.6, hand.scene == nil, key.variant >= 0, [.verse, .chorus, .drop].contains(key.section) {
            if tw & 64 != 0 { (base, accent, fx) = follow(c, p, key) }
            else { let g = c.kickDip * c.kickDip; base *= g; accent *= g; fx *= g }
        }
        return switch p.role {
        case .all: base + accent + fx
        case .wash: base + accent * 0.25
        case .accent: accent + base * 0.12
        case .fx: fx + base * 0.04
        case .spectrum: spectrum(c, p) + fx * 0.4
        }
    }

    private func spectrum(_ c: Ctx, _ p: Pixel) -> RGB {
        let band = min(15, Int(p.u * 16))
        let v = c.s.spectrum[band]
        let col = lerp(c.dom, c.acc, p.isMatrix ? 1 - p.v : p.u)
        if p.isMatrix { return (1 - p.v) <= v ? col : .zero }
        return col * v * v
    }

    /// A comet per strip, staggered, running back and forth: the strips play together, not in sync.
    private func comet(_ c: Ctx, _ p: Pixel) -> Float {
        let k = c.mb / 2 + Double(p.zone) * 0.33
        let f = Float(k - floor(k)), fwd = Int(k) % 2 == 0
        let head = fwd ? f : 1 - f
        let behind = fwd ? head - p.h : p.h - head
        return behind >= -0.01 ? exp(-max(0, behind) * 9) : 0
    }

    /// A snake running along the whole cable (strip 1 → 2 → 3, so it zigzags over the ceiling). Returns (light, distance behind the head).
    private func snake(_ c: Ctx, _ p: Pixel, beatsPerLap: Double) -> (Float, Float) {
        let pos = p.strips > 1 ? (Float(p.strip) + p.u) / Float(p.strips) : p.u
        var behind = frac(c.mb / beatsPerLap) - pos
        if behind < 0 { behind += 1 }
        return (exp(-behind * 14), behind)
    }

    /// A drop falling down each strip once per `beats`, strips one after another.
    private func rain(_ c: Ctx, _ p: Pixel, perBeat: Double) -> Float {
        let head = 1 - frac(c.mb * perBeat + Double(lane(p)) / 3)
        let behind = p.h - head
        return behind >= -0.02 ? exp(-max(0, behind) * 10) : 0
    }

    /// Returns (base/wash, accents, fx) for one pixel. Black is the canvas; white is kept for the strobe.
    private func layers(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> (RGB, RGB, RGB) {
        let s = c.s, white = coldWhite, u = p.u
        let t = Float(c.t)
        let sparkle: Float = spark(p.index, c.seed) ? c.hat * s.high * 0.5 : 0
        if key.variant == -1 { return solid(c, p, key.section) }
        if c.sinceImpact < 0.3, [.verse, .chorus, .drop].contains(key.section) {   // the kick slams back: one hit
            let k = Float(c.sinceImpact / 0.3)
            let blast = lerp(c.acc, c.dom, k) * (1 - 0.5 * k)
            return (blast, .zero, .zero)
        }
        let anim = key.anim
        let ln = lane(p)
        let lh = p.strips > 1 ? p.h : frac(Double(p.h * 3))    // position inside the lane (a third of a lone strip)

        // Each moment sets the level; the animations themselves can play in any moment (borrowed scenes)
        let breath = 0.6 + 0.4 * (0.5 - 0.5 * cos(2 * .pi * c.barPhase))
        let tint = lerp(c.dom, c.acc, s.vocals * 0.5)
        let punch = Float(exp(-Double(c.phase) * c.period / 0.12))
        let even = c.beatIdx % 2 == 0
        let gain = Self.gain[anim] ?? 1
        let lvl0: Float, fx: RGB
        switch key.section {
        case .silence:    // no music: a very soft pool of light drifting, so the room is never dead
            lvl0 = 0.12; fx = .zero
        case .intro, .breakdown:
            lvl0 = (0.15 + 0.35 * s.level) * breath; fx = .zero
        case .verse:
            lvl0 = 0.3 + 0.4 * s.level; fx = .zero
        case .chorus:
            lvl0 = 0.35 + 0.45 * s.level; fx = c.acc * c.crash * 0.6
        case .buildup:
            if s.stop || (c.blackoutBeforeDrop && s.dropKnown && s.dropETA <= 1 && s.buildup > 0.4) { return (.zero, .zero, .zero) }
            let pr = s.buildup
            let calm: Float = (s.dropETA < 4 ? max(0.25, Float(s.dropETA) / 4) : 1) * gain     // hold back before the drop
            let tint = lerp(c.dom, white, pr * 0.35)                                // a touch of cold white, never a white wash
            let swell = exp(-c.subPhase * 2)                                       // soft pulses that speed up
            // fills sweep the whole strip, every 4 bars, then 2, then 1 as the build grows (progress alone stalls ~0.7)
            let fill = frac(c.mb / (pr < 0.5 ? 16 : pr < 0.8 ? 8 : 4))
            switch anim {
            case .scanner:    // a scanner bar that speeds up with the build
                let speed: Double = pr < 0.5 ? 1 : pr < 0.8 ? 2 : 4
                let b = grid(c, p, .scanner, speed: speed)
                return (tint * b * (0.2 + 0.6 * pr) * calm, c.acc * b * c.snare * 0.4, .zero)
            case .ladder:     // strips firing one after another, faster and faster
                let idx = Int(c.mb * c.strobeRate) % 3
                let k: Float = ln == idx ? exp(-c.subPhase * 3) : 0
                return (tint * k * (0.25 + 0.6 * pr) * calm, c.acc * k * c.snare * 0.3, .zero)
            case .squeeze:    // bars closing in from both ends, faster and faster
                let d = abs(p.h - 0.5) * 2
                let k = max(0, 1 - abs(d - (1 - c.subPhase)) / (c.width * 2))
                return (tint * k * (0.2 + 0.6 * pr) * calm, c.acc * k * c.snare * 0.4, .zero)
            case .closing:    // the ends fill in towards a pulsing core as the build grows
                let d = abs(p.h - 0.5) * 2
                let lit: Float = d > 1 - fill ? 1 : 0
                let core: Float = d < 0.1 ? swell : 0
                return (tint * lit * (0.1 + 0.35 * pr) * calm, c.acc * core * (0.3 + 0.5 * pr) * calm, .zero)
            default:          // light fills the ceiling as the build grows
                let rise: Float = p.h <= fill ? 1 : 0.1
                let m = mask(c, p, step: Int(c.mb * c.strobeRate), coverage: c.coverage)
                return (tint * rise * (0.08 + 0.3 * pr) * calm, tint * m * rise * swell * (0.2 + 0.5 * pr) * calm, .zero)
            }
        case .drop:
            if c.sinceSection < 0.35 { let e = dropEntry(c, p); return (e, e, e) }
            let ph = phraseHit(c)
            if ph > 0.05 { let h = c.acc * ph; return (h, h, h) }
            // Drop = hits on the beat over the whole length of the strips, black in between (no glow that never ends)
            lvl0 = 1; fx = white * sparkle * 0.5 + c.acc * c.crash * 0.6
        }
        let lvl = lvl0 * gain

        let (b, a, f): (RGB, RGB, RGB) = switch anim {
        // calm
        case .slowWave:
            { let w = grid(c, p, .wave, speed: 0.5); return (tint * w * lvl, .zero, white * sparkle * w * 0.3) }()
        case .slowBeam:
            (tint * grid(c, p, .beam, speed: 0.25) * 0.8 * lvl, .zero, .zero)
        case .stars:      // a few LEDs twinkling slowly in the three colours
            {
                guard hash01(p.index, 13) < 0.3 else { return (.zero, .zero, .zero) }
                let ph = hash01(p.index, 77)
                let tw = pow(max(0, sin(2 * .pi * (Float(c.mb) / 8 + ph))), 6)
                return (pal(c, Int(ph * 3)) * tw * lvl * 1.5, .zero, .zero)
            }()
        case .plasma:     // slow colour clouds mixing the three colours
            {
                let tt = Float(c.mb) / 8
                let v = (sin(p.h * 6.3 + tt * 2) + sin(p.gy * 5 - tt * 1.5) + sin((p.h + p.gy) * 4 + tt)) / 3
                let k = 0.5 + 0.5 * v
                let col = k < 0.5 ? lerp(c.dom, c.acc, k * 2) : lerp(c.acc, c.alt, k * 2 - 1)
                return (col * pow(k, 3) * lvl * 1.4, .zero, .zero)
            }()
        case .aurora:     // a slow wave per strip, each one out of step with its neighbour
            (lerp(c.dom, c.alt, p.h) * pow(0.5 + 0.5 * sin(2 * .pi * (p.h * 0.8 + Float(ln) * 0.33 - Float(c.mb) / 16)), 4) * lvl, .zero, .zero)
        case .drift:      // one band of light crawling along the cable, colour changing along its length
            {
                let d = abs(snakePos(p) - frac(c.mb / 32)), dd = min(d, 1 - d)
                let w = max(0, 1 - dd / 0.12)
                return (lerp(c.dom, c.acc, dd / 0.12) * w * w * lvl * 1.3, .zero, .zero)
            }()
        case .pool:       // one soft pool of light drifting slowly; the rest of the room stays dark
            {
                let center = 0.5 + 0.35 * sin(t * 0.12 + Float(p.zone) * 1.7)
                let shape = pow(max(0, 1 - abs(p.h - center) / (0.1 + 0.12 * s.mid)), 2) * focus(c, p, others: 0.35)
                return (tint * shape * lvl, .zero, white * sparkle * shape * 0.3)
            }()
        // verse
        case .comet:
            { let k = comet(c, p); return (c.dom * k * lvl, c.acc * k * c.kick * 0.3, white * sparkle * k * 0.3) }()
        case .ripple:
            { let r = grid(c, p, .ripple); return (c.dom * r * lvl, c.acc * r * c.kick * 0.4, .zero) }()
        case .wave:
            { let w = grid(c, p, .wave, speed: 0.5); return (lerp(c.dom, c.acc, p.gy * 0.5) * w * lvl * (0.7 + 0.3 * c.pulse), .zero, white * sparkle * w * 0.3) }()
        case .snake:      // one lap of the whole cable every 4 bars
            { let (k, behind) = snake(c, p, beatsPerLap: 16); return (lerp(c.acc, c.dom, min(1, behind * 8)) * k * lvl, c.alt * k * c.kick * 0.3, .zero) }()
        case .rain:
            { let k = rain(c, p, perBeat: 1); return (pal(c, ln + c.bar) * k * lvl, .zero, white * sparkle * k * 0.3) }()
        case .bounce:     // a ball bouncing off the start of the strips on every beat
            {
                let y = (1 - pow(2 * c.phase - 1, 2)) * 0.9
                let k = max(0, 1 - abs(p.h - y) / c.width)
                return (c.dom * k * lvl, c.acc * k * c.kick * 0.5, .zero)
            }()
        case .checker:    // every other block lit, the other half on the next beat, in the other colour
            {
                let b = Int(p.h * 6) + ln + c.beatIdx
                let k = sin(.pi * frac(Double(p.h * 6))) * (0.4 + 0.6 * c.pulse)
                return (b % 2 == 0 ? pal(c, c.beatIdx) * k * lvl : .zero, .zero, .zero)
            }()
        case .eq:
            (equalizer(c, p, lh, ln) * lvl, .zero, .zero)
        case .segments:   // soft segments swapping on the beat
            {
                let m = mask(c, p, step: c.beatIdx, coverage: c.coverage)
                return (c.dom * m * lvl * (0.6 + 0.4 * c.pulse) * focus(c, p, others: 0.25), c.acc * m * c.kick * 0.3, white * sparkle * m * 0.3)
            }()
        // chorus
        case .wave2:      // two-colour diagonal waves
            (lerp(c.dom, c.acc, p.gy) * grid(c, p, .wave) * lvl * (0.7 + 0.3 * c.pulse), .zero, .zero)
        case .chase:      // strips answer one another, one per beat, with trails
            { let ch = grid(c, p, .chase); return (c.dom * ch * lvl + c.acc * 0.05, .zero, white * sparkle * ch) }()
        case .mirrorBeam: // mirrored bars opening from the middle on each beat, a slow accent beam behind
            (c.dom * grid(c, p, .mirror) * lvl, c.acc * grid(c, p, .beam, speed: 0.5) * 0.3, .zero)
        case .converge:   // two bars from the ends meeting in the middle on the beat
            {
                let d = abs(p.h - 0.5) * 2
                let k = max(0, 1 - abs(d - (1 - c.phase)) / (c.width * 2))
                return (pal(c, ln) * k * lvl, c.alt * (d < 0.12 ? c.pulse : 0) * 0.5, .zero)
            }()
        case .pingpong:   // halves of the ceiling answering each other, crossed from strip to strip
            {
                let side = p.h < 0.5 ? 0 : 1
                let on: Float = (side + c.beatIdx + ln) % 2 == 0 ? 1 : 0
                return (pal(c, side) * on * c.pulse * lvl * 0.8, .zero, .zero)
            }()
        case .spiral:     // two arms turning over the ceiling, one per colour
            {
                let a = atan2(p.gy - 0.5, p.h - 0.5) / (2 * .pi) + 0.5
                let x = a * 2 - frac(c.mb / 8)
                let d = x - floor(x)
                let k = max(0, 1 - min(d, 1 - d) / c.width)
                return (pal(c, Int(floor(x + 2)) % 2) * k * lvl, .zero, .zero)
            }()
        case .wipe:       // every bar, the next colour wipes over the ceiling
            {
                let x = c.barPhase
                let tail: Float = p.h <= x ? max(0, 1 - (x - p.h) * 4) : 0
                let edge = max(0, 1 - abs(p.h - x) / 0.05)
                return (pal(c, c.bar) * tail * lvl * 0.4, pal(c, c.bar + 1) * edge * lvl, .zero)
            }()
        case .stack:      // the bar counted on the ceiling: a quarter more each beat
            {
                let q = Int(p.h * 4)
                guard q <= c.barBeat else { return (.zero, .zero, .zero) }
                return (pal(c, q) * lvl * (q == c.barBeat ? 0.4 + 0.6 * c.pulse : 0.3), .zero, .zero)
            }()
        case .trio:       // one colour per strip, rotating every bar
            { let m = mask(c, p, step: c.beatIdx, coverage: min(1, c.coverage + 0.2)); return (pal(c, ln + c.bar) * m * lvl * (0.6 + 0.4 * c.pulse), .zero, .zero) }()
        case .segments2:  // two-colour segments
            {
                let m = mask(c, p, step: c.beatIdx, coverage: c.coverage)
                let seg = Int(u * Float(p.segs))
                return (((seg + c.beatIdx) % 2 == 0 ? c.dom : c.acc) * m * lvl * (0.6 + 0.4 * c.pulse), .zero, white * sparkle * m)
            }()
        // drop (full level in a drop, the moment's level when borrowed)
        case .slam:       // the 1 of every bar hits all strips, the other beats one strip each, colours alternating
            { let mine = c.barBeat == 0 || ln == c.beatIdx % 3; return ((even ? c.dom : c.acc) * punch * (mine ? lvl : 0), .zero, .zero) }()
        case .burst:      // from the middle to both ends on every beat, bright front
            {
                let d = abs(p.h - 0.5) * 2, front = min(1, c.phase * 1.4)
                let k: Float = d <= front ? exp(-(front - d) * 5) * (1 - 0.6 * c.phase) : 0
                return (lerp(c.acc, c.dom, d) * k * lvl, .zero, .zero)
            }()
        case .zipper:     // each beat zips one end to the other in a quarter beat, then the strip fades
            {
                let z = min(1, c.phase * 4), x = ln % 2 == 0 ? p.h : 1 - p.h
                let k: Float = x <= z ? exp(-max(0, c.phase - 0.25) * 5) : 0
                return (pal(c, c.beatIdx + ln) * k * lvl, .zero, .zero)
            }()
        case .roll:       // beats 1-3 hit everything, beat 4 rolls over the strips in triplets
            {
                if c.barBeat == 3 {
                    let i = Int(c.phase * 3), f = c.phase * 3 - Float(i)
                    return (pal(c, i) * (ln == i ? exp(-f * 3) * lvl : 0), .zero, .zero)
                }
                return ((even ? c.dom : c.acc) * punch * lvl, .zero, .zero)
            }()
        case .chase8:     // every beat a different strip, full length (on 8th notes it was 4 flashes a second: tiring)
            { (pal(c, c.beatIdx / 3) * (ln == c.beatIdx % 3 ? exp(-c.phase * 3) * lvl : 0), .zero, .zero) }()
        case .blocks:     // two-colour blocks swapping hard on the beat
            {
                let b = Int(p.h * 5) + ln + c.beatIdx
                let k = sin(.pi * frac(Double(p.h * 5))) * (0.2 + 0.8 * punch)
                return ((b % 2 == 0 ? c.dom : c.acc) * k * lvl, .zero, .zero)
            }()
        case .wells:      // wells of light: the strips cut into hard-edged blocks shuffled in 3 groups (new shuffle every
            {             // 4 bars), one group lit per beat: every block comes back within a few beats, never two in a row
                let blk = min(5, Int(p.u * 6)) + 32 * p.zone      // 6 big blocks per strip
                func lit(_ b: Int) -> Bool {
                    let group = Int(hash01(blk, UInt64(max(0, b) >> 4) &+ UInt64(c.s.trackSeed) << 20) * 3)
                    return group == (b + b / 3) % 3            // 0 1 2 1 2 0 2 0 1…: never the same group twice in a row
                }
                return lit(c.beatIdx) && !lit(c.beatIdx - 1) ? (c.dom * lvl, .zero, .zero) : (.zero, .zero, .zero)
            }()
        case .snakeFast:  // a snake round the whole cable every bar
            { let (k, behind) = snake(c, p, beatsPerLap: 4); return (lerp(c.acc, c.dom, min(1, behind * 6)) * k * lvl, c.alt * k * c.kick * 0.5, .zero) }()
        case .shock:      // a shockwave leaving the middle on every kick, colour changing each beat
            {
                let r = simd_length(SIMD2<Float>(p.h - 0.5, (p.gy - 0.5) * 0.6))
                let k = max(0, 1 - abs(r - c.shock) / c.width) * max(0, 1 - c.shock)
                return (pal(c, c.beatIdx) * k * lvl, .zero, .zero)
            }()
        case .rainFast:
            (pal(c, ln + c.beatIdx) * rain(c, p, perBeat: 2) * lvl, .zero, .zero)
        default:          // sweep: a bar crossing the whole strip on each beat, back the other way on the next
            {
                let x = even ? c.phase : 1 - c.phase
                let behind = even ? x - p.h : p.h - x
                let k: Float = behind >= -0.02 ? exp(-max(0, behind) * 8) : 0
                return (c.dom * k * lvl, c.acc * k * punch * 0.5 * lvl, .zero)
            }()
        }
        return (b, a, f + fx)
    }

    /// The first 0.35 s of a drop: the one moment the whole room goes full, a different hit on each drop.
    private func dropEntry(_ c: Ctx, _ p: Pixel) -> RGB {
        let k = Float(c.sinceSection / 0.35)
        guard c.strobeAllowed else { return c.dom * (0.6 + 0.4 * k) }    // calm profiles: no colour flash
        switch Int(mix64(UInt64(bitPattern: Int64(c.s.sectionStartBeat)) &+ UInt64(c.s.trackSeed)) % 4) {
        case 1:   // a shockwave from the middle, filling behind it
            let r = abs(p.h - 0.5) * 2, front = k * 1.2
            return c.acc * max(0, 1 - abs(r - front) / 0.15) + c.dom * (r < front ? 1 - 0.5 * k : 0)
        case 2:   // the strips slam in one after another
            return c.sinceSection > Double(lane(p)) * 0.1 ? pal(c, lane(p)) : .zero
        case 3:   // all three colours at once, one per strip
            return pal(c, lane(p)) * (1 - 0.4 * k)
        default:
            return lerp(c.acc, c.dom, k)
        }
    }

    /// Strip 1 = bass, 2 = mids, 3 = highs (thirds of a lone strip), each a bar growing from its middle.
    private func equalizer(_ c: Ctx, _ p: Pixel, _ lh: Float, _ ln: Int) -> RGB {
        let v = [c.s.bass, c.s.mid, c.s.high][ln]
        let d = abs(lh - 0.5) * 2
        return d < v ? lerp(c.dom, c.acc, d) * (d > v - 0.15 ? 1 : 0.3) : .zero    // bright tips, dim bodies (a steady wash gets dimmed)
    }

    /// Kick-loop tracks: the light copies the drums, black in between. Kick = main colour,
    /// snare / clap = accent, synth stabs = a flash of the accent on the whole ceiling.
    private func follow(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> (RGB, RGB, RGB) {
        let stab = c.s.lastHit > c.s.lastKick ? c.hit : 0
        let ln = lane(p)
        switch (key.variant + c.s.trackSeed) % 5 {
        case 0:   // every kick lights the next strip in full, every snare the whole ceiling in the accent
            let n = max(1, p.strips)
            let lit: Float = n > 1 ? (p.strip == c.beatIdx % n ? 1 : 0) : 1
            return (c.dom * c.kickHit * lit, c.acc * c.snareHit * 0.7, c.acc * stab * 0.5)
        case 1:   // every kick fires a bar from the middle outwards, snares on the far ends
            let m = grid(c, p, .mirror)
            let edge: Float = p.h < 0.15 || p.h > 0.85 ? c.snareHit : 0
            return (c.dom * max(m * c.pulse, c.kickHit * 0.6 * m), c.acc * edge, c.acc * stab * 0.5)
        case 2:   // the whole ceiling punches on each kick, short; the accent answers on the snares
            return (c.dom * c.kickHit, c.acc * c.snareHit * 0.6 * grid(c, p, .chase), c.acc * stab * 0.4)
        case 3:   // outer strips and middle strip take turns on the kicks, the snares light the others
            let mine = (ln == 1) == (c.beatIdx % 2 == 1)
            return (pal(c, c.beatIdx / 2) * c.kickHit * (mine ? 1 : 0), c.acc * c.snareHit * (mine ? 0 : 0.5), c.alt * stab * 0.5)
        default:  // every kick lands on a random block of the ceiling, in the three colours
            let blk = Int(mix64(UInt64(c.beatIdx)) % 15)
            let mine = ln * 5 + min(4, Int(p.h * 5)) == blk
            return (pal(c, c.beatIdx) * c.kickHit * (mine ? 1 : 0.05), c.acc * c.snareHit * 0.4, c.alt * stab * 0.5)
        }
    }

    /// Kick mode (fast kicks): simple shapes that move on with every kick, nothing else. Never the whole ceiling at
    /// once (16th kicks are ~8 a second: a third of the room at a time keeps each place under 3 flashes a second).
    private func kickMode(_ c: Ctx, _ p: Pixel) -> (RGB, RGB, RGB) {
        let ln = lane(p), k = c.kickN, hit = c.kickHit
        let col = k % 8 == 0 ? c.acc : c.dom                   // the accent once every 8 kicks
        switch (c.bar / 4 + c.s.trackSeed) % 3 {               // a new shape every 4 bars
        case 0:   // strip after strip
            return (col * hit * (ln == k % 3 ? 1 : 0), .zero, .zero)
        case 1:   // one hard-edged block per strip, a new place on every kick
            let blk = min(5, Int(p.h * 6))
            return (col * hit * (blk == Int(mix64(UInt64(k) &* 3 &+ UInt64(ln)) % 6) ? 1 : 0), .zero, .zero)
        default:  // the strips' thirds in turn, back and forth
            let third = min(2, Int(p.h * 3)), step = [0, 1, 2, 1][k % 4]
            return (col * hit * (third == step ? 1 : 0), .zero, .zero)
        }
    }

    /// Breather: no mapping for a phrase, three soft pools (one per strip, in its own colour) breathing with the bar
    /// and nudged by the kick. The eye rests, the room stays dark, and the next scene hits harder.
    private func solid(_ c: Ctx, _ p: Pixel, _ section: Section) -> (RGB, RGB, RGB) {
        let ln = lane(p)
        let center = 0.2 + 0.6 * hash01(ln + (c.bar / 2) * 3, UInt64(c.s.trackSeed))
        let pool = pow(max(0, 1 - abs(p.h - center) / 0.18), 2)
        if section == .drop { return (pal(c, ln) * pool * (0.3 + 0.7 * c.pulse), .zero, c.acc * c.crash * pool * 0.6) }
        let breath = 0.5 - 0.5 * cos(2 * .pi * c.barPhase)
        return (pal(c, ln) * pool * (0.3 + 0.4 * breath + 0.3 * c.kick), c.acc * c.hit * pool * 0.3, .zero)
    }

    /// Evens the animations out: thin shapes (a snake, a comet) get brighter, ones that cover the ceiling dimmer, so
    /// none looks off and none looks like the lights were switched on. Measured: mean light of each scene over 15 s
    /// in its own moment (testScenesAreBalanced), gain = (moment's geometric mean / scene's mean)^0.75, 0.5…2.2, then trimmed.
    static let gain: [Anim: Float] = [
        .pool: 1.70, .slowWave: 0.62, .slowBeam: 1.55, .stars: 1.32, .plasma: 0.67, .aurora: 0.62, .drift: 1.13,
        .comet: 0.92, .ripple: 0.72, .wave: 0.98, .segments: 1.48, .snake: 1.70, .rain: 0.74, .bounce: 0.50, .checker: 1.0, .eq: 0.93,
        .wave2: 1.01, .chase: 1.02, .mirrorBeam: 1.04, .segments2: 0.99, .converge: 0.84, .pingpong: 0.94, .spiral: 1.60,
        .wipe: 1.40, .stack: 0.82, .trio: 0.80,
        .rise: 0.81, .scanner: 1.32, .ladder: 1.14, .squeeze: 0.92, .closing: 0.90,
        .slam: 1.17, .sweep: 0.90, .burst: 1.05, .zipper: 0.60, .roll: 0.77, .chase8: 1.21, .snakeFast: 1.42, .shock: 1.02,
        .rainFast: 0.85, .blocks: 1.33, .wells: 0.5,
    ]

    private func pal(_ c: Ctx, _ i: Int) -> RGB { [c.dom, c.acc, c.alt][(i % 3 + 3) % 3] }
    /// Which of 3 strips (or which third of a lone strip) a pixel is on.
    private func lane(_ p: Pixel) -> Int { p.strips > 1 ? min(2, p.strip) : min(2, Int(p.h * 3)) }
    private func snakePos(_ p: Pixel) -> Float { p.strips > 1 ? (Float(p.strip) + p.u) / Float(p.strips) : p.u }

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

private enum GridShape { case scanner, chase, wave, ripple, mirror, beam }

enum Anim {
    case pool, slowWave, slowBeam, stars, plasma, aurora, drift
    case comet, ripple, wave, segments, snake, rain, bounce, checker, eq
    case wave2, chase, mirrorBeam, segments2, converge, pingpong, spiral, wipe, stack, trio
    case rise, scanner, ladder, squeeze, closing
    case slam, sweep, burst, zipper, roll, chase8, blocks, snakeFast, shock, rainFast, wells
}

func frac(_ x: Double) -> Float { Float(x - floor(x)) }
func hash01(_ i: Int, _ salt: UInt64) -> Float { Float(mix64(UInt64(i) &+ salt &* 0x9E37_79B9) % 1000) / 1000 }

/// Hue distance in degrees (0...180); greys count as far from everything.
func hueDistance(_ a: RGB, _ b: RGB) -> Float {
    func hue(_ c: RGB) -> Float? {
        let mx = max(c.x, c.y, c.z), d = mx - min(c.x, c.y, c.z)
        guard d > 0.15 else { return nil }
        let h: Float = mx == c.x ? (c.y - c.z) / d : mx == c.y ? 2 + (c.z - c.x) / d : 4 + (c.x - c.y) / d
        return (h * 60 + 360).truncatingRemainder(dividingBy: 360)
    }
    guard let x = hue(a), let y = hue(b) else { return 180 }
    let d = abs(x - y)
    return min(d, 360 - d)
}

func mix64(_ x: UInt64) -> UInt64 {
    var z = x &+ 0x9E37_79B9_7F4A_7C15
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
}

/// ~1 LED in 10 lights up, re-drawn on each hi-hat.
func spark(_ i: Int, _ seed: UInt64) -> Bool {
    var h = UInt64(i) &* 0x9E37_79B9_7F4A_7C15 ^ seed &* 0xBF58_476D_1CE4_E5B9
    h ^= h >> 31
    return h % 10 == 0
}
