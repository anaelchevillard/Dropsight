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
        var k = base
        if s.section == .drop, sectionBeats > 32 { k *= 0.85 }   // long drops calm down a bit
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
    let u: Float          // position along the zone 0...1
    let h: Float          // position along the room axis the zone follows: same way for strips wired in S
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

private struct SceneKey: Equatable { let section: Section; let variant: Int }

/// Everything shared by all pixels for one frame.
private struct Ctx {
    var s: MusicState
    var t: Double
    var dom: RGB          // dominant color of the track's look
    var acc: RGB          // accent color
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
    var diffuser: Bool
    var width: Float      // width of moving shapes (wider behind a diffuser)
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
    private var pixels: [Pixel] = []
    private var buf: [RGB] = [], last: [RGB] = [], dither: [SIMD4<Float>] = []
    private var director = Director()
    private var key = SceneKey(section: .silence, variant: 0), prevKey: SceneKey?
    private var transitionStart = -10.0
    private var lastT: Double?
    // Per-track look (dominant + accent), cross-faded on track changes
    private var look = (dom: hex(0xFF0080), acc: hex(0x00E5FF))
    private var lookFrom = (dom: hex(0xFF0080), acc: hex(0x00E5FF))
    private var lookTarget = (dom: hex(0xFF0080), acc: hex(0x00E5FF))
    private var lookStart = -10.0
    private var lookTrack = -1, lookShift = 0
    private var lookName = ""
    private var lastFlash = -1, lastHoldFlash = -1

    public init(zones: [Zone] = [Zone()]) { setZones(zones) }

