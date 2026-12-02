import Foundation
import ShowCore
#if os(macOS)
import AppKit
#endif

/// What the page's other tabs read and send: room, devices, analysis, settings. Read about once a second while one
/// of those tabs is open (the live state is polled separately, fast).
@MainActor
extension ShowController {
    func webConfig() -> [String: Any] {
        [
            "zones": zones.map(zoneJSON),
            "found": discovery.found.map { f in
                ["name": f.name, "host": f.host, "leds": f.ledCount, "rgbw": f.rgbw, "added": zones.contains { $0.host == f.host }] as [String: Any]
            },
            "searching": discovery.searching,
            "setups": setups.keys.sorted(),
            "roles": ZoneRole.allCases.map(\.rawValue), "kinds": OutputKind.allCases.map(\.rawValue),
            "presets": RoomPreset.allCases.map(\.rawValue),
            "room": roomSize.split(separator: ",").compactMap { Double($0) },
            "profiles": Profile.allCases.map(\.rawValue),
            "settings": [
                "profile": profile.rawValue, "gamma": gamma, "blackoutBeforeDrop": blackoutBeforeDrop, "nightTheme": nightTheme,
                "turnOffOnStop": turnOffOnStop, "recognizeTrack": recognizeTrack, "trackGenreOnline": trackGenreOnline,
                "latencyMs": latencyMs, "abletonLink": abletonLink, "hotkeysEnabled": hotkeysEnabled, "midiEnabled": midiEnabled,
                "oscEnabled": oscEnabled, "oscPort": oscPort, "webRemote": webRemote, "useArtwork": useArtwork,
                "useCustomPalette": useCustomPalette, "customPalette": customPaletteHex, "launchAtLogin": launchAtLogin,
                "recordSessions": recordSessions, "audioSync": audioSync, "language": language, "dropBias": dropBias, "calibrating": calibrating,
            ] as [String: Any],
            "actions": ShowAction.allCases.map { a in
                ["id": a.rawValue, "label": a.label, "key": a.key,
                 "midi": midiMap.first { $0.value == a }.map { $0.key >= 128 ? "CC \($0.key - 128)" : "Note \($0.key)" } ?? "",
                 "learning": midiLearn == a] as [String: Any]
            },
            "faders": Fader.allCases.map { f in
                ["id": f.rawValue, "cc": ccMap.first { $0.value == f }.map { "CC \($0.key)" } ?? "", "learning": faderLearn == f] as [String: Any]
            },
            "library": [
                "folder": libraryFolder,
                "scan": libraryScan.map { ["done": $0.done, "total": $0.total, "name": $0.name] } ?? NSNull(),
                "tracks": libraryTracks.map { [$0.name, $0.bpm.rounded(), $0.drops] as [Any] },
            ] as [String: Any],
            "phoneURL": "http://\(ProcessInfo.processInfo.hostName):\(WebServer.port)/?k=\(webKey)",
        ]
    }

    private func zoneJSON(_ z: Zone) -> [String: Any] {
        let chain = self.chain(of: z.id)
        return [
            "id": z.id.uuidString, "name": z.name, "enabled": z.enabled, "kind": z.kind.rawValue, "host": z.host,
            "leds": z.ledCount, "offset": z.offset, "rgbw": z.rgbw, "matrix": z.matrixWidth, "role": z.role.rawValue,
            "start": [z.start.x, z.start.y, z.start.z].map(Double.init), "end": [z.end.x, z.end.y, z.end.z].map(Double.init),
            "universe": z.universe, "channel": z.startChannel, "layout": z.layout,
            "chain": chain.map(\.id.uuidString), "status": deviceStatus[z.id] ?? "",
        ]
    }

    /// Last ~2 minutes of analysis for the chart: seconds ago, energy, BPM, moment.
    func webHistory() -> [[Any]] {
        guard let now = history.last?.t else { return [] }
        let step = max(1, history.count / 600)
        return stride(from: 0, to: history.count, by: step).map { i in
            let p = history[i]
            return [((p.t - now) * 10).rounded() / 10, Double(p.level), p.bpm.rounded(), p.section.rawValue]
        }
    }

