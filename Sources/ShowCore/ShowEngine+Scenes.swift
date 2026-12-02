import Foundation
import simd

extension ShowEngine {
    // MARK: - Scenes

    /// Full-room hit on the first beat of every 4 bars of a drop.
    func phraseHit(_ c: Ctx) -> Float {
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
    func grid(_ c: Ctx, _ p: Pixel, _ shape: GridShape, speed: Double = 1) -> Float {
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
    func mask(_ c: Ctx, _ p: Pixel, step: Int, coverage: Float, salt: UInt64 = 0) -> Float {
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
    func focus(_ c: Ctx, _ p: Pixel, others: Float) -> Float {
        guard c.zoneCount > 1 else { return 1 }
        return p.zone == (c.bar + c.s.trackSeed) % c.zoneCount ? 1 : others
    }

    func shade(_ c0: Ctx, _ p0: Pixel, _ key: SceneKey) -> RGB {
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

    func spectrum(_ c: Ctx, _ p: Pixel) -> RGB {
        let band = min(15, Int(p.u * 16))
        let v = c.s.spectrum[band]
        let col = lerp(c.dom, c.acc, p.isMatrix ? 1 - p.v : p.u)
        if p.isMatrix { return (1 - p.v) <= v ? col : .zero }
        return col * v * v
    }

    /// A comet per strip, staggered, running back and forth: the strips play together, not in sync.
    func comet(_ c: Ctx, _ p: Pixel) -> Float {
        let k = c.mb / 2 + Double(p.zone) * 0.33
        let f = Float(k - floor(k)), fwd = Int(k) % 2 == 0
        let head = fwd ? f : 1 - f
        let behind = fwd ? head - p.h : p.h - head
        return behind >= -0.01 ? exp(-max(0, behind) * 9) : 0
    }

    /// A snake running along the whole cable (strip 1 → 2 → 3, so it zigzags over the ceiling). Returns (light, distance behind the head).
    func snake(_ c: Ctx, _ p: Pixel, beatsPerLap: Double) -> (Float, Float) {
        let pos = p.strips > 1 ? (Float(p.strip) + p.u) / Float(p.strips) : p.u
        var behind = frac(c.mb / beatsPerLap) - pos
        if behind < 0 { behind += 1 }
        return (exp(-behind * 14), behind)
    }

    /// A drop falling down each strip once per `beats`, strips one after another.
    func rain(_ c: Ctx, _ p: Pixel, perBeat: Double) -> Float {
        let head = 1 - frac(c.mb * perBeat + Double(lane(p)) / 3)
        let behind = p.h - head
        return behind >= -0.02 ? exp(-max(0, behind) * 10) : 0
    }

    /// Returns (base/wash, accents, fx) for one pixel. Black is the canvas; white is kept for the strobe.
    func layers(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> (RGB, RGB, RGB) {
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
    func dropEntry(_ c: Ctx, _ p: Pixel) -> RGB {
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
    func equalizer(_ c: Ctx, _ p: Pixel, _ lh: Float, _ ln: Int) -> RGB {
        let v = [c.s.bass, c.s.mid, c.s.high][ln]
        let d = abs(lh - 0.5) * 2
        return d < v ? lerp(c.dom, c.acc, d) * (d > v - 0.15 ? 1 : 0.3) : .zero    // bright tips, dim bodies (a steady wash gets dimmed)
    }

    /// Kick-loop tracks: the light copies the drums, black in between. Kick = main colour,
    /// snare / clap = accent, synth stabs = a flash of the accent on the whole ceiling.
    func follow(_ c: Ctx, _ p: Pixel, _ key: SceneKey) -> (RGB, RGB, RGB) {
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
    func kickMode(_ c: Ctx, _ p: Pixel) -> (RGB, RGB, RGB) {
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
    func solid(_ c: Ctx, _ p: Pixel, _ section: Section) -> (RGB, RGB, RGB) {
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

    func pal(_ c: Ctx, _ i: Int) -> RGB { [c.dom, c.acc, c.alt][(i % 3 + 3) % 3] }
    /// Which of 3 strips (or which third of a lone strip) a pixel is on.
    func lane(_ p: Pixel) -> Int { p.strips > 1 ? min(2, p.strip) : min(2, Int(p.h * 3)) }
    func snakePos(_ p: Pixel) -> Float { p.strips > 1 ? (Float(p.strip) + p.u) / Float(p.strips) : p.u }

}

enum GridShape { case scanner, chase, wave, ripple, mirror, beam }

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
