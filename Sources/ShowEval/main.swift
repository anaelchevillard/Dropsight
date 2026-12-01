import Foundation
import ShowCore

// Evaluates beat / downbeat / tempo tracking on annotated audio files.
// Usage: swift run -c release ShowEval <folder>
// Each audio file needs a sidecar "<name>.beats": one beat per line, "time [beatpos]" (beatpos 1 = downbeat).

let args = CommandLine.arguments
guard args.count == 2 else {
    print("Usage: swift run -c release ShowEval <dossier>\n  audio (wav/aif/aiff/mp3/m4a/flac) + <nom>.beats (\"temps [position]\", position 1 = premier temps)")
    exit(1)
}
let folder = URL(fileURLWithPath: args[1])
let exts: Set<String> = ["wav", "aif", "aiff", "mp3", "m4a", "flac"]
let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
    .filter { exts.contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? String(s.prefix(n)) : s + String(repeating: " ", count: n - s.count) }
func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "  —  " }

print(pad("Fichier", 32), "F beats", " F 1ers", "BPM réf", "BPM est", "Tempo")
var fBeats: [Double] = [], fDowns: [Double] = [], tempoOK = 0, evaluated = 0
for url in files {
    let annURL = url.deletingPathExtension().appendingPathExtension("beats")
    guard let text = try? String(contentsOf: annURL, encoding: .utf8) else { continue }
    var ref: [Double] = [], refDowns: [Double] = []
    var hasPos = false
    for line in text.split(whereSeparator: \.isNewline) {
        let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," })
        guard let t = cols.first.flatMap({ Double($0) }) else { continue }
        ref.append(t)
        if cols.count > 1, let pos = Double(cols[1]) { hasPos = true; if pos == 1 { refDowns.append(t) } }
    }
    guard ref.count > 1, let audio = try? AudioFile.mono(url: url) else {
        print(pad(url.lastPathComponent, 32), "illisible"); continue
    }
    let r = BeatEval.track(samples: audio.samples, sampleRate: audio.sampleRate)
    let fb = BeatEval.fMeasure(estimated: r.beats, reference: ref)
    let fd = hasPos ? BeatEval.fMeasure(estimated: r.downbeats, reference: refDowns) : nil
    let ibi = zip(ref.dropFirst(), ref).map { $0 - $1 }.sorted()
    let refBPM = 60 / ibi[ibi.count / 2]
    let ok = [1.0, 2, 0.5].contains { abs(r.bpm - refBPM * $0) / (refBPM * $0) < 0.04 }
    let label = abs(r.bpm - refBPM) / refBPM < 0.04 ? "OK" : ok ? "octave" : "faux"
    print(pad(url.lastPathComponent, 32), fmt(fb), "  ", fmt(fd), " ", String(format: "%6.1f", refBPM), " ", String(format: "%6.1f", r.bpm), " ", label)
    evaluated += 1
    fBeats.append(fb)
    if let fd { fDowns.append(fd) }
    if ok { tempoOK += 1 }
}
guard evaluated > 0 else { print("Aucun fichier audio annoté trouvé dans \(folder.path)"); exit(1) }
let avg = { (a: [Double]) in a.isEmpty ? nil : a.reduce(0, +) / Double(a.count) }
print(String(repeating: "-", count: 80))
print(pad("Moyenne (\(evaluated) fichiers)", 32), fmt(avg(fBeats)), "  ", fmt(avg(fDowns)),
      "  tempo correct (octave incluse) : \(tempoOK)/\(evaluated)")
