import Foundation

/// Predominant Local Pulse (Grosche & Müller 2011), real-time form after Meier, Chiu & Müller (2024):
/// a Fourier tempogram of the last ~6 s of onset novelty gives the dominant local tempo and its phase; the
/// matching windowed sinusoid is overlap-added into a PLP curve that extends `plpAhead` frames into the
/// future, so each frame's value is already known (predicted) before it happens and beats are its peaks.
extension MusicAnalyzer {
    static let plpAhead = 48           // kernel half-width in frames (~0.5 s), also the prediction horizon

    func plpStep(t: Double) {
        let H = Self.plpAhead
        if plp.count != H + 2 { plp = .init(repeating: 0, count: H + 2) }   // frames f-1 ... f+H
        plp.removeFirst(); plp.append(0)
        guard state.bpm > 0, odf.count >= 280 else { return }

        if frames % 4 == 0 { addKernel(H) }

        // Beat at a PLP peak; the next frame's value is a prediction, so the peak is known on time
        guard plp[1] > plp[0], plp[1] >= plp[2], plp[1] > 0, !phaseLocked, state.time >= lockUntil else { return }
        let k = ((t - state.beatTime) / state.period).rounded()
        let err = t - (state.beatTime + k * state.period)
        if abs(err) < 0.25 * state.period { state.beatTime += 0.25 * err }
    }

    private func addKernel(_ H: Int) {
        let L = odf.count
        // Tempo search only around the current tempo: octave and track-change decisions stay with estimateTempo
        var best = (mag: 0.0, w: 0.0, phi: 0.0)
        for bpm in stride(from: state.bpm * 0.96, through: state.bpm * 1.04, by: 0.2) {
            let w = bpm / 60 / fps                               // cycles per frame
            let (dc, ds) = (cos(2 * .pi * w), sin(2 * .pi * w))
            // e^{-iθm} with m = j - (L-1) ≤ 0: start at m = -(L-1), rotate forward
            var c = cos(2 * .pi * w * Double(L - 1)), s = sin(2 * .pi * w * Double(L - 1))
            var re = 0.0, im = 0.0
            for j in 0..<L {
                let x = Double(odf[j]) * (0.5 - 0.5 * cos(2 * .pi * Double(j) / Double(L - 1)))
                re += x * c; im += x * s
                (c, s) = (c * dc + s * ds, s * dc - c * ds)
            }
            let mag = re * re + im * im
            if mag > best.mag { best = (mag, w, atan2(im, re)) }
        }
        guard best.mag > 0 else { return }
        for m in -1...H {
            let win = pow(cos(.pi * Double(m) / Double(2 * H + 2)), 2)
            plp[m + 1] += Float(win * cos(2 * .pi * best.w * Double(m) + best.phi))
        }
        // Gentle tempo stabilisation (follows drift), never during a blend or while a new tempo is pending
        let local = best.w * fps * 60
        if !phaseLocked, state.time >= lockUntil, candidateHits == 0, state.transition < 0.3, abs(local - state.bpm) / state.bpm < 0.02 {
            state.bpm += 0.01 * (local - state.bpm)
            state.period = 60 / state.bpm
        }
    }
}
