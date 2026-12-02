import AppKit
import CryptoKit
import ShowCore

/// DJ library: every track of a folder analysed once (sections, drops, fingerprint), kept in a cache, so the show
/// knows the drop in advance when it hears one of them, whatever plays it (rekordbox, Serato, a USB stick on CDJs).
@MainActor
extension ShowController {
    nonisolated static let libraryCache = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("wLED Music Show/Library", isDirectory: true)
    nonisolated static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "mp4"]

    func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = tr("Choisis le dossier racine de tes morceaux")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.libraryFolder = url.path; self?.scanLibrary() }
        }
    }

    /// Reads the cache and analyses new or changed files, one at a time in the background.
    func scanLibrary() {
        scanTask?.cancel()
        libraryScan = nil
        guard !libraryFolder.isEmpty else { libraryTracks = []; pipeline.setLibrary(nil); return }
        let folder = URL(fileURLWithPath: libraryFolder), p = pipeline
        scanTask = Task.detached(priority: .utility) { [self] in   // the controller lives as long as the app
            try? FileManager.default.createDirectory(at: Self.libraryCache, withIntermediateDirectories: true)
            let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?
                .compactMap { $0 as? URL } ?? []).filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.path < $1.path }
            var tracks: [LibraryTrack] = [], fresh = 0
            func publish() async {
                let idx = LibraryIndex(tracks)
                p.setLibrary(idx)
                let rows = tracks.map { t in (t.name, t.bpm, t.sections.filter { $0.section == .drop }.count) }
                await MainActor.run { libraryTracks = rows }
            }
            for (i, url) in files.enumerated() {
                if Task.isCancelled { return }
                let n = files.count
                await MainActor.run { libraryScan = (i, n, url.deletingPathExtension().lastPathComponent) }
                guard let (t, new) = Self.libraryTrack(url) else { continue }
                tracks.append(t)
                if new { fresh += 1; if fresh % 10 == 0 { await publish() } }   // usable while the rest is analysed
            }
            await publish()
            let line = String(format: "Bibliothèque : %d morceaux analysés (%d nouveaux)", tracks.count, fresh)
            await MainActor.run {
                libraryScan = nil
                ShowController.log(line)
            }
        }
    }

    /// The cached analysis of `url`, or a new one (true) when the file is new or changed.
    nonisolated static func libraryTrack(_ url: URL) -> (LibraryTrack, Bool)? {
        let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = Insecure.MD5.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let cache = libraryCache.appendingPathComponent(key + ".json")
        if let d = try? Data(contentsOf: cache), let t = try? JSONDecoder().decode(LibraryTrack.self, from: d), t.stamp == stamp { return (t, false) }
        guard let a = try? AudioFile.mono(url: url), !a.samples.isEmpty else { return nil }
        let t = LibraryTrack(path: url.path, name: url.deletingPathExtension().lastPathComponent, stamp: stamp,
                             samples: a.samples, sampleRate: a.sampleRate)
        try? JSONEncoder().encode(t).write(to: cache)
        return (t, true)
    }
}
