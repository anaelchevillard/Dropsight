import Foundation
import ShowCore

// Evaluates the analyzer on annotated audio files.
// Usage: swift run -c release ShowEval <folder>
// Sidecar files next to each audio file (either or both):
//   "<name>.beats":  one beat per line, "time [beatpos]" (beatpos 1 = downbeat).
//   "<name>.labels": user labels saved by the app, one per line, "<seconds> <label>", label one of
//                    drop | notdrop | buildup | break | track (track = track change in a DJ set).
//     Scored with the live analyzer: drops ±2 s, build-up starts ±4 s, track changes ±16 s.
//     Labels are taken as complete, so every unmatched detection is a false positive; a `notdrop` is a spot
//     where a drop was wrongly shown, and is reported separately when a drop is still detected within ±2 s.
//     `break` labels are read but not scored yet.

let args = CommandLine.arguments

// `ShowEval --trace <audio>...`: what the live analyzer sees, section by section (no labels needed).
if args.count >= 3, args[1] == "--trace" {
    let net = args.contains("--ia") ? BeatThis() : nil
    for path in args.dropFirst(2) where !path.hasPrefix("--") {
        guard let audio = try? AudioFile.mono(url: URL(fileURLWithPath: path)) else { print(path, "illisible"); continue }
        let a = MusicAnalyzer(sampleRate: audio.sampleRate)
        let follower = net.map { NeuralFollower(net: $0, sampleRate: audio.sampleRate) }
        let every = Int(2 * audio.sampleRate) / 512
        var prev = a.state, i = 0, line = ""
        var maxTransition: Float = 0
        while i < audio.samples.count {
            let chunk = Array(audio.samples[i..<min(i + 512, audio.samples.count)])
            a.process(chunk)
            if let f = follower {
                f.push(chunk)
                if (i / 512) % every == 0, let g = f.grid(window: f.snapshot(), endTime: a.state.time) { a.applyGrid(g) }
            }
            let s = a.state
            maxTransition = max(maxTransition, s.transition)
            if s.section != prev.section { line += String(format: " %.0f %@", s.time, s.section.rawValue) }
            if s.trackID > prev.trackID { line += String(format: " [%.0f NOUVEAU MORCEAU]", s.time) }
            prev = s
            i += 512
        }
        print("\(URL(fileURLWithPath: path).lastPathComponent): bpm \(Int(a.state.bpm)) \(a.state.mood.rawValue) transition max \(Int(maxTransition * 100))%\n ", line)
    }
    exit(0)
}

guard args.filter({ !$0.hasPrefix("--") }).count == 2 else {
    print("Usage: swift run -c release ShowEval [--ia] <dossier>\n  audio (wav/aif/aiff/mp3/m4a/flac) + <nom>.beats (\"temps [position]\", position 1 = premier temps)\n"
        + "  et/ou <nom>.labels (\"secondes label\", label = drop | notdrop | buildup | break | track)")
    exit(1)
}
// `--ia`: the live analyzer re-anchored by the Beat This! model every 2 s, as in the app
let neural = args.contains("--ia") ? BeatThis() : nil
if args.contains("--ia"), neural == nil { print("Modèle Beat This! introuvable (Models/BeatThis.mlmodelc)"); exit(1) }
let folder = URL(fileURLWithPath: args.dropFirst().first { !$0.hasPrefix("--") } ?? ".")
let exts: Set<String> = ["wav", "aif", "aiff", "mp3", "m4a", "flac"]
let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
    .filter { exts.contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? String(s.prefix(n)) : s + String(repeating: " ", count: n - s.count) }
func fmt(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "  —  " }

/// Greedy one-to-one matching within ±tol: (true positives, false positives, false negatives).
func match(_ det: [Double], _ ref: [Double], tol: Double) -> (tp: Int, fp: Int, fn: Int) {
    var used = Set<Int>(), tp = 0
    for r in ref {
        let j = det.indices.filter { !used.contains($0) && abs(det[$0] - r) <= tol }.min { abs(det[$0] - r) < abs(det[$1] - r) }
        if let j { used.insert(j); tp += 1 }
    }
    return (tp, det.count - tp, ref.count - tp)
}

/// Drop starts, build-up starts and track changes as the live analyzer shows them.
func events(_ samples: [Float], _ sampleRate: Double) -> (drops: [Double], builds: [Double], tracks: [Double]) {
    let a = MusicAnalyzer(sampleRate: sampleRate)
    let follower = neural.map { NeuralFollower(net: $0, sampleRate: sampleRate) }
    let every = Int(2 * sampleRate) / 512
    var drops: [Double] = [], builds: [Double] = [], tracks: [Double] = []
    var prev = a.state, i = 0
    while i < samples.count {
        let chunk = Array(samples[i..<min(i + 512, samples.count)])
        a.process(chunk)
        if let f = follower {
            f.push(chunk)
            if (i / 512) % every == 0, let g = f.grid(window: f.snapshot(), endTime: a.state.time) { a.applyGrid(g) }
        }
        let s = a.state
        if s.section != prev.section, s.section == .drop { drops.append(s.sectionStart) }
        if s.section != prev.section, s.section == .buildup { builds.append(s.sectionStart) }
        if s.trackID > prev.trackID { tracks.append(s.time) }
        prev = s
        i += 512
    }
    return (drops, builds, tracks)
}