    /// Festival-style duos: a saturated main colour + its complement / split-complement as accent (neon pops,
    /// contrast reads in the dark). Spread over the whole wheel, plenty of pink, yellow and green; no whites
    /// (white is the strobe) and no red main colour (red is kept for drops).
    public static let looks: [(RGB, RGB)] = [
        (hex(0xFF1493), hex(0x00E5FF)), (hex(0xFFD000), hex(0xFF00A0)), (hex(0x7CFF00), hex(0x8000FF)),
        (hex(0x00FF60), hex(0xFF2D95)), (hex(0xFF6A00), hex(0x0050FF)), (hex(0x00FFC8), hex(0xFF00C8)),
        (hex(0x9000FF), hex(0xFFC800)), (hex(0x1E40FF), hex(0xFFA000)), (hex(0xFF00FF), hex(0x00FF80)),
        (hex(0x00D0FF), hex(0xFF7A00)), (hex(0xFF0070), hex(0xFFE000)), (hex(0x00E070), hex(0x7A00FF)),
        (hex(0xB000FF), hex(0xA0FF00)), (hex(0x0020FF), hex(0xFF3CB4)), (hex(0xFFB000), hex(0x00C8B4)),
        (hex(0xFF4FD8), hex(0x3DFFB0)),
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
        let period = s.bpm > 0 ? s.period : 0.5
        if let d = manual.dropAt {
            if t - d < 16 * period, t >= d {
                s.section = .drop; s.sectionStart = d
                s.sectionStartBeat = s.beatCount - Int((s.time - d) / period)
            } else if t - d >= 16 * period { manual.dropAt = nil }
        }

        let beats = max(0, (t - s.beatTime) / period)
        let phase = Float(beats - floor(beats))
        let beatIdx = s.beatCount + Int(beats)
        let barBeat = ((beatIdx - s.downbeat) % 4 + 4) % 4
        let bar = max(0, beatIdx - s.downbeat) / 4
        let sectionBeats = Float(beatIdx - s.sectionStartBeat) + phase
        // New scene every 8 bars, in a per-track order; every 4th phrase of a long section is a solid-colour breather
        let phraseIdx = bar / 8
        var variant = Int(mix64(UInt64(s.trackSeed) &* 0x9E37_79B9 &+ UInt64(phraseIdx)) % UInt64(Self.variantCount(s.section)))
        if [.verse, .chorus, .drop].contains(s.section), sectionBeats > 32, phraseIdx % 4 == 3 { variant = -1 }
        updateLook(s, t: t)

        // Drop flips the look (accent becomes dominant) and flips back every 8 bars
        var dom = look.dom, acc = look.acc
        if s.section == .drop, Int(sectionBeats / 32) % 2 == 0 { swap(&dom, &acc) }
        if s.section == .breakdown || s.section == .intro { acc = lerp(acc, dom, 0.5) }   // breaks stay mono-color
        // Red is the drop colour, but saturated red flashes are a seizure trigger of their own (BT.1702): club/festival only
        let redOK = settings.profile == .club || settings.profile == .festival
        if s.section == .drop, s.mood == .intense, redOK { acc = hex(0xFF0020) }

        let progress = s.buildup
        // Build-ups accelerate (1, 2, 4 steps per beat); the real white strobe is kept for two short moments:
        // the end of the build and the first beats of the drop. Rare = it hits, and the eyes rest the rest of the time.
        let accel: Double = s.section == .buildup ? (progress < 0.5 ? 1 : progress < 0.8 ? 2 : 4) : 1
        let sub = Float((beats * accel).truncatingRemainder(dividingBy: 1))
        // last bar before a phrase ends: in a long build, a short burst every 4 bars instead of a minute of strobe
        let buildEnd = s.section == .buildup && progress >= 0.85 && s.dropETA <= 4 && !s.stop && !(settings.blackoutBeforeDrop && s.dropETA <= 1)
        let dropStart = s.section == .drop && t - s.sectionStart > 0.35 && t - s.sectionStart < 0.35 + 4 * period
        let fader = settings.strobe < 0.05 ? 0 : settings.strobe < 0.35 ? 0.5 : settings.strobe > 0.75 ? 2 : 1
        // Kick-loop tracks: the kick slamming back after a cut, and the last beat of every 4th bar of a groove
        let driving = s.drive > 0.6 && [.verse, .chorus, .drop].contains(s.section)
        let impactStrobe = t - s.lastImpact > 0.3 && t - s.lastImpact < 0.3 + 2 * period && s.drive > 0.3
        let barEnd = driving && barBeat == 3 && bar % 4 == 3
        let rate = (buildEnd || dropStart || impactStrobe || barEnd) && director.strobeAllowed
            ? director.rate(period: period, wanted: 4 * fader) : 0
        // A real strobe is a very short flash: one frame per flash. Freezes the motion, dazzles, but adds little
        // light to the room, so the dancers stay in the dark.
        let flashIdx = Int(beats * max(rate, 1))
        let strobeOn = rate > 0 && flashIdx != lastFlash
        if rate > 0 { lastFlash = flashIdx }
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
        let c = Ctx(
            s: s, t: t, dom: dom, acc: acc, period: period, beats: beats, phase: phase,
            beatIdx: beatIdx, barBeat: barBeat, bar: bar, barPhase: (Float(barBeat) + phase) / 4,
            // Slow-ish envelopes: light swells and fades instead of blinking (easier on the eyes over a long night)
            pulse: Float(exp(-Double(phase) * period / 0.3)),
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
            zoneCount: zones.count, diffuser: settings.diffuser, width: settings.diffuser ? 0.18 : 0.1,
            drive: s.drive, kickHit: s.kickStrength * Float(exp(-sinceKick / 0.07)),
            snareHit: s.snareStrength * Float(exp(-(t - s.lastSnare) / 0.07)), sinceImpact: t - s.lastImpact)

        // Scene cross-fades (hard cut into a drop, like a real show)
        let newKey = SceneKey(section: s.section, variant: variant)
        if newKey != key {
            prevKey = key; key = newKey
            transitionStart = s.section == .drop ? -10 : t
        }
        let fade = Float(min(1, (t - transitionStart) / 0.8))

        // Build end: cold-white strobe. Drop: colour strobe (main / accent, a cold-white flash every 4th),
        // never saturated red (seizure risk of its own, BT.1702)
        let flashN = flashIdx
        var strobeColor = coldWhite
        if s.section == .drop, flashN % 4 != 3 {
            let col = flashN % 2 == 0 ? dom : acc
            strobeColor = isRed(col) ? coldWhite : col
        }
        var frame = [RGB](repeating: .zero, count: pixels.count)
        let white = RGB(1, 1, 1)
        for p in pixels {
            var col = shade(c, p, key)
            if fade < 1, let pk = prevKey {
                var c2 = c; c2.s.section = pk.section
                col = lerp(shade(c2, p, pk), col, fade)
            }
            if rate > 0 { col = strobeOn ? strobeColor : col * 0.15 }
            if manual.strobeHold {
                let hz = min(director.maxFlashHz, 2 + 8 * Double(settings.strobe))
                let idx = Int(t * hz)
                let on = idx != lastHoldFlash                    // one frame per flash, like the auto strobe
                lastHoldFlash = idx
                col = director.strobeAllowed ? (on ? coldWhite : .zero) : dom * (on ? 1 : 0.1)
            }
            frame[p.index] = col.clamped(lowerBound: .zero, upperBound: white)
        }

        // Light budget: the room is never flooded, except for the short "big moments"
        let bigMoment = (s.section == .drop && (c.sinceSection < 0.4 || phraseHit(c) > 0.3)) || c.crash > 0.5 || manual.strobeHold || rate > 0 || c.sinceImpact < 0.3
        var budget: Float = switch s.section {
        case .silence: 0
        case .intro, .breakdown: 0.10
        case .verse: 0.15
        case .chorus: 0.25
        case .buildup: 0.08 + 0.4 * progress
        case .drop: 0.35
        }
        budget = bigMoment ? 1 : budget * (1.5 - dark)
        let avg = frame.reduce(Float(0)) { $0 + max($1.x, $1.y, $1.z) } / Float(frame.count)
        let scale = avg > budget ? budget / avg : 1

        // Per-60-fps-frame fade of what was lit: trails behind moving shapes (frame-rate independent)
        var decay: Float = switch s.section {
        case .silence: 0.9
        case .intro, .breakdown: 0.94
        case .verse, .chorus: 0.9
        case .buildup: 0.85
        case .drop: 0.88
        }
        if settings.diffuser { decay = max(decay, s.section == .drop ? 0.9 : 0.95) }   // long soft trails read better through fabric
        if rate > 0 || manual.strobeHold { decay = 0 }                                  // a flash leaves no glow
        let fadeOut = pow(decay, Float(max(dt, 1.0 / 120) * 60))
        var out = [RGB](repeating: .zero, count: pixels.count)
        let k = director.intensity * settings.brightness
        for i in frame.indices {
            buf[i] = pointwiseMax(frame[i] * scale, buf[i] * fadeOut)
            out[i] = buf[i] * k
        }
        if manual.blackout { out = .init(repeating: .zero, count: pixels.count); buf = out }

        // DMX extras
        info.intensity = director.intensity
        info.strobe = rate > 0
        info.fog = s.section == .drop && c.sinceSection < 3 && (settings.profile == .club || settings.profile == .festival)
        let speed: Float = s.section == .drop ? 4 : 1
        info.pan = 0.5 + 0.4 * sin(2 * .pi * c.barPhase * speed / 4 + Float(bar / 8))
        info.tilt = 0.5 + 0.3 * sin(4 * .pi * c.barPhase * speed / 4)

        last = out
        return out
    }

