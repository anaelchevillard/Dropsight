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
        case .soft: (2, 0.6, false)
        case .club: (6, 0.9, true)
        case .festival: (10, 1, true)
        case .safe: (3, 0.7, false)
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

    public init(zones: [Zone] = [Zone()]) { setZones(zones) }

    /// Two related colors per look, as LDs do (warm = energy, cool = emotion); one is picked per track.
    public static let looks: [Mood: [(RGB, RGB)]] = [
        .euphoric: [(hex(0xFF0080), hex(0x00E5FF)), (hex(0xFF5A00), hex(0x1E50FF)), (hex(0xFFB000), hex(0xFF0090)), (hex(0xFF2D95), hex(0x00D6B4))],
        .intense: [(hex(0xFF0010), hex(0x6A00FF)), (hex(0xFF1000), hex(0x0030FF)), (hex(0x7000FF), hex(0xFF0030)), (hex(0xFF3000), hex(0x00C8FF))],
        .chill: [(hex(0x00C9A7), hex(0xFF7EB3)), (hex(0x00A8FF), hex(0xFFAA33)), (hex(0x9D7CFF), hex(0x3DFFB0))],
        .melancholic: [(hex(0x1030FF), hex(0xB000FF)), (hex(0x3A00C8), hex(0x00B4FF)), (hex(0x0040FF), hex(0xD000FF))],
    ]

    public func setZones(_ z: [Zone]) {
        zones = z.filter(\.enabled)
        pixels = []; ranges = []
        let center = SIMD3<Float>(0.5, 0.5, 0.5)
        for (zi, zone) in zones.enumerated() {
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
                pixels.append(Pixel(zone: zi, u: u, h: flipped ? 1 - u : u, gy: ax == 0 ? p.y : p.x, v: v, pos: p, d: d, role: zone.role,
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

        let progress = s.buildup
        let wanted: Double = switch s.section {
        case .buildup: progress < 0.5 ? 0 : progress < 0.8 ? 2 : 4
        case .drop: 2
        default: 0
        }
        let fader = settings.strobe < 0.05 ? 0 : settings.strobe < 0.35 ? 0.5 : settings.strobe > 0.75 ? 2 : 1
        let rate = director.strobeAllowed ? director.rate(period: period, wanted: wanted * fader) : 0
        let sub = rate > 0 ? Float((beats * rate).truncatingRemainder(dividingBy: 1)) : phase
        let strobeOn = rate > 0 && sub < 0.25
        director.update(s, profile: settings.profile, strobing: strobeOn && (s.section == .drop || s.section == .buildup),
                        dt: dt, sectionBeats: sectionBeats)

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
            pulse: Float(exp(-Double(phase) * period / 0.12)),
            kick: s.kickStrength * Float(exp(-sinceKick / 0.15)),
            kickDip: sinceKick < 1 ? Float(exp(-sinceKick / 0.15)) : 0,
            snare: s.snareStrength * Float(exp(-(t - s.lastSnare) / 0.1)),
            hat: Float(exp(-(t - s.lastHat) / 0.06)),
            hit: Float(exp(-(t - s.lastHit) / 0.2)),
            crash: Float(exp(-(t - s.lastCrash) / 0.25)),
            shock: Float(sinceKick) * 1.8,
            sinceSection: t - s.sectionStart, sectionBeats: sectionBeats,
            seed: UInt64(max(0, s.lastHat * 1000)),
            strobeOn: strobeOn, strobeRate: rate, strobeAllowed: director.strobeAllowed,
            blackoutBeforeDrop: settings.blackoutBeforeDrop, subPhase: sub,
            coverage: min(1, baseCoverage * (1.3 - 0.6 * dark)),
            zoneCount: zones.count, diffuser: settings.diffuser, width: settings.diffuser ? 0.18 : 0.1)

        // Scene cross-fades (hard cut into a drop, like a real show)
        let newKey = SceneKey(section: s.section, variant: variant)
        if newKey != key {
            prevKey = key; key = newKey
            transitionStart = s.section == .drop ? -10 : t
        }
        let fade = Float(min(1, (t - transitionStart) / 0.8))

        var frame = [RGB](repeating: .zero, count: pixels.count)
        let white = RGB(1, 1, 1)
        for p in pixels {
            var col = shade(c, p, key)
            if fade < 1, let pk = prevKey {
                var c2 = c; c2.s.section = pk.section
                col = lerp(shade(c2, p, pk), col, fade)
            }
            if manual.strobeHold {
                let hz = min(director.maxFlashHz, 2 + 8 * Double(settings.strobe))
                let on = (t * hz).truncatingRemainder(dividingBy: 1) < 0.3
                col = director.strobeAllowed ? (on ? white : .zero) : dom * (on ? 1 : 0.1)
            }
            frame[p.index] = col.clamped(lowerBound: .zero, upperBound: white)
        }

        // Light budget: the room is never flooded, except for the short "big moments"
        let bigMoment = (s.section == .drop && (c.sinceSection < 0.4 || phraseHit(c) > 0.3)) || c.crash > 0.5 || manual.strobeHold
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

        let decay: Float = switch s.section {
        case .silence: 0.9
        case .intro, .breakdown: 0.9
        case .verse, .chorus: 0.75
        case .buildup: 0.5
        case .drop: 0.55
        }
        let fadeOut = settings.diffuser ? max(decay, s.section == .drop ? 0.8 : 0.93) : decay   // long soft trails read better through fabric
        var out = [RGB](repeating: .zero, count: pixels.count)
        let k = director.intensity * settings.brightness
        for i in frame.indices {
            buf[i] = pointwiseMax(frame[i] * scale, buf[i] * fadeOut)
            out[i] = buf[i] * k
        }
        if manual.blackout { out = .init(repeating: .zero, count: pixels.count); buf = out }

        // DMX extras
        info.intensity = director.intensity
        info.strobe = strobeOn && director.strobeAllowed && (s.section == .drop || s.section == .buildup)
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
            let fam = Self.looks[s.mood]!
            let liked = fam.indices.filter { !settings.dislikedLooks.contains("\(s.mood.rawValue)#\($0)") }
            let pool = liked.isEmpty ? Array(fam.indices) : liked
            let idx = pool[((s.trackSeed + manual.paletteShift) % pool.count + pool.count) % pool.count]
            lookName = "\(s.mood.rawValue)#\(idx)"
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
        case .drop: 4
        default: 3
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
        case .chase:          // one strip per beat
            guard c.zoneCount > 1 else { return c.pulse }
            return p.zone == c.beatIdx % c.zoneCount ? c.pulse : 0
        case .wave:           // diagonal waves rolling over the ceiling
            return pow(0.5 + 0.5 * sin(2 * .pi * (p.h * 1.5 + p.gy - Float(c.beats * 0.25 * speed))), c.diffuser ? 3 : 6)
        case .ripple:         // a ring from the middle of the ceiling on each beat
            let r = simd_length(SIMD2<Float>(p.h - 0.5, (p.gy - 0.5) * 0.6))
            return max(0, 1 - abs(r - c.phase * 0.8) / c.width) * (1 - c.phase)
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

    /// Returns (base/wash, accents, fx) for one pixel. Black is the canvas.
    private func layers(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> (RGB, RGB, RGB) {
        let s = c.s, white = RGB(1, 1, 1), u = p.u
        let t = Float(c.t)
        let r = abs(p.d - c.shock)
        let shockRing: Float = r < 0.06 ? (1 - r / 0.06) * c.kick : 0
        let snareEdge: Float = (u < 0.08 || u > 0.92) ? c.snare : 0
        let sparkle: Float = !c.diffuser && spark(p.index, c.seed) ? c.hat * s.high : 0
        if key.variant == -1 { return solid(c, p, key.section) }

        switch key.section {
        case .silence:
            return (.zero, .zero, .zero)

        case .intro, .breakdown:
            // One soft pool of light drifting slowly; the rest of the room stays dark
            let center = 0.5 + 0.35 * sin(t * 0.12 + Float(p.zone) * 1.7 + Float(key.variant) * 2)
            let width = 0.1 + 0.12 * s.mid
            let pool = pow(max(0, 1 - abs(p.h - center) / width), 2)
            let breath = 0.6 + 0.4 * (0.5 - 0.5 * cos(2 * .pi * c.barPhase))
            let tint = lerp(c.dom, c.acc, s.vocals * 0.5)
            let shape: Float = switch key.variant {
            case 1: grid(c, p, .wave, speed: 0.5)
            case 2: grid(c, p, .beam, speed: 0.25) * 0.8
            default: pool * focus(c, p, others: 0.35)
            }
            let base = tint * shape * (0.15 + 0.35 * s.level) * breath
            return (base, c.acc * snareEdge * 0.15, white * sparkle * shape * 0.3)

        case .verse:
            let pump = 1 - 0.6 * c.kickDip
            if key.variant == 1 {   // comets in the dark, one per beat
                let head = c.beatIdx % 2 == 0 ? c.phase : 1 - c.phase
                let tail = c.beatIdx % 2 == 0 ? max(0, head - p.h) : max(0, p.h - head)
                let comet: Float = (p.h - head) * (c.beatIdx % 2 == 0 ? 1 : -1) <= 0.01 ? exp(-tail * (c.diffuser ? 6 : 12)) : 0
                return (c.dom * comet * 0.7 * focus(c, p, others: 0.3), c.acc * shockRing * 0.5, white * sparkle * comet * 0.4)
            }
            if key.variant == 2 {   // a ring on each beat, accent on the kick
                let r = grid(c, p, .ripple)
                return (c.dom * r * (0.3 + 0.4 * s.level), c.acc * r * c.kick * 0.5, white * sparkle * r * 0.4)
            }
            let m = mask(c, p, step: c.beatIdx, coverage: c.coverage)
            let base = c.dom * m * (0.3 + 0.4 * s.level) * pump * focus(c, p, others: 0.25)
            let accent = c.acc * shockRing * 0.6 + c.acc * m * c.kick * 0.5
            return (base, accent, white * sparkle * m * 0.5)

        case .chorus:
            let pump = 1 - 0.4 * c.kickDip
            if key.variant == 1 {   // two-colour diagonal waves
                let w = grid(c, p, .wave)
                return (lerp(c.dom, c.acc, p.gy) * w * (0.35 + 0.4 * c.pulse) * pump, c.acc * shockRing * 0.5, white * c.crash * 0.8)
            }
            if key.variant == 2 {   // strips answer one another, one per beat
                let ch = grid(c, p, .chase)
                return (c.dom * ch * 0.9 + c.acc * 0.06 * pump, c.acc * shockRing * 0.4, white * (sparkle * ch + c.crash * 0.8))
            }
            let m = mask(c, p, step: c.beatIdx, coverage: c.coverage)
            let seg = Int(u * Float(p.segs))
            var base = ((seg + c.beatIdx) % 2 == 0 ? c.dom : c.acc) * m * (0.35 + 0.5 * c.pulse) * pump * focus(c, p, others: 0.5)
            if c.barBeat == 0 { base += c.dom * (1 - m) * 0.5 * c.pulse }      // downbeat: the dark gaps answer
            let accent = c.acc * shockRing + white * c.hit * 0.3 * m
            return (base, accent, white * (sparkle * m + c.crash * 0.8))

        case .buildup:
            if s.stop || (c.blackoutBeforeDrop && s.dropETA <= 1 && s.buildup > 0.4) { return (.zero, .zero, .zero) }
            let pr = s.buildup
            let calm: Float = s.dropETA < 4 ? max(0.25, Float(s.dropETA) / 4) : 1     // hold back before the drop
            let step = Int(c.beats * max(1, c.strobeRate))
            let m = mask(c, p, step: step, coverage: c.coverage)
            let tint = lerp(c.dom, white, pr * 0.8)
            let flash: Float = c.strobeRate > 0 ? (c.strobeOn ? 1 : 0.05) : exp(-c.subPhase * 5)
            if key.variant == 1 {   // a scanner bar that speeds up with the build
                let speed: Double = pr < 0.5 ? 1 : pr < 0.8 ? 4 : 8
                let b = grid(c, p, .scanner, speed: speed)
                return (tint * b * (0.2 + 0.6 * pr) * calm, c.acc * snareEdge * (0.3 + 0.7 * pr), tint * flash * b * pr * calm)
            }
            let rise: Float = p.h <= 0.15 + 0.85 * pr ? 1 : 0.15        // light sweeps across all strips as the build grows
            let base = tint * m * (0.08 + 0.3 * pr) * calm * rise
            let fx = tint * flash * m * (0.2 + 0.8 * pr) * calm * rise
            return (base, c.acc * snareEdge * (0.3 + 0.7 * pr), fx)

        case .drop:
            if c.sinceSection < 0.35 {        // the one moment the whole room goes full
                let k = Float(c.sinceSection / 0.35)
                let blast = lerp(c.strobeAllowed ? white : c.dom, c.dom, k)
                return (blast, blast, blast)
            }
            let ph = phraseHit(c)
            if ph > 0.05 { let h = lerp(c.dom, white, c.strobeAllowed ? 0.8 : 0) * ph; return (h, h, h) }
            let accent = white * shockRing * 0.8 + c.acc * snareEdge
            var fx = white * sparkle * 0.6 + white * c.crash * 0.8
            let base: RGB
            if key.variant == 0 {
                let m = mask(c, p, step: c.beatIdx, coverage: c.coverage)
                // High contrast: bright on the beat, dark in between; bar downbeat lights the whole zone
                base = c.dom * (c.barBeat == 0 ? max(m, 0.7) : m) * (0.15 + 0.85 * c.pulse)
                let off = c.phase * 2 - floor(c.phase * 2)
                if c.strobeAllowed, c.bar % 4 == 3, s.level > 0.75, c.phase >= 0.5, off < 0.08, m > 0 { fx = white }
            } else if key.variant == 2 {   // scanner bar across the ceiling, one pass per beat, full strips on the downbeat
                let b = grid(c, p, .scanner, speed: 4)
                base = c.dom * max(b, c.barBeat == 0 ? c.pulse * 0.8 : 0)
            } else if key.variant == 3 {   // ring on each beat + a turning accent beam
                base = c.dom * grid(c, p, .ripple) + c.acc * grid(c, p, .beam, speed: 2) * 0.5
            } else {   // zones answer each other: on-beat / off-beat
                let on = p.zone % 2 == c.beatIdx % 2
                let m = c.zoneCount > 1 ? 1 : mask(c, p, step: c.beatIdx, coverage: c.coverage)
                base = (on ? c.dom : c.acc) * m * (on ? 0.25 + 0.75 * c.pulse : 0.05)
                if c.strobeOn, !on, c.bar % 4 == 3 { fx = white * m }
            }
            return (base, accent, fx)
        }
    }

    /// Solid-colour breather: no mapping for a phrase, the eye rests (and the next scene hits harder).
    private func solid(_ c: Ctx, _ p: Pixel, _ section: Section) -> (RGB, RGB, RGB) {
        if section == .drop { return (c.dom * (0.15 + 0.85 * c.pulse), .zero, RGB(1, 1, 1) * c.crash * 0.8) }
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
            if rgbw { w = min(c.x, c.y, c.z); c -= w }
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

private enum GridShape { case scanner, chase, wave, ripple, beam }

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
