import AppKit

/// The track playing in Spotify or Music (read locally over AppleScript; macOS asks once for permission),
/// and optionally its genre from Deezer's public API (sends the title and artist to Deezer).
@MainActor
final class NowPlaying {
    struct Track: Equatable { let title: String; let artist: String; var genre = "" }   // genre: Music app only (Spotify has none)
    var onChange: ((Track) -> Void)?
    private var timer: Timer?
    private(set) var current: Track?

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in Task { @MainActor [weak self] in self?.poll() } }
        poll()
    }

    func stop() { timer?.invalidate(); timer = nil; current = nil }

    private func poll() {
        guard let t = Self.read(), t != current else { return }
        current = t
        onChange?(t)
    }

    /// Only asks an app that is already running (asking a closed one would launch it).
    static func read() -> Track? {
        for (id, app) in [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")]
        where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            let genre = app == "Music" ? " & linefeed & (genre of current track)" : ""
            let src = """
            with timeout of 2 seconds
                tell application "\(app)" to if player state is playing then return (name of current track) & linefeed & (artist of current track)\(genre)
            end timeout
            """
            var err: NSDictionary?
            if let r = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue {
                let p = r.components(separatedBy: "\n")
                if p.count >= 2, !p[0].isEmpty { return Track(title: p[0], artist: p[1], genre: p.count > 2 ? p[2] : "") }
            }
        }
        return nil
    }

    /// Deezer album genre, mapped to the analyzer's styles (nil when it says nothing useful, e.g. "Dance").
    static func style(of t: Track) async -> String? {
        var c = URLComponents(string: "https://api.deezer.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: "artist:\"\(t.artist)\" track:\"\(t.title)\""), URLQueryItem(name: "limit", value: "1")]
        func json(_ u: URL?) async -> [String: Any]? {
            guard let u, let (d, _) = try? await URLSession.shared.data(from: u) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        guard let hit = (await json(c.url)?["data"] as? [[String: Any]])?.first,
              let albumID = (hit["album"] as? [String: Any])?["id"] as? Int,
              let album = await json(URL(string: "https://api.deezer.com/album/\(albumID)")),
              let genres = ((album["genres"] as? [String: Any])?["data"] as? [[String: Any]])?.compactMap({ $0["name"] as? String })
        else { return nil }
        return genres.lazy.compactMap(styleFor).first
    }

    static func styleFor(_ genre: String) -> String? {
        let g = genre.lowercased()
        return switch true {
        case g.contains("rock"), g.contains("metal"), g.contains("alternative"), g.contains("folk"): "Rock / Acoustique"
        case g.contains("hard"), g.contains("trance"), g.contains("hardstyle"): "Trance / Hard"
        case g.contains("techno"): "Techno"
        case g.contains("house"), g.contains("garage"), g.contains("disco"), g.contains("funk"): "House"
        case g.contains("dubstep"), g.contains("drum"), g.contains("bass"): "Drum & Bass"
        case g.contains("rap"), g.contains("hip"), g.contains("trap"): "Hip-Hop / Trap"
        case g.contains("jazz"), g.contains("classi"), g.contains("ambient"), g.contains("chill"): "Ambient / Chill"
        case g.contains("pop"), g.contains("variét"), g.contains("chanson"): "Pop / Dance"
        default: nil
        }
    }
}