    /// One look per track: chosen once the new track is established (mood known), then kept.
    private func updateLook(_ s: MusicState, t: Double) {
        var target: (dom: RGB, acc: RGB)
        if let p = settings.customPalette, p.count >= 2 {
            target = (p[0], p[1])
        } else if let p = settings.artworkPalette, p.count >= 2 {
            target = (p[0], p[1])
        } else {
            let established = s.beatCount - s.trackStartBeat >= 16 || lookTrack == -1
            let skipped = manual.paletteShift != lookShift
            guard s.trackID != lookTrack || skipped, established, !(manual.lockLook && !skipped && lookTrack != -1) else { return blendLook(t) }
            if skipped, !lookName.isEmpty { settings.dislikedLooks.insert(lookName) }   // "other colours" = don't show me that one again
            // Mood detection is too coarse to pick colours (most electronic tracks are minor = "intense"):
            // every track draws from the whole set
            let fam = Self.looks
            let liked = fam.indices.filter { !settings.dislikedLooks.contains("look#\($0)") }
            var pool = liked.isEmpty ? Array(fam.indices) : liked
            // A new track never keeps the previous track's main colour
            if !skipped, lookTrack != -1 {
                let other = pool.filter { hueDistance(fam[$0].0, lookTarget.dom) > 45 }
                if !other.isEmpty { pool = other }
            }
            let idx = pool[((s.trackSeed + manual.paletteShift) % pool.count + pool.count) % pool.count]
            lookName = "look#\(idx)"
            target = (fam[idx].0, fam[idx].1)
        }
        lookTrack = s.trackID
        lookShift = manual.paletteShift
        if target.dom != lookTarget.dom || target.acc != lookTarget.acc {
            lookFrom = look
            lookTarget = target
            lookStart = t
        }
        blendLook(t)
    }

