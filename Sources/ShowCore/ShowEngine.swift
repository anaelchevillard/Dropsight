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
        if s.section == .silence { k *= 0.5 }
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
    let v: Float          // row in a matrix 0...1 (0 = top)
    let pos: SIMD3<Float> // room position
    let d: Float          // distance to the room center 0...1
    let role: ZoneRole
    let index: Int
    let isMatrix: Bool
}

private struct SceneKey: Equatable { let section: Section; let variant: Int }

/// Everything shared by all pixels for one frame.
private struct Ctx {
    var s: MusicState
    var t: Double
    var lut: [RGB]
    var pal: [RGB]
    var shift: Int
    var period: Double
    var beats: Double
    var phase: Float
    var beatIdx: Int
    var barBeat: Int
    var barPhase: Float
    var pulse: Float, kick: Float, kickDip: Float, snare: Float, hat: Float, hit: Float, crash: Float, chord: Float
    var shock: Float
    var chordPos: Float
    var sinceSection: Double
    var sectionBeats: Float
    var seed: UInt64
    var strobeOn: Bool
    var strobeRate: Double
    var strobeAllowed: Bool
    var melody: RGB
    var blackoutBeforeDrop: Bool
    var subPhase: Float

    func col(_ i: Int) -> RGB { pal[((i + shift) % pal.count + pal.count) % pal.count] }
    func grad(_ x: Float) -> RGB { lut[Int((x - floor(x)) * 255.99)] }
}

