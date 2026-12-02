import Foundation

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