    private func blendLook(_ t: Double) {
        let k = Float(min(1, max(0, (t - lookStart) / 6)))      // 6 s cross-fade between tracks
        look = k >= 1 ? lookTarget : (mixOKLCH(lookFrom.dom, lookTarget.dom, k), mixOKLCH(lookFrom.acc, lookTarget.acc, k))
    }

    // MARK: - Scenes

    /// Full-room white hit on the first beat of every 8-bar phrase of a drop.
    private func phraseHit(_ c: Ctx) -> Float {
        guard c.s.section == .drop, c.sinceSection > 0.4 else { return 0 }
        let inPhrase = c.sectionBeats.truncatingRemainder(dividingBy: 32)
        return inPhrase < 1 ? c.pulse : 0
    }

    static func variantCount(_ s: Section) -> Int {
        switch s {
        case .silence: 1
        case .buildup: 2
        case .intro, .breakdown: 3
        default: 4
        }
    }

    /// The ceiling as a low-res screen: shapes over (h along the strips, gy across them). Returns 0...1.
    private func grid(_ c: Ctx, _ p: Pixel, _ shape: GridShape, speed: Double = 1) -> Float {
        switch shape {
        case .scanner:        // a bar across every strip, ping-pong
            let k = c.beats / 4 * speed
            let f = Float(k - floor(k))
            let x = Int(k) % 2 == 0 ? f : 1 - f
            return max(0, 1 - abs(p.h - x) / c.width)
        case .chase:          // one strip per beat, in cable order (other zones, e.g. DMX, are not part of it)
            guard p.strips > 1 else { return c.pulse }
            return p.strip == c.beatIdx % p.strips ? c.pulse : 0
        case .wave:           // diagonal waves rolling over the ceiling
            return pow(0.5 + 0.5 * sin(2 * .pi * (p.h * 1.5 + p.gy - Float(c.beats * 0.25 * speed))), c.diffuser ? 3 : 6)
        case .ripple:         // a ring from the middle of the ceiling on each beat
            let r = simd_length(SIMD2<Float>(p.h - 0.5, (p.gy - 0.5) * 0.6))
            return max(0, 1 - abs(r - c.phase * 0.8) / c.width) * (1 - c.phase)
        case .mirror:         // two bars leaving the middle towards both ends, once per beat
            let d = abs(p.h - 0.5) * 2
            return max(0, 1 - abs(d - c.phase) / (c.width * 2)) * (1 - 0.5 * c.phase)
        case .beam:           // a lighthouse beam turning once per bar
            let a = atan2(p.gy - 0.5, p.h - 0.5) / (2 * .pi) + 0.5
            let b = Float((c.beats / 4 * speed).truncatingRemainder(dividingBy: 1))
            let d = abs(a - b)
            return max(0, 1 - min(d, 1 - d) / (c.width * 0.8))
        }
    }

