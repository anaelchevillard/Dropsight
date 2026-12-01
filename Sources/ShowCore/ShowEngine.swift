import Foundation

public typealias RGB = SIMD3<Float>

/// Turns a `MusicState` into one frame of LED colors, concert-style:
/// breathing ambiences on breaks, beat-synced chases on choruses, accelerating strobe
/// during build-ups, white blast + shockwaves + off-beat lightning on drops.
public final class ShowEngine {
    public var ledCount: Int { didSet { buf = .init(repeating: .zero, count: ledCount) } }
    public var brightness: Float = 0.8
    public var strobe = true          // off = flashes become smooth pulses (photosensitivity)
    private var buf: [RGB]

    public init(ledCount: Int) {
        self.ledCount = ledCount
        buf = .init(repeating: .zero, count: ledCount)
    }

    static let palettes: [Mood: [RGB]] = [
        .euphoric: [hex(0xFF0080), hex(0xFF6A00), hex(0xFFD000), hex(0x00E5FF)],
        .intense: [hex(0xFF0010), hex(0x7A00FF), hex(0xFF3D00), hex(0x2040FF)],
        .chill: [hex(0x00C9A7), hex(0x00A8FF), hex(0xFF7EB3), hex(0x9D7CFF)],
        .melancholic: [hex(0x1030FF), hex(0x5A00C8), hex(0x00B4FF), hex(0xB000FF)],
    ]

    /// `t` is in analyzer time (already shifted by any latency compensation). Returns RGB bytes.
    public func render(_ s: MusicState, at t: Double) -> [UInt8] {
        let n = ledCount
        guard n > 0 else { return [] }
        let pal = Self.palettes[s.mood]!
        let white = RGB(1, 1, 1)

        let period = s.bpm > 0 ? s.period : 0.5
        let beats = max(0, (t - s.beatTime) / period)
        let phase = Float(beats - floor(beats))
        let beatIdx = s.beatCount + Int(beats)
        let barBeat = ((beatIdx - s.downbeat) % 4 + 4) % 4
        let barPhase = (Float(barBeat) + phase) / 4
        let phrase = max(0, beatIdx - s.downbeat) / 32          // palette rotates every 8 bars
        func col(_ i: Int) -> RGB { pal[((i + phrase) % pal.count + pal.count) % pal.count] }
        func grad(_ x: Float) -> RGB {
            let y = (x - floor(x)) * Float(pal.count), i = Int(y)
            return lerp(col(i), col(i + 1), y - Float(i))
        }

        let pulse = Float(exp(-Double(phase) * period / 0.12))  // decays after each beat
        let kick = s.kickStrength * Float(exp(-(t - s.lastKick) / 0.15))
        let hat = Float(exp(-(t - s.lastHat) / 0.06))
        let shock = Float(t - s.lastKick) * 1.8                   // shockwave radius (0 center, 1 edges)
        let sinceSection = t - s.sectionStart
        let sectionBeats = Float(beatIdx - s.sectionStartBeat) + phase
        let seed = UInt64(max(0, s.lastHat * 1000))

        var decay: Float = 0.8
        var frame = [RGB](repeating: .zero, count: n)
        for i in 0..<n {
            let x = n > 1 ? Float(i) / Float(n - 1) : 0.5
            let dc = abs(x - 0.5) * 2                              // distance from center
            let sparkle = spark(i, seed) ? white * hat * s.high * 0.7 : .zero
            var c = RGB.zero

            switch s.section {
            case .silence:
                c = grad(x + Float(t) * 0.02) * 0.04
                decay = 0.97

            case .intro, .breakdown:
                let breath = 0.5 - 0.5 * cos(2 * .pi * barPhase)
                c = grad(x * 0.7 + Float(t) * 0.04) * (0.12 + 0.3 * s.level * breath)
                c += col(2) * max(0, 1 - dc / (0.2 + 0.6 * s.mid)) * 0.4 * s.mid
                decay = 0.9

            case .verse:
                c = grad(x * 1.5 - barPhase) * (0.25 + 0.35 * s.level + 0.4 * kick) + sparkle

            case .chorus:
                c = col(Int(x * 8) + beatIdx) * (0.45 + 0.55 * pulse)
                let r = abs(dc - shock)
                if r < 0.08 { c += col(beatIdx + 1) * (1 - r / 0.08) * kick }
                c += sparkle
                decay = 0.75

            case .buildup:
                let p = min(1, sectionBeats / 16)
                let rate: Double = p < 0.4 ? 1 : p < 0.75 ? 2 : 4      // 1/4 -> 1/8 -> 1/16 notes
                let sub = Float((beats * rate).truncatingRemainder(dividingBy: 1))
                let lit: Float = dc >= 1 - p ? 1 : 0.2                 // fills from the edges to the center
                let flash: Float = strobe ? (sub < 0.3 ? 1 : 0.1) : 0.3 + 0.7 * exp(-sub * 4)
                c = lerp(col(0), white, p * 0.7) * lit * (0.15 + 0.85 * flash * (0.3 + 0.7 * p))
                decay = 0.5

            case .drop:
                if sinceSection < 0.35 {
                    let k = Float(sinceSection / 0.35)
                    c = lerp(strobe ? white : col(1), col(0), k)       // blast
                } else {
                    c = col(barBeat) * (0.35 + 0.65 * pulse)
                    let r = abs(dc - shock)
                    if r < 0.1 { c += lerp(col(barBeat + 2), white, 0.5) * (1 - r / 0.1) * kick }
                    let sub = phase * 2 - floor(phase * 2)
                    if strobe, s.level > 0.75, phase >= 0.5, sub < 0.08 { c = white }  // off-beat lightning
                    c += sparkle
                }
                decay = 0.6
            }
            frame[i] = c
        }

        var out = [UInt8](repeating: 0, count: n * 3)
        for i in 0..<n {
            buf[i] = pointwiseMax(frame[i], buf[i] * decay)
            let v = pointwiseMin(pointwiseMax(buf[i] * brightness, .zero), white) * 255
            out[3 * i] = UInt8(v.x); out[3 * i + 1] = UInt8(v.y); out[3 * i + 2] = UInt8(v.z)
        }
        return out
    }
}

func hex(_ v: UInt32) -> RGB {
    RGB(Float((v >> 16) & 0xFF), Float((v >> 8) & 0xFF), Float(v & 0xFF)) / 255
}

func lerp(_ a: RGB, _ b: RGB, _ k: Float) -> RGB { a + (b - a) * k }

/// ~1 LED in 10 lights up, re-drawn on each hi-hat.
func spark(_ i: Int, _ seed: UInt64) -> Bool {
    var h = UInt64(i) &* 0x9E37_79B9_7F4A_7C15 ^ seed &* 0xBF58_476D_1CE4_E5B9
    h ^= h >> 31
    return h % 10 == 0
}
