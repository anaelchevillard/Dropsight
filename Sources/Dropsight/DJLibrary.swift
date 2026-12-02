import Foundation
import ShowCore
#if os(macOS)
import AppKit
import AVFoundation
import CryptoKit
#endif

/// DJ library: every track of a folder analysed once (sections, drops, fingerprint), kept in a cache, so the show
/// knows the drop in advance when it hears one of them, whatever plays it (rekordbox, Serato, a USB stick on CDJs).
@MainActor
extension ShowController {
    nonisolated static let libraryCache = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Dropsight/Library", isDirectory: true)
    nonisolated static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "mp4"]

    func chooseLibrary() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = tr("Choisis le dossier racine de tes morceaux")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.libraryFolder = url.path; self?.scanLibrary() }
        }
        #endif      // the server takes its folder from --library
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
            var tracks: [LibraryTrack] = [], fresh = 0, kept: Set<String> = []
            let nets = (BeatThis(), StyleNet())      // loaded once for the whole folder
            // Everything on the main actor checks the cancel there: a scan replaced or forgotten never writes after it
            func publish() async {
                let idx = LibraryIndex(tracks)
                let rows = tracks.map { t in (t.name, t.bpm, t.sections.filter { $0.section == .drop }.count) }
                await MainActor.run { if !Task.isCancelled { p.setLibrary(idx); libraryTracks = rows } }
            }
            for (i, url) in files.enumerated() {
                if Task.isCancelled { return }
                let n = files.count
                await MainActor.run { if !Task.isCancelled { libraryScan = (i, n, url.deletingPathExtension().lastPathComponent) } }
                guard let (t, new, key) = Self.libraryTrack(url, nets: nets) else { continue }
                tracks.append(t); kept.insert(key)
                // usable while the rest is analysed; the index is rebuilt whole, so less often once it is big
                if new { fresh += 1; if fresh % (fresh <= 50 ? 10 : 200) == 0 { await publish() } }
            }
            if Task.isCancelled { return }
            await publish()
            // analyses of files gone from the folder (deleted, or the folder changed); none if the folder can't be
            // read right now (a disk not plugged in)
            for f in files.isEmpty ? [] : (try? FileManager.default.contentsOfDirectory(at: Self.libraryCache, includingPropertiesForKeys: nil)) ?? []
            where f.pathExtension == "json" && !kept.contains(f.deletingPathExtension().lastPathComponent) {
                try? FileManager.default.removeItem(at: f)
            }
            let line = String(format: "Bibliothèque : %d morceaux analysés (%d nouveaux)", tracks.count, fresh)
            await MainActor.run {
                if !Task.isCancelled { libraryScan = nil }
                ShowController.log(line)
            }
        }
    }

    /// Longer files are recorded mixes, not tracks: decoding one whole would take gigabytes.
    nonisolated static let maxTrackSeconds = 20.0 * 60

    /// The cached analysis of `url`, or a new one (true) when the file is new or changed, and its cache name.
    /// The cache is named after the file's name, size and date, so moving the folder keeps the analyses.
    nonisolated static func libraryTrack(_ url: URL, nets: (BeatThis?, StyleNet?)) -> (LibraryTrack, Bool, String)? {
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = v?.contentModificationDate?.timeIntervalSince1970 ?? 0
        #if canImport(CryptoKit)
        func md5(_ s: String) -> String { Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
        #else
        func md5(_ s: String) -> String {      // any stable name does: the server's cache is its own (FNV-1a, 64 bits)
            String(s.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 16)
        }
        #endif
        let key = md5("\(url.lastPathComponent)|\(v?.fileSize ?? 0)|\(stamp)")
        let cache = libraryCache.appendingPathComponent(key + ".json")
        let old = libraryCache.appendingPathComponent(md5(url.path) + ".json")   // before: named after the path
        if !FileManager.default.fileExists(atPath: cache.path) { try? FileManager.default.moveItem(at: old, to: cache) }
        if let d = try? Data(contentsOf: cache), var t = try? JSONDecoder().decode(LibraryTrack.self, from: d), t.stamp == stamp {
            t.path = url.path
            return (t, false, key)
        }
        #if os(macOS)
        guard let f = try? AVAudioFile(forReading: url), Double(f.length) / f.fileFormat.sampleRate <= maxTrackSeconds else { return nil }
        #endif
        guard let a = try? AudioFile.mono(url: url), !a.samples.isEmpty, Double(a.samples.count) / a.sampleRate <= maxTrackSeconds else { return nil }
        let t = LibraryTrack(path: url.path, name: url.deletingPathExtension().lastPathComponent, stamp: stamp,
                             samples: a.samples, sampleRate: a.sampleRate, nets: nets)
        try? JSONEncoder().encode(t).write(to: cache)
        return (t, true, key)
    }
}
