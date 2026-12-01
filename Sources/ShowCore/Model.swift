import Foundation

public typealias RGB = SIMD3<Float>

public enum OutputKind: String, Codable, CaseIterable, Identifiable {
    case wled = "WLED (DDP)", artnet = "Art-Net (DMX)", sacn = "sACN / E1.31 (DMX)"
    public var id: String { rawValue }
}

/// What a zone does in the show, like fixture groups on a lighting desk.
public enum ZoneRole: String, Codable, CaseIterable, Identifiable {
    case all = "Tout", wash = "Ambiance (wash)", accent = "Accents (beats)", fx = "Strobe / FX", spectrum = "Spectre"
    public var id: String { rawValue }
}

public enum Profile: String, Codable, CaseIterable, Identifiable {
    case soft = "Doux", club = "Club", festival = "Festival", safe = "Sécurité photosensible"
    public var id: String { rawValue }
}

/// One LED strip / matrix / WLED segment, or a group of DMX fixtures, placed in the room.
/// Room coordinates are normalized: x = width, y = depth, z = height, each 0...1.
public struct Zone: Codable, Identifiable, Hashable {
    public var id = UUID()
    public var name = "Zone"
    public var enabled = true
    public var kind: OutputKind = .wled
    public var host = ""
    public var ledCount = 60          // LEDs, or DMX fixtures
    public var offset = 0             // first LED on the WLED (to split one controller into zones)
    public var rgbw = false
    public var matrixWidth = 0        // > 0 = 2D matrix, rows = ledCount / matrixWidth
    public var role: ZoneRole = .all
    public var start = SIMD3<Float>(0.1, 0.5, 0.5)
    public var end = SIMD3<Float>(0.9, 0.5, 0.5)
    public var universe = 0
    public var startChannel = 1
    /// DMX channels per fixture: R G B W, D dimmer, S strobe, P pan, T tilt, F fog, - unused.
    public var layout = "RGB"
    public init() {}

    /// Cuts one LED chain into `count` vertical strips side by side, data flowing from the first LED.
    /// `serpentine`: strips alternate up/down (wired in S). Leftover LEDs go to the last strip.
    public func split(into count: Int, firstUp: Bool = true, serpentine: Bool = true) -> [Zone] {
        let n = max(1, min(count, ledCount))
        let per = ledCount / n
        return (0..<n).map { i in
            var z = self
            z.id = UUID()
            z.name = "\(name) · bande \(i + 1)"
            z.offset = offset + i * per
            z.ledCount = i == n - 1 ? ledCount - per * (n - 1) : per
            z.matrixWidth = 0
            let x = start.x + (end.x - start.x) * (Float(i) + 0.5) / Float(n)
            let up = serpentine && i % 2 == 1 ? !firstUp : firstUp
            let bottom = SIMD3<Float>(x, start.y, 0.05), top = SIMD3<Float>(x, start.y, 0.95)
            (z.start, z.end) = up ? (bottom, top) : (top, bottom)
            return z
        }
    }
}

public struct EngineSettings {
    public var brightness: Float = 0.8
    public var gamma: Float = 2.2
    public var profile: Profile = .club
    public var blackoutBeforeDrop = true
    /// 0 = lit room, 1 = club in the dark: share of LEDs lit and the room light budget.
    public var darkness: Float = 0.7
    public var customPalette: [RGB]?
    public var artworkPalette: [RGB]?
    public init() {}
}

/// Live-desk overrides.
public struct ManualState {
    public var blackout = false
    public var strobeHold = false
    public var freeze = false
    public var paletteShift = 0
    public var dropAt: Double?        // analyzer time of a manual drop
    public init() {}
}

/// Per-frame values for DMX fixtures that are not plain colors.
public struct FrameInfo {
    public var strobe = false
    public var fog = false
    public var pan: Float = 0.5
    public var tilt: Float = 0.5
    public var intensity: Float = 1
    public init() {}
}
