import Foundation
import ShowCore

/// What the control page reads and sends. The page holds no logic: every decision stays in the app.
@MainActor
extension ShowController {
    static let moments: [ShowCore.Section] = [.intro, .verse, .chorus, .buildup, .drop, .breakdown]

    #if os(macOS)
    static let sources = [["id": "", "name": "Tout le son du Mac"], ["id": "file", "name": "Un fichier audio"]]
    #else
    static let sources = [["id": "", "name": "Tout le son de la machine"]]
    #endif

    func web(_ method: String, _ path: String, _ body: Data) -> (Int, Data) {
        switch (method, path) {
        case ("GET", "/api/state"): return (200, json(webState()))
        case ("GET", "/api/layout"): return (200, json(webLayout()))
        case ("GET", "/api/config"): return (200, json(webConfig()))
        case ("GET", "/api/history"): return (200, json(webHistory()))
        case ("POST", "/api/cmd"):
            guard let cmd = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return (400, Data()) }
            webCommand(cmd)
            return (200, json(webState()))
        default: return (404, Data())
        }
    }

    /// LED positions (top view, 0…1) for the preview, every `step`-th LED like the colours in the state.
    private var previewStep: Int { max(1, layout.positions.count / 900) }

    private func webLayout() -> [String: Any] {
        let p = layout.positions, step = previewStep
        return [
            "points": stride(from: 0, to: p.count, by: step).map { [Double(p[$0].x), Double(p[$0].y), Double(p[$0].z)] },
            "looks": ShowEngine.looks.map { [hex($0.0), hex($0.1), hex($0.2)] },
            "moments": Self.moments.map(\.rawValue),
            "ambiances": Ambiance.allCases.map(\.rawValue),
            "harmonies": Harmony.allCases.map(\.rawValue),
        ]
    }

    private func webState() -> [String: Any] {
        let m = music, shown = manualSection ?? m.section
        let step = previewStep
        var colorHex = ""
        if colors.count == layout.positions.count {
            colorHex.reserveCapacity(colors.count / step * 6)
            for i in stride(from: 0, to: colors.count, by: step) { colorHex += hex(colors[i]) }
        }
        let scenes = ShowEngine.sceneNames(shown)
        return [
            "running": running, "status": status, "layoutID": zones.hashValue,
            "moment": shown.rawValue, "music": m.section.rawValue, "forced": manualSection != nil,
            "detail": webDetail, "cues": webCues, "bpm": m.bpm.rounded(), "tempo": m.tempoSource, "beat": m.bpm > 0 ? m.beatInBar : -1,
            "colors": colorHex,
            "brightness": brightness, "darkness": darkness, "strobe": strobeAmount, "speed": speed, "quantize": quantize,
            "ambiance": ambiance?.rawValue ?? "",
            "blackout": blackout, "strobeHold": strobeHold, "freeze": freeze, "keepLook": keepLook,
            "manualMoment": manualSection?.rawValue ?? NSNull(), "manualScene": manualScene ?? NSNull(),
            "scenes": scenes, "playingScene": ShowEngine.sceneIndex(shown, playing: playingScene) ?? NSNull(),
            "manualLook": manualLook ?? NSNull(),
            "manualHarmony": manualHarmony?.rawValue ?? NSNull(), "playingHarmony": playingHarmony,
            "playingLook": playingLook.hasPrefix("look#") ? Int(playingLook.dropFirst(5)) ?? -1 : -1,
            "lookName": playingLook.hasPrefix("look#") ? "" : playingLook,
            "manual": manualActive,
            "memories": memories.map { m -> Any in m.map { ["name": $0.name, "moment": $0.section?.rawValue ?? ""] } ?? NSNull() },
            "source": source, "heard": heardTrack,
            "sources": Self.sources + apps.map { ["id": $0.id, "name": $0.playing ? "♪ \($0.name)" : $0.name] },
            "track": track.map { $0.title } ?? "", "loading": loading ?? NSNull(),
        ]
    }

    private var webDetail: String {
        let m = music
        guard running else { return "" }
        if manualSection != nil { return tr("choisi à la main · la musique : %@", tr(m.section.rawValue)) }
        if !nowPlaying.isEmpty { return nowPlaying }
        return m.style
    }

    /// What the analysis is seeing right now, as the old native window showed it: drop countdown (live guess, or
    /// known from the analysed file), track number, a new track being mixed in, a fake drop just heard.
    private var webCues: [String: String] {
        let m = music
        guard running else { return [:] }
        var c = ["track": tr("Morceau %@", m.trackID + 1)]
        if m.section == .buildup, m.dropETA.isFinite {
            let n = Int(m.dropETA.rounded())
            c["drop"] = m.dropKnown ? tr("Drop dans %@ temps (morceau connu)", n) : tr("Drop dans ~%@ temps", n)
        }
        if m.transition > 0.3 { c["transition"] = tr("Transition %@ %", Int(m.transition * 100)) }
        if m.time - m.lastFakeDrop < 8 { c["fake"] = tr("Faux drop") }
        return c
    }

    private func webCommand(_ c: [String: Any]) {
        let name = c["name"] as? String ?? "", value = c["value"]
        switch c["a"] as? String {
        case "action": if let a = ShowAction(rawValue: name) { perform(a) }
        case "hold": if let a = ShowAction(rawValue: name) { hold(a, c["on"] as? Bool ?? false) }
        case "run": Task { await toggle() }
        case "file": chooseFile()
        case "demo": loadDemo()
        case "memory":
            guard let i = c["i"] as? Int, memories.indices.contains(i) else { return }
            if c["clear"] as? Bool == true { memories[i] = nil } else if memories[i] == nil { store(memory: i) } else { recall(memory: i) }
        case "set":
            let d = value as? Double
            switch name {
            case "brightness": if let d { fader(.intensity).wrappedValue = d }
            case "darkness": if let d { darkness = min(1, max(0, d)) }
            case "strobe": if let d { strobeAmount = min(1, max(0, d)) }
            case "speed": if let d, [0.5, 1, 2].contains(d) { speed = d }
            case "quantize": quantize = value as? Bool ?? quantize
            case "moment": manualSection = (value as? String).flatMap(ShowCore.Section.init(rawValue:))
            case "scene": manualScene = (value as? Int).flatMap { ShowEngine.sceneNames(manualSection ?? music.section).indices.contains($0) ? $0 : nil }
            case "look": manualLook = (value as? Int).flatMap { ShowEngine.looks.indices.contains($0) || $0 == ShowEngine.rainbow || $0 == ShowEngine.white ? $0 : nil }
            case "harmony": manualHarmony = (value as? String).flatMap(Harmony.init(rawValue:))
            case "ambiance": if let a = (value as? String).flatMap(Ambiance.init(rawValue:)) { setAmbiance(a) }
            case "source": if let s = value as? String, s.isEmpty || s == "file" || apps.contains(where: { $0.id == s }) { source = s }
            default: setSetting(name, value)
            }
        default: webSetup(c)
        }
    }

    func json(_ v: Any) -> Data { (try? JSONSerialization.data(withJSONObject: v)) ?? Data("{}".utf8) }
}

private func hex(_ c: RGB) -> String {
    func b(_ v: Float) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
    return String(format: "%02x%02x%02x", b(c.x), b(c.y), b(c.z))
}