/// Turns a `MusicState` into colors for every zone, concert-style.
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

    public init(zones: [Zone] = [Zone()]) { setZones(zones) }

    public static let palettes: [Mood: [RGB]] = [
        .euphoric: [hex(0xFF0080), hex(0xFF6A00), hex(0xFFD000), hex(0x00E5FF)],
        .intense: [hex(0xFF0010), hex(0x7A00FF), hex(0xFF3D00), hex(0x2040FF)],
        .chill: [hex(0x00C9A7), hex(0x00A8FF), hex(0xFF7EB3), hex(0x9D7CFF)],
        .melancholic: [hex(0x1030FF), hex(0x5A00C8), hex(0x00B4FF), hex(0xB000FF)],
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
            for i in 0..<n {
                let col = i % w, row = i / w
                let u = w > 1 ? Float(col) / Float(w - 1) : 0.5
                let v = h > 1 ? Float(row) / Float(h - 1) : 0
                var p = zone.start + (zone.end - zone.start) * u
                if zone.matrixWidth > 0 { p.z = min(1, p.z + 0.25 * (1 - v)) }
                let d = min(1, simd_distance(p, center) / 0.866)
                pixels.append(Pixel(zone: zi, u: u, v: v, pos: p, d: d, role: zone.role,
                                    index: pixels.count, isMatrix: zone.matrixWidth > 0))
            }
            ranges.append(startIdx..<pixels.count)
        }
        positions = pixels.map(\.pos)
        buf = .init(repeating: .zero, count: pixels.count)
        last = buf
        dither = .init(repeating: .zero, count: pixels.count)
    }

    /// `t` is analyzer time (already shifted by latency compensation). Returns gamma-corrected colors 0...1.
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
        let phrase = max(0, beatIdx - s.downbeat) / 32
        let sectionBeats = Float(beatIdx - s.sectionStartBeat) + phase
        let variant = (s.trackSeed + phrase) % 2

        // Palette: forced/custom > album artwork > mood
        var pal = Self.palettes[s.mood]!
        if let a = settings.artworkPalette, a.count >= 2 { pal = a }
        if let c = settings.customPalette, c.count >= 2 { pal = c }
        let shift = phrase + manual.paletteShift
        var lut = [RGB](repeating: .zero, count: 256)
        for x in 0..<256 {
            let y = Float(x) / 256 * Float(pal.count), i = Int(y)
            lut[x] = mixOKLCH(pal[((i + shift) % pal.count + pal.count) % pal.count],
                              pal[((i + 1 + shift) % pal.count + pal.count) % pal.count], y - Float(i))
        }

        // Strobe subdivision wanted by the section, capped by the director
        let wanted: Double = switch s.section {
        case .buildup: s.buildup < 0.4 ? 1 : s.buildup < 0.75 ? 2 : 4
        case .drop: 2
        default: 0
        }
        let rate = director.strobeAllowed ? director.rate(period: period, wanted: wanted) : 0
        let sub = rate > 0 ? Float((beats * rate).truncatingRemainder(dividingBy: 1)) : phase
        let strobeOn = rate > 0 && sub < 0.25
        director.update(s, profile: settings.profile, strobing: strobeOn && (s.section == .drop || s.section == .buildup),
                        dt: dt, sectionBeats: sectionBeats)

        let sinceKick = t - s.lastKick
        let melody = hsv(Float((s.pitchClass * 7) % 12) / 12, 1, 1)   // circle of fifths → hue
        let c = Ctx(
            s: s, t: t, lut: lut, pal: pal, shift: shift, period: period, beats: beats, phase: phase,
            beatIdx: beatIdx, barBeat: barBeat, barPhase: (Float(barBeat) + phase) / 4,
            pulse: Float(exp(-Double(phase) * period / 0.12)),
            kick: s.kickStrength * Float(exp(-sinceKick / 0.15)),
            kickDip: sinceKick < 1 ? Float(exp(-sinceKick / 0.15)) : 0,
            snare: s.snareStrength * Float(exp(-(t - s.lastSnare) / 0.1)),
            hat: Float(exp(-(t - s.lastHat) / 0.06)),
            hit: Float(exp(-(t - s.lastHit) / 0.2)),
            crash: Float(exp(-(t - s.lastCrash) / 0.25)),
            chord: Float(exp(-(t - s.lastChordChange) / 0.5)),
            shock: Float(sinceKick) * 1.8,
            chordPos: Float(t - s.lastChordChange) * 2,
            sinceSection: t - s.sectionStart, sectionBeats: sectionBeats,
            seed: UInt64(max(0, s.lastHat * 1000)),
            strobeOn: strobeOn, strobeRate: rate, strobeAllowed: director.strobeAllowed,
            melody: melody, blackoutBeforeDrop: settings.blackoutBeforeDrop, subPhase: sub)

        // Scene cross-fades (hard cut into a drop, like a real show)
        let newKey = SceneKey(section: s.section, variant: variant)
        if newKey != key {
            prevKey = key; key = newKey
            transitionStart = s.section == .drop ? -10 : t
        }
        let fade = Float(min(1, (t - transitionStart) / 0.8))

        let decay: Float = switch s.section {
        case .silence: 0.97
        case .intro, .breakdown: 0.9
        case .verse: 0.8
        case .chorus: 0.75
        case .buildup: 0.5
        case .drop: 0.6
        }

        var out = [RGB](repeating: .zero, count: pixels.count)
        let white = RGB(1, 1, 1)
        let k = director.intensity * settings.brightness
        for p in pixels {
            var col = shade(c, p, key)
            if fade < 1, let pk = prevKey {
                var c2 = c; c2.s.section = pk.section
                col = lerp(shade(c2, p, pk), col, fade)
            }
            if manual.strobeHold {
                let hz = min(director.maxFlashHz, 8)
                let on = (t * hz).truncatingRemainder(dividingBy: 1) < 0.3
                col = director.strobeAllowed ? (on ? white : .zero) : c.col(0) * (on ? 1 : 0.2)
            }
            col = col.clamped(lowerBound: .zero, upperBound: white)
            buf[p.index] = pointwiseMax(col, buf[p.index] * decay)
            out[p.index] = buf[p.index] * k
        }
        if manual.blackout { out = .init(repeating: .zero, count: pixels.count); buf = out }

        // DMX extras
        info.intensity = director.intensity
        info.strobe = strobeOn && director.strobeAllowed && (s.section == .drop || s.section == .buildup)
        info.fog = s.section == .drop && c.sinceSection < 3 && (settings.profile == .club || settings.profile == .festival)
        let speed: Float = s.section == .drop ? 4 : 1
        info.pan = 0.5 + 0.4 * sin(2 * .pi * c.barPhase * speed / 4 + Float(phrase))
        info.tilt = 0.5 + 0.3 * sin(4 * .pi * c.barPhase * speed / 4)

        last = out
        return out
    }

    // MARK: - Scenes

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
        if p.isMatrix { return (1 - p.v) <= v ? c.grad(1 - p.v) : .zero }
        return c.grad(p.u) * v
    }

    /// Returns (base/wash, accents, fx) for one pixel.
    private func layers(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> (RGB, RGB, RGB) {
        let s = c.s, white = RGB(1, 1, 1), u = p.u
        let t = Float(c.t)
        // Instrument roles
        let bassGlow = c.col(0) * s.bass * max(0, 1 - p.d / 0.55) * 0.5
        let melody = c.melody * s.vocals * 0.35
        let r = abs(p.d - c.shock)
        let shockRing: Float = r < 0.07 ? (1 - r / 0.07) * c.kick : 0
        let snareEdge: Float = (u < 0.12 || u > 0.88 || p.d > 0.75) ? c.snare : 0
        let sparkle: Float = spark(p.index, c.seed) ? c.hat * s.high * 0.8 : 0
        let chordWipe = c.col(2) * c.chord * max(0, 1 - abs(u - c.chordPos) * 4) * 0.5
        let crash = white * c.crash * 0.8

        switch key.section {
        case .silence:
            return (c.grad(u + t * 0.02) * 0.04, .zero, .zero)

        case .intro, .breakdown:
            var base: RGB
            if key.variant == 0 {
                let breath = 0.5 - 0.5 * cos(2 * .pi * c.barPhase)
                base = c.grad(u * 0.7 + t * 0.04) * (0.12 + 0.3 * s.level * breath)
            } else {   // aurora
                let wave = 0.15 * sin(t * 0.35 + p.pos.x * 7) + 0.1 * sin(t * 0.21 + p.pos.y * 5)
                base = c.grad(u * 0.5 + wave) * (0.1 + 0.25 * (0.5 + 0.5 * sin(t * 0.5 + u * 9))) * (0.6 + 0.6 * s.level)
            }
            base += c.col(2) * max(0, 1 - p.d / (0.2 + 0.6 * s.mid)) * 0.4 * s.mid + melody
            return (base, c.col(1) * snareEdge * 0.3 + chordWipe, white * sparkle * 0.3)

        case .verse:
            let pump = 1 - 0.6 * c.kickDip                        // sidechain "pump"
            var base: RGB, accent = lerp(c.col(1), white, 0.3) * shockRing + c.col(2) * snareEdge * 0.6 + chordWipe
            if key.variant == 0 {
                base = c.grad(u * 1.5 - c.barPhase) * (0.25 + 0.35 * s.level) * pump
            } else {   // comets running along the strips on each beat
                base = c.grad(u * 0.6 + t * 0.03) * 0.18 * pump
                let head = c.beatIdx % 2 == 0 ? c.phase : 1 - c.phase
                accent += c.col(c.beatIdx) * exp(-abs(u - head) * 14) * 0.9
            }
            return (base + bassGlow + melody, accent, white * (sparkle + c.crash * 0.8))

        case .chorus:
            let pump = 1 - 0.4 * c.kickDip
            let base = key.variant == 0
                ? c.col(Int(u * 8) + c.beatIdx) * (0.45 + 0.55 * c.pulse) * pump
                : c.col(c.beatIdx + (u < 0.5 ? 0 : 1)) * (0.4 + 0.6 * c.pulse) * pump
            let accent = c.col(c.beatIdx + 1) * shockRing + c.col(3) * snareEdge + c.col(c.beatIdx) * c.hit * 0.6 + chordWipe
            return (base + melody * 0.5 + bassGlow * 0.5, accent, white * sparkle + crash)

        case .buildup:
            if s.stop || (c.blackoutBeforeDrop && s.dropETA <= 1 && s.buildup > 0.4) { return (.zero, .zero, .zero) }
            let pr = s.buildup
            let calm: Float = s.dropETA < 4 ? max(0.25, Float(s.dropETA) / 4) : 1     // hold back before the drop
            let lit: Float = abs(u - 0.5) * 2 >= 1 - pr ? 1 : 0.15                    // fills from the edges in
            let barsIn = Int(c.sectionBeats / 4) % 8
            let segment: Float = Int(u * 8) <= barsIn ? 1 : 0.4                          // bar-by-bar countdown
            let tint = lerp(c.col(0), white, pr * 0.7)
            let flash: Float = c.strobeRate > 0 ? (c.strobeOn ? 1 : 0.1) : 0.3 + 0.7 * exp(-c.subPhase * 4)
            let base = tint * lit * segment * (0.2 + 0.3 * pr) * calm
            let fx = tint * flash * (0.3 + 0.7 * pr) * max(lit, 0.3) * calm
            return (base, c.col(2) * snareEdge * (0.5 + pr), fx)

        case .drop:
            if c.sinceSection < 0.35 {
                let k = Float(c.sinceSection / 0.35)
                let blast = lerp(c.strobeAllowed ? white : c.col(1), c.col(0), k)
                return (blast, blast, blast)
            }
            let accent = lerp(c.col(c.barBeat + 2), white, 0.5) * shockRing + c.col(3) * snareEdge + c.col(c.beatIdx) * c.hit * 0.5
            var fx = white * sparkle + crash
            let base: RGB
            if key.variant == 0 {
                base = c.col(c.barBeat) * (0.35 + 0.65 * c.pulse)
                let off = c.phase * 2 - floor(c.phase * 2)
                if c.strobeAllowed, c.strobeRate >= 2, s.level > 0.75, c.phase >= 0.5, off < 0.08 { fx = white }  // off-beat lightning
            } else {   // zones answer each other: on-beat / off-beat
                let on = p.zone % 2 == c.beatIdx % 2
                base = c.col(c.beatIdx + p.zone) * (on ? 0.4 + 0.6 * c.pulse : 0.12)
                if c.strobeOn, !on { fx = white }
            }
            return (base + bassGlow, accent, fx)
        }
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

/// ~1 LED in 10 lights up, re-drawn on each hi-hat.
func spark(_ i: Int, _ seed: UInt64) -> Bool {
    var h = UInt64(i) &* 0x9E37_79B9_7F4A_7C15 ^ seed &* 0xBF58_476D_1CE4_E5B9
    h ^= h >> 31
    return h % 10 == 0
}
