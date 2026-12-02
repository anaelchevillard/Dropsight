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
    /// Placed by hand in the room editor: the automatic ceiling layout of its chain leaves it where it is.
    /// Optional so settings saved before it existed still load.
    public var placed: Bool?
    public init() {}

    /// Cuts one LED chain into `count` strips of equal length (leftover LEDs go to the last one).
    public func split(into count: Int) -> [Zone] {
        let n = max(1, min(count, ledCount))
        let per = ledCount / n
        let strips = (0..<n).map { i -> Zone in
            var z = self
            z.id = i == 0 ? id : UUID()
            z.name = "Bande \(i + 1)"
            z.placed = nil          // cut again: laid out again
            z.ledCount = i == n - 1 ? ledCount - per * (n - 1) : per
            z.matrixWidth = 0
            return z
        }
        return Zone.chain(strips)
    }

    /// Lays out the strips of one LED chain, in data order: consecutive LEDs, parallel on the ceiling,
    /// wired in S (strip 1 goes one way, strip 2 comes back, ...).
    /// shortcut: always serpentine, add a toggle if someone wires every strip the same way.
    public static func chain(_ strips: [Zone]) -> [Zone] {
        var next = strips.first?.offset ?? 0
        return strips.enumerated().map { i, s in
            var z = s
            z.offset = next
            next += z.ledCount
            guard z.placed != true else { return z }
            let y = (Float(i) + 0.5) / Float(strips.count)
            let a = SIMD3<Float>(0.1, y, 0.95), b = SIMD3<Float>(0.9, y, 0.95)
            (z.start, z.end) = i % 2 == 0 ? (a, b) : (b, a)
            return z
        }
    }
}

/// Ready-made room layouts for the placement editor. Zones are placed in list order (a WLED chain stays in cable
/// order, so a strip running round the room flows from one wall to the next).
public enum RoomPreset: String, CaseIterable, Codable {
    case ceiling, perimeter, floor, wall, corners

    public func apply(to zones: [Zone]) -> [Zone] {
        let n = zones.count
        return zones.enumerated().map { i, z0 in
            var z = z0
            let f = Float(i), k = Float(max(1, n))
            switch self {
            case .ceiling:      // parallel strips across the ceiling, wired in S
                let y = (f + 0.5) / k
                let a = SIMD3<Float>(0.1, y, 0.97), b = SIMD3<Float>(0.9, y, 0.97)
                (z.start, z.end) = i % 2 == 0 ? (a, b) : (b, a)
            case .perimeter, .floor:   // one after the other round the walls, high up or along the floor
                let h: Float = self == .floor ? 0.03 : 0.92
                (z.start, z.end) = (Self.around(f / k, h), Self.around((f + 1) / k, h))
            case .wall:         // behind a screen / desk: horizontal strips on the front wall, one above the other
                let h = n == 1 ? 0.5 : 0.25 + 0.55 * f / (k - 1)
                (z.start, z.end) = (SIMD3(0.15, 0.02, h), SIMD3(0.85, 0.02, h))
            case .corners:      // vertical strips, floor to ceiling, in the corners then along the walls
                let corners: [SIMD2<Float>] = [.init(0.03, 0.03), .init(0.97, 0.03), .init(0.97, 0.97), .init(0.03, 0.97)]
                let c = i < 4 ? corners[i] : { let p = Self.around((f - 4 + 0.5) / max(1, k - 4), 0); return SIMD2(p.x, p.y) }()
                (z.start, z.end) = (SIMD3(c.x, c.y, 0.03), SIMD3(c.x, c.y, 0.97))
            }
            z.placed = true
            return z
        }
    }

    /// Point at `t` (0…1) of the way round the room's walls, clockwise from the front-left corner, at height `h`.
    static func around(_ t: Float, _ h: Float) -> SIMD3<Float> {
        let d = (t - Foundation.floor(t)) * 4, side = min(3, Int(d)), u = d - Float(side)
        let lo: Float = 0.03, hi: Float = 0.97, a = lo + (hi - lo) * u
        let p: SIMD2<Float> = switch side {
        case 0: .init(a, lo)
        case 1: .init(hi, a)
        case 2: .init(lo + hi - a, hi)
        default: .init(lo, lo + hi - a)
        }
        return SIMD3(p.x, p.y, h)
    }
}

/// Strip editing on the zone list: several zones on one WLED DATA cable form a "chain".
public extension Array where Element == Zone {
    /// Zones sharing this zone's WLED, in data order.
    func chain(of id: UUID) -> [Zone] {
        guard let z = first(where: { $0.id == id }), z.kind == .wled, !z.host.isEmpty else { return filter { $0.id == id } }
        return filter { $0.kind == .wled && $0.host == z.host }.sorted { $0.offset < $1.offset }
    }