    /// Soft-edged segments, a different random subset at each `step`: lit share = coverage.
    private func mask(_ c: Ctx, _ p: Pixel, step: Int, coverage: Float, salt: UInt64 = 0) -> Float {
        let segs = c.diffuser ? max(2, p.segs / 3) : p.segs           // fine segments blur away behind fabric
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

    private func shade(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> RGB {
        let (base, accent, fx) = layers(c, p, key)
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
        let k = c.beats / 2 + Double(p.zone) * 0.33
        let f = Float(k - floor(k)), fwd = Int(k) % 2 == 0
        let head = fwd ? f : 1 - f
        let behind = fwd ? head - p.h : p.h - head
        return behind >= -0.01 ? exp(-max(0, behind) * (c.diffuser ? 5 : 9)) : 0
    }

    /// Returns (base/wash, accents, fx) for one pixel. Black is the canvas; white is kept for the strobe.
    private func layers(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> (RGB, RGB, RGB) {
        let s = c.s, white = coldWhite, u = p.u
        let t = Float(c.t)
        let sparkle: Float = !c.diffuser && spark(p.index, c.seed) ? c.hat * s.high * 0.5 : 0
        if key.variant == -1 { return solid(c, p, key.section) }
        if c.sinceImpact < 0.3, [.verse, .chorus, .drop].contains(key.section) {   // the kick slams back: one hit
            let k = Float(c.sinceImpact / 0.3)
            let blast = lerp(c.acc, c.dom, k) * (1 - 0.5 * k)
            return (blast, .zero, .zero)
        }
        if c.drive > 0.6, [.verse, .chorus, .drop].contains(key.section) { return follow(c, p, key) }

        switch key.section {
        case .silence:
            return (.zero, .zero, .zero)

        case .intro, .breakdown:
            let breath = 0.6 + 0.4 * (0.5 - 0.5 * cos(2 * .pi * c.barPhase))
            let tint = lerp(c.dom, c.acc, s.vocals * 0.5)
            let shape: Float
            switch key.variant {
            case 1: shape = grid(c, p, .wave, speed: 0.5)
            case 2: shape = grid(c, p, .beam, speed: 0.25) * 0.8
            default:   // one soft pool of light drifting slowly; the rest of the room stays dark
                let center = 0.5 + 0.35 * sin(t * 0.12 + Float(p.zone) * 1.7)
                shape = pow(max(0, 1 - abs(p.h - center) / (0.1 + 0.12 * s.mid)), 2) * focus(c, p, others: 0.35)
            }
            return (tint * shape * (0.15 + 0.35 * s.level) * breath, .zero, white * sparkle * shape * 0.3)

        case .verse:
            let lvl = 0.3 + 0.4 * s.level
            switch key.variant {
            case 0:
                let k = comet(c, p)
                return (c.dom * k * lvl, c.acc * k * c.kick * 0.3, white * sparkle * k * 0.3)
            case 1:
                let r = grid(c, p, .ripple)
                return (c.dom * r * lvl, c.acc * r * c.kick * 0.4, .zero)
            case 2:
                let w = grid(c, p, .wave, speed: 0.5)
                return (lerp(c.dom, c.acc, p.gy * 0.5) * w * lvl * (0.7 + 0.3 * c.pulse), .zero, white * sparkle * w * 0.3)
            default:   // soft segments swapping on the beat
                let m = mask(c, p, step: c.beatIdx, coverage: c.coverage)
                return (c.dom * m * lvl * (0.6 + 0.4 * c.pulse) * focus(c, p, others: 0.25), c.acc * m * c.kick * 0.3, white * sparkle * m * 0.3)
            }

        case .chorus:
            let lvl = 0.35 + 0.45 * s.level
            switch key.variant {
            case 0:   // two-colour diagonal waves
                let w = grid(c, p, .wave)
                return (lerp(c.dom, c.acc, p.gy) * w * lvl * (0.7 + 0.3 * c.pulse), .zero, c.acc * c.crash * 0.6)
            case 1:   // strips answer one another, one per beat, with trails
                let ch = grid(c, p, .chase)
                return (c.dom * ch * lvl + c.acc * 0.05, .zero, white * sparkle * ch + c.acc * c.crash * 0.6)
            case 2:   // mirrored bars opening from the middle on each beat, a slow accent beam behind
                return (c.dom * grid(c, p, .mirror) * lvl, c.acc * grid(c, p, .beam, speed: 0.5) * 0.3, c.acc * c.crash * 0.6)
            default:
                let m = mask(c, p, step: c.beatIdx, coverage: c.coverage)
                let seg = Int(u * Float(p.segs))
                let base = ((seg + c.beatIdx) % 2 == 0 ? c.dom : c.acc) * m * lvl * (0.6 + 0.4 * c.pulse)
                return (base, .zero, white * sparkle * m + c.acc * c.crash * 0.6)
            }

        case .buildup:
            if s.stop || (c.blackoutBeforeDrop && s.dropETA <= 1 && s.buildup > 0.4) { return (.zero, .zero, .zero) }
            let pr = s.buildup
            let calm: Float = s.dropETA < 4 ? max(0.25, Float(s.dropETA) / 4) : 1     // hold back before the drop
            let tint = lerp(c.dom, white, pr * 0.35)                                // a touch of cold white, never a white wash
            let swell = exp(-c.subPhase * 2)                                       // soft pulses that speed up
            if key.variant == 1 {   // a scanner bar that speeds up with the build
                let speed: Double = pr < 0.5 ? 1 : pr < 0.8 ? 2 : 4
                let b = grid(c, p, .scanner, speed: speed)
                return (tint * b * (0.2 + 0.6 * pr) * calm, c.acc * b * c.snare * 0.4, .zero)
            }
            let rise: Float = p.h <= 0.15 + 0.85 * pr ? 1 : 0.1                     // light fills the ceiling as the build grows
            let m = mask(c, p, step: Int(c.beats * c.strobeRate), coverage: c.coverage)
            return (tint * rise * (0.08 + 0.3 * pr) * calm, tint * m * rise * swell * (0.2 + 0.5 * pr) * calm, .zero)

        case .drop:
            if c.sinceSection < 0.35 {        // the one moment the whole room goes full, in colour
                let k = Float(c.sinceSection / 0.35)
                let blast = c.strobeAllowed ? lerp(c.acc, c.dom, k) : c.dom * (0.6 + 0.4 * k)   // calm profiles: no colour flash
                return (blast, blast, blast)
            }
            let ph = phraseHit(c)
            if ph > 0.05 { let h = c.acc * ph; return (h, h, h) }
            let fx = white * sparkle * 0.5 + c.acc * c.crash * 0.6
            switch key.variant {
            case 0:   // a bar sweeping the ceiling on each beat, whole strips glow on the downbeat
                let b = grid(c, p, .scanner, speed: 4)
                return (c.dom * b, c.acc * (c.barBeat == 0 ? c.pulse * 0.5 : 0), fx)
            case 1:   // bars opening from the middle on each beat
                return (c.dom * grid(c, p, .mirror), c.acc * grid(c, p, .beam, speed: 2) * 0.4, fx)
            case 2:   // a ring on each beat + a turning accent beam
                return (c.dom * grid(c, p, .ripple), c.acc * grid(c, p, .beam, speed: 2) * 0.5, fx)
            default:  // strips answer each other: one in colour on the beat, the others low in the accent
                let ch = grid(c, p, .chase)
                return (c.dom * ch + c.acc * 0.08, .zero, fx)
            }
        }
    }

    /// Kick-loop tracks: the light copies the drums, black in between. Kick = main colour,
    /// snare / clap = accent, synth stabs = a flash of the accent on the whole ceiling.
    private func follow(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> (RGB, RGB, RGB) {
        let stab = c.s.lastHit > c.s.lastKick ? c.hit : 0
        switch (key.variant + c.s.trackSeed) % 3 {
        case 0:   // every kick lights the next strip in full, every snare the whole ceiling in the accent
            let n = max(1, p.strips)
            let lit: Float = n > 1 ? (p.strip == c.beatIdx % n ? 1 : 0) : 1
            return (c.dom * c.kickHit * lit, c.acc * c.snareHit * 0.7, c.acc * stab * 0.5)
        case 1:   // every kick fires a bar from the middle outwards, snares on the far ends
            let m = grid(c, p, .mirror)
            let edge: Float = p.h < 0.15 || p.h > 0.85 ? c.snareHit : 0
            return (c.dom * max(m * c.pulse, c.kickHit * 0.6 * m), c.acc * edge, c.acc * stab * 0.5)
        default:  // the whole ceiling punches on each kick, short; the accent answers on the snares
            return (c.dom * c.kickHit, c.acc * c.snareHit * 0.6 * grid(c, p, .chase), c.acc * stab * 0.4)
        }
    }

    /// Solid-colour breather: no mapping for a phrase, the eye rests (and the next scene hits harder).
    private func solid(_ c: Ctx, _ p: Pixel, _ section: Section) -> (RGB, RGB, RGB) {
        if section == .drop { return (c.dom * (0.2 + 0.6 * c.pulse), .zero, c.acc * c.crash * 0.6) }
        let breath = 0.5 - 0.5 * cos(2 * .pi * c.barPhase)
        return (c.dom * (0.2 + 0.3 * breath), c.acc * c.hit * 0.3, .zero)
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

private enum GridShape { case scanner, chase, wave, ripple, mirror, beam }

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
