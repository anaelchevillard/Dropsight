import Accelerate
import Foundation

extension MusicAnalyzer {
    // MARK: - Tempo

    func estimateTempo() {
        // the neural grid stopped coming (ambient passage, no steady pulse): our own tracking takes over again
        if phaseLocked, state.tempoSource == "IA", state.time >= lockUntil { phaseLocked = false; state.tempoSource = "Auto" }
        let L = odf.count
        guard L >= 300 else { return }
        let m = mean(odf)
        let x = odf.map { $0 - m }
        let minLag = Int(fps * 60 / 200), maxLag = min(Int(fps * 60 / 60), L / 3)
        guard maxLag > minLag + 2 else { return }
        var ac = [Float](repeating: 0, count: 2 * maxLag + 2)
        x.withUnsafeBufferPointer { p in
            for lag in 0...(2 * maxLag + 1) where lag == 0 || lag >= minLag {
                var d: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &d, vDSP_Length(L - lag))
                ac[lag] = d / Float(L - lag)
            }
        }
        guard ac[0] > 0 else { return }
        func score(_ lag: Int) -> Float {
            let bpm = 60 * fps / Double(lag)
            let w = Float(exp(-0.5 * pow(log2(bpm / 120), 2)))
            return (ac[lag] + 0.5 * ac[2 * lag]) * w
        }
        var best = minLag
        for lag in minLag...maxLag where score(lag) > score(best) { best = lag }
        guard ac[best] / ac[0] > 0.05, best > minLag, best < maxLag else { return }
        let a = score(best - 1), b = score(best), c = score(best + 1)
        let denom = a - 2 * b + c
        let lagF = Double(best) + (denom != 0 ? Double(0.5 * (a - c) / denom) : 0)
        var raw = 60 * fps / lagF
        while raw < 80 { raw *= 2 }
        while raw >= 180 { raw /= 2 }

        // Octave fix: a snare on every beat at < 100 BPM means we are at half tempo (DnB, fast punk)
        let spb = beatS.count >= 16 ? beatS.suffix(16).reduce(0, +) / 16 : 0.5
        if spb >= 0.8, raw < 100 { octaveFactor = 2 } else if spb < 0.4 { octaveFactor = 1 }
        if raw * octaveFactor < 200 { raw *= octaveFactor }

        let hold = state.bpm > 0 && (state.transition > 0.3 || abs(raw - state.bpm) / state.bpm < 0.05)
        if state.time < lockUntil {
            // tap / MIDI tempo wins; still accept a tiny drift correction for tap
            if !phaseLocked, abs(raw - state.bpm) / state.bpm < 0.03 { state.bpm += 0.05 * (raw - state.bpm) }
        } else if state.bpm == 0 {
            state.bpm = raw
            state.beatTime = state.lastKick > 0 ? state.lastKick : state.time
            state.tempoSource = "Auto"
        } else if abs(raw - state.bpm) / state.bpm < 0.02 {
            state.bpm += 0.15 * (raw - state.bpm)
            candidateHits = 0
            state.tempoSource = "Auto"
        } else if abs(raw - bpmCandidate) / raw < (hold ? 0.02 : 0.05) {
            // A DJ blend shows both tempos (and their mixture) in turn: only a tempo that wins 4 bars in a row is the new track
            bpmCandidate += 0.3 * (raw - bpmCandidate)
            candidateHits += 1
            if candidateHits >= (hold ? Int(16 * state.period * fps / 24) : 6) { state.bpm = bpmCandidate; candidateHits = 0 }
        } else {
            bpmCandidate = raw; candidateHits = 1
        }
        state.period = 60 / state.bpm
        if !phaseLocked { combPhase() }
    }

    /// Finds the beat phase that best explains the last seconds of onsets (works without kicks).
    func combPhase() {
        let P = fps * state.period
        let L = odf.count
        guard P > 4, Double(L) > P * 4 else { return }
        var bestO = 0, bestS: Float = -1
        for o in 0..<Int(P) {
            var s: Float = 0, k = 0.0
            while k < 16 {
                let idx = L - 1 - o - Int((k * P).rounded())
                if idx < 0 { break }
                s += odf[idx]; k += 1
            }
            if s > bestS { bestS = s; bestO = o }
        }
        let beatT = state.time - Double(bestO) / fps
        let k = ((beatT - state.beatTime) / state.period).rounded()
        let err = beatT - (state.beatTime + k * state.period)
        if abs(err) < 0.3 * state.period { state.beatTime += 0.3 * err }
    }
}