    /// Replaces the chain of `id` by `strips`, laid out again, at the place of its first zone.
    func replacingChain(of id: UUID, with strips: [Zone]) -> [Zone] {
        let old = Set(chain(of: id).map(\.id))
        let at = firstIndex { old.contains($0.id) } ?? count
        var z = filter { !old.contains($0.id) }
        z.insert(contentsOf: Zone.chain(strips), at: Swift.min(at, z.count))
        return z
    }

    func settingStripCount(_ n: Int, of id: UUID) -> [Zone] {
        let c = chain(of: id)
        guard var first = c.first, n != c.count else { return self }
        first.ledCount = c.reduce(0) { $0 + $1.ledCount }
        return replacingChain(of: id, with: first.split(into: n))
    }

    /// Changes one strip's length; the next strip gives or takes the LEDs so the chain keeps its total.
    func settingLEDs(_ n: Int, of id: UUID) -> [Zone] {
        var c = chain(of: id)
        guard let i = c.firstIndex(where: { $0.id == id }) else { return self }
        let delta = n - c[i].ledCount
        if i + 1 < c.count {
            guard c[i + 1].ledCount - delta >= 1 else { return self }
            c[i + 1].ledCount -= delta
        }
        c[i].ledCount = Swift.max(1, n)
        return replacingChain(of: id, with: c)
    }
}

public struct EngineSettings {
    public var brightness: Float = 0.8
    public var gamma: Float = 2.2
    public var profile: Profile = .club
    public var blackoutBeforeDrop = true
    /// 0 = lit room, 1 = club in the dark: share of LEDs lit and the room light budget.
    public var darkness: Float = 0.7
    /// Desk strobe fader: 0 = never strobe, 0.5 = normal, 1 = twice as fast.
    public var strobe: Float = 0.5
    /// Looks the user skipped ("mood#index"): never picked again.
    public var dislikedLooks: Set<String> = []
    public var customPalette: [RGB]?
    public var artworkPalette: [RGB]?
    /// Night theme: a few colours kept over several tracks (off = a new colour trio per track).
    public var setTheme = true
    public init() {}
}

/// How a look's colours go together: one colour, two or three, close on the colour wheel or facing each other.
public enum Harmony: String, CaseIterable, Sendable {
    case mono = "Monotone", duoClose = "Duo proche", duoContrast = "Duo contraste"
    case trioClose = "Trio proche", trioContrast = "Trio contraste"

    /// The look rebuilt around its main colour (main, accent, third).
    public func apply(_ dom: RGB) -> (RGB, RGB, RGB) {
        switch self {
        case .mono: (dom, shiftHue(dom, 0, sat: 0.55), dom)          // the accent: a paler tone of the same colour
        case .duoClose: (dom, shiftHue(dom, 40), dom)
        case .duoContrast: (dom, shiftHue(dom, 180), dom)
        case .trioClose: (dom, shiftHue(dom, 35), shiftHue(dom, -35))
        case .trioContrast: (dom, shiftHue(dom, 120), shiftHue(dom, -120))
        }
    }

    /// The show on its own: one colour while it builds or breathes, close colours in a verse, contrast when it hits.
    public static func auto(_ s: Section) -> Harmony {
        switch s {
        case .silence: .duoClose
        case .intro, .breakdown, .buildup: .mono
        case .verse: .trioClose
        case .chorus: .duoContrast
        case .drop: .trioContrast
        }
    }
}

/// Live-desk overrides.
public struct ManualState {
    public var blackout = false
    public var strobeHold = false
    public var freeze = false
    public var paletteShift = 0
    public var lockLook = false       // keep the current colours across track changes
    public var dropAt: Double?        // analyzer time of a manual drop
    public var section: Section?      // moment forced by hand (nil = follow the music)
    public var scene: Int?            // scene forced by hand, index in `ShowEngine.sceneNames(section)`
    public var look: Int?             // colour trio forced by hand, index in `ShowEngine.looks`
    public var colorStrobe = false    // the held strobe flashes the look's colours instead of cold white
    public var quantize = true        // moment, scene and colours picked by hand land on the next bar
    public var harmony: Harmony?      // colour harmony forced by hand (nil = the show picks one per moment)
    public var flashAt: Double?       // analyzer time of a hand flash (one hit of the whole ceiling)
    public var megaAt: Double?        // analyzer time of a hand mega drop (with `dropAt`: it is a drop too)
    public var speed = 1.0            // movement speed of the scenes: 0.5 half time, 2 double time
    public init() {}
}

/// Per-frame values for DMX fixtures that are not plain colors.
public struct FrameInfo {
    public var strobe = false
    public var fog = false
    public var pan: Float = 0.5
    public var tilt: Float = 0.5
    public var intensity: Float = 1
    public var scene = ""     // animation playing (debug / tests)
    public var look = ""      // colour look / night theme name
    public var harmony = ""   // Harmony playing ("" = the look's own colours)
    public init() {}
}