    /// Room, devices and app commands of the page.
    func webSetup(_ c: [String: Any]) {
        let id = (c["id"] as? String).flatMap(UUID.init(uuidString:))
        switch c["a"] as? String {
        case "zone":
            guard let id, let i = zones.firstIndex(where: { $0.id == id }), let patch = c["patch"] as? [String: Any] else { return }
            var z = zones[i]
            for (k, v) in patch {
                switch k {
                case "name": if let s = v as? String { z.name = String(s.prefix(60)) }
                case "enabled": if let b = v as? Bool { z.enabled = b }
                case "role": if let r = (v as? String).flatMap(ZoneRole.init(rawValue:)) { z.role = r }
                case "kind": if let r = (v as? String).flatMap(OutputKind.init(rawValue:)) { z.kind = r }
                case "host": if let s = v as? String { z.host = s.trimmingCharacters(in: .whitespaces) }
                case "rgbw": if let b = v as? Bool { z.rgbw = b }
                case "matrix": if let n = v as? Int { z.matrixWidth = min(256, max(0, n)) }
                case "leds": if let n = v as? Int, z.kind != .wled { z.ledCount = min(170, max(1, n)) }   // DMX fixtures
                case "universe": if let n = v as? Int { z.universe = min(32767, max(0, n)) }
                case "channel": if let n = v as? Int { z.startChannel = min(512, max(1, n)) }
                case "layout": if let s = v as? String { z.layout = String(s.uppercased().filter { "RGBWDSPTF-".contains($0) }.prefix(16)) }
                case "start", "end":
                    guard let a = v as? [Double], a.count == 3 else { continue }
                    let p = SIMD3<Float>(a.map { Float(min(1, max(0, $0))) })
                    if k == "start" { z.start = p } else { z.end = p }
                    z.placed = true
                default: break
                }
            }
            zones[i] = z
        case "addFound": if let host = c["host"] as? String, let f = discovery.found.first(where: { $0.host == host }) { add(f) }
        case "addZone": if let k = (c["kind"] as? String).flatMap(OutputKind.init(rawValue:)) { addZone(k) }
        case "removeZone": if let id { zones.removeAll { $0.id == id } }
        case "strips": if let id, let n = c["n"] as? Int { setStripCount(min(12, max(1, n)), of: id) }
        case "leds": if let id, let n = c["n"] as? Int { setLEDs(min(4000, max(1, n)), of: id) }
        case "identify": identify(id)
        case "check": Task { await checkDevices() }
        case "preset": if let p = (c["name"] as? String).flatMap(RoomPreset.init(rawValue:)) { zones = p.apply(to: zones) }
        case "room":
            if let a = c["size"] as? [Double], a.count == 3, a.allSatisfy({ $0 >= 0.5 && $0 <= 100 }) {
                roomSize = a.map { String(format: "%.1f", $0) }.joined(separator: ",")
            }
        case "setup":
            let name = String((c["name"] as? String ?? "").prefix(40))
            switch c["op"] as? String {
            case "save": saveSetup(name)
            case "load": loadSetup(name)
            case "delete": setups[name] = nil
            default: break
            }
        case "learn":
            if let a = (c["action"] as? String).flatMap(ShowAction.init(rawValue:)) { midiLearn = midiLearn == a ? nil : a }
            if let f = (c["fader"] as? String).flatMap(Fader.init(rawValue:)) { faderLearn = faderLearn == f ? nil : f }
        case "calibrate": Task { await calibrate() }
        case "resetDropBias": resetDropBias()
        #if os(macOS)
        case "openLog": NSWorkspace.shared.activateFileViewerSelecting([Self.logURL])
        case "openSessions":
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Dropsight/Sessions", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        #endif
        case "onboarding": showOnboarding = true
        case "libraryChoose": chooseLibrary()
        case "libraryScan": scanLibrary()
        case "libraryForget": libraryFolder = ""; scanLibrary()
        default: break
        }
    }

    /// Settings of the page's Réglages tab (`set` command), each checked like the native controls did.
    func setSetting(_ name: String, _ v: Any?) {
        let b = v as? Bool, d = v as? Double
        switch name {
        case "profile": if let p = (v as? String).flatMap(Profile.init(rawValue:)) { profile = p }
        case "gamma": if let d { gamma = min(3, max(1, d)) }
        case "latencyMs": if let d { latencyMs = min(400, max(-400, d.rounded())) }
        case "oscPort": if let d, (1024...65535).contains(d) { oscPort = Int(d) }
        case "customPalette":
            if let s = v as? String {
                let hex = s.split(separator: ",").filter { $0.count == 6 && UInt32($0, radix: 16) != nil }.prefix(6)
                if hex.count >= 2 { customPaletteHex = hex.joined(separator: ",").uppercased() }
            }
        case "launchAtLogin": if let b { setLaunchAtLogin(b) }
        case "blackoutBeforeDrop": if let b { blackoutBeforeDrop = b }
        case "nightTheme": if let b { nightTheme = b }
        case "turnOffOnStop": if let b { turnOffOnStop = b }
        case "recognizeTrack": if let b { recognizeTrack = b }
        case "trackGenreOnline": if let b { trackGenreOnline = b }
        case "abletonLink": if let b { abletonLink = b }
        case "hotkeysEnabled": if let b { hotkeysEnabled = b }
        case "midiEnabled": if let b { midiEnabled = b }
        case "oscEnabled": if let b { oscEnabled = b }
        case "webRemote": if let b { webRemote = b }
        case "useArtwork": if let b { useArtwork = b }
        case "useCustomPalette": if let b { useCustomPalette = b }
        case "recordSessions": if let b { recordSessions = b }
        case "audioSync": if let b { audioSync = b }
        case "language":
            guard let s = v as? String, s.isEmpty || L10n.codes.contains(s) else { return }
            language = s
            objectWillChange.send()     // menus re-read their texts
            // macOS's own menus and dialogs follow at the next launch
            if s.isEmpty { UserDefaults.standard.removeObject(forKey: "AppleLanguages") } else { UserDefaults.standard.set([s], forKey: "AppleLanguages") }
        default: break
        }
    }
}