var fBeats: [Double] = [], fDowns: [Double] = [], tempoOK = 0, evaluated = 0
let kinds = ["drop", "buildup", "track"], tolerance = ["drop": 2.0, "buildup": 4, "track": 16]
var totals = Dictionary(uniqueKeysWithValues: kinds.map { ($0, (tp: 0, fp: 0, fn: 0)) }), notDropHits = 0
var labelRows: [String] = [], labelled = 0

print(pad("Fichier", 32), "F beats", " F 1ers", "BPM réf", "BPM est", "Tempo")
for url in files {
    let beatsText = try? String(contentsOf: url.deletingPathExtension().appendingPathExtension("beats"), encoding: .utf8)
    let labelsText = try? String(contentsOf: url.deletingPathExtension().appendingPathExtension("labels"), encoding: .utf8)
    guard beatsText != nil || labelsText != nil else { continue }
    guard let audio = try? AudioFile.mono(url: url) else { print(pad(url.lastPathComponent, 32), "illisible"); continue }

    if let text = beatsText {
        var ref: [Double] = [], refDowns: [Double] = []
        var hasPos = false
        for line in text.split(whereSeparator: \.isNewline) {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," })
            guard let t = cols.first.flatMap({ Double($0) }) else { continue }
            ref.append(t)
            if cols.count > 1, let pos = Double(cols[1]) { hasPos = true; if pos == 1 { refDowns.append(t) } }
        }
        if ref.count > 1 {
            let r = BeatEval.track(samples: audio.samples, sampleRate: audio.sampleRate, neural: neural)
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
    }

    if let text = labelsText {
        var ref = Dictionary(uniqueKeysWithValues: (kinds + ["notdrop", "break"]).map { ($0, [Double]()) })
        for line in text.split(whereSeparator: \.isNewline) {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," })
            guard cols.count >= 2, let t = Double(cols[0]), ref[String(cols[1]).lowercased()] != nil else { continue }
            ref[String(cols[1]).lowercased()]!.append(t)
        }
        let ev = events(audio.samples, audio.sampleRate)
        let det = ["drop": ev.drops, "buildup": ev.builds, "track": ev.tracks]
        var row = pad(url.lastPathComponent, 32)
        for k in kinds {
            let m = match(det[k]!, ref[k]!, tol: tolerance[k]!)
            totals[k]!.tp += m.tp; totals[k]!.fp += m.fp; totals[k]!.fn += m.fn
            row += " " + pad("\(m.tp)/\(m.fp)/\(m.fn)", k == "track" ? 12 : 10)
        }
        let nd = ref["notdrop"]!.filter { t in ev.drops.contains { abs($0 - t) <= 2 } }.count
        notDropHits += nd
        labelRows.append(row + " \(nd)/\(ref["notdrop"]!.count)")
        labelled += 1
    }
}
guard evaluated + labelled > 0 else { print("Aucun fichier audio annoté trouvé dans \(folder.path)"); exit(1) }
let avg = { (a: [Double]) in a.isEmpty ? nil : a.reduce(0, +) / Double(a.count) }
print(String(repeating: "-", count: 80))
print(pad("Moyenne (\(evaluated) fichiers)", 32), fmt(avg(fBeats)), "  ", fmt(avg(fDowns)),
      "  tempo correct (octave incluse) : \(tempoOK)/\(evaluated)")

if labelled > 0 {
    print("\n" + pad("Labels (VP/FP/FN)", 32), pad("drop ±2s", 10), pad("montée ±4s", 10), pad("morceau ±16s", 12), "notdrop détectés")
    labelRows.forEach { print($0) }
    print(String(repeating: "-", count: 80))
    for k in kinds {
        let c = totals[k]!
        let p = c.tp + c.fp > 0 ? Double(c.tp) / Double(c.tp + c.fp) : nil
        let r = c.tp + c.fn > 0 ? Double(c.tp) / Double(c.tp + c.fn) : nil
        let f = c.tp + c.fp + c.fn > 0 ? 2 * Double(c.tp) / Double(2 * c.tp + c.fp + c.fn) : nil
        print(pad("Total \(k) (\(labelled) fichiers)", 32), "P", fmt(p), " R", fmt(r), " F", fmt(f), "  (\(c.tp)/\(c.fp)/\(c.fn))")
    }
    print(pad("notdrop encore détectés", 32), notDropHits)
}
