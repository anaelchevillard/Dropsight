#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

extension MusicAnalyzer {
    // MARK: - Per frame: spectrum, HPSS, onsets, chroma

    func analyzeFrame() {
        frames += 1
        state.time += Double(hop) / sr
        let t = state.time

        var frame = Array(history[(history.count - n)...])
        let rms = vDSP.rootMeanSquare(frame)
        vDSP.multiply(frame, window, result: &frame)
        fft(frame, setup: setup, log2n: 11, re: &real, im: &imag, out: &mags)
        hpss()

        var bass: Float = 0, mid: Float = 0, high: Float = 0, cNum: Float = 0, cDen: Float = 0
        var fK: Float = 0, fS: Float = 0, fH: Float = 0, fAll: Float = 0
        for k in b0..<nb {
            let m = mags[k]
            if k < b1 { bass += m } else if k < b2 { mid += m } else { high += m }
            cNum += Float(k) * m; cDen += m
            let l = log1p(perc[k])
            let d = max(0, l - prevLog[k])
            prevLog[k] = l
            fAll += d
            if k < b1 { fK += d } else if k < bSn || (k >= bS1 && k < bS2) { fS += d } else if k >= bS2 { fH += d }
        }
        for i in 0..<16 {
            var s: Float = 0
            for k in specEdges[i]..<max(specEdges[i] + 1, specEdges[i + 1]) { s += mags[k] }
            accSpec[i] += s
            specMax[i] = max(s, specMax[i] * 0.9995, 1e-3)
            state.spectrum[i] = s / specMax[i]
        }
        let cHz = cDen > 0 ? cNum / cDen * Float(sr / 2048) : 0
        let cN = min(1, max(0, log2(max(cHz, 1) / 200) / log2(40)))
        state.centroid += (cN - state.centroid) * 0.05
        centroidAvg += (cN - centroidAvg) * 0.002

        // Silence is relative to the recent loudness, so a low system volume is not "silence"
        silentFrames = rms < max(1e-5, levelMax * 0.01) ? silentFrames + 1 : 0
        let silent = Double(silentFrames) > fps * 1.5
        // Only a real stop resets the track: songs have silent breaks, playlists have 1-2 s gaps between tracks
        if silentFrames == Int(fps * 8) { resetTrack() }   // once per silence

        // Dual auto-gain: slow (~25 s) for the song, fast (~2 s) for the moment
        levelMax = max(rms, levelMax * 0.9997, 1e-5)
        fastMax = max(rms, fastMax * 0.996, 1e-5)
        state.level = min(1, 0.6 * rms / levelMax + 0.4 * rms / fastMax)
        bassMax = max(bass, bassMax * 0.9997, 1e-3); state.bass = bass / bassMax
        midMax = max(mid, midMax * 0.9997, 1e-3); state.mid = mid / midMax
        highMax = max(high, highMax * 0.9997, 1e-3); state.high = high / highMax

        accE += rms; accB += bass; accH += high; accAll += bass + mid + high; accC += cN; accN += 1
        shortE += (rms - shortE) * 0.15
        shortB += (bass - shortB) * 0.15
        peakE = max(peakE, shortE); peakB = max(peakB, shortB)

        odf.append(fAll)
        if odf.count > 560 { odf.removeFirst() }

        // Onsets on the percussive part only
        var kicked = false
        kickFluxMax = max(fK, kickFluxMax * 0.999)
        snareFluxMax = max(fS, snareFluxMax * 0.999)
        // A kick is concentrated in the lows: broadband noise (hats, claps, risers) also touches them, but evenly
        let lowFocus = (fK / Float(b1 - b0)) / max(fAll / Float(nb - b0), 1e-6)
        if !silent, isOnset(fK, &kickHist, last: state.lastKick, gap: 0.09), lowFocus > 2.5 {   // gap: 16th kicks up to ~165 BPM
            onKick(t: t, strength: min(1, fK / kickFluxMax))
            kicked = true
        }
        if !silent, isOnset(fS, &snareHist, last: state.lastSnare, gap: 0.08) {
            state.lastSnare = t; state.snareStrength = max(0.3, min(1, fS / snareFluxMax)); accS += 1
        }
        let hatMean = mean(hatHist)
        if !silent, isOnset(fH, &hatHist, last: state.lastHat, gap: 0.05) {
            state.lastHat = t
            hatTimes.append(t)
        }
        if !silent, isOnset(fAll, &hitHist, last: state.lastHit, gap: 0.15, k: 3, ratio: 1.8) {
            state.lastHit = t
            if (kicked || t - state.lastKick < 0.03), fH > hatMean * 2.5, state.level > 0.6 { state.lastCrash = t }
        }

        if frames % 4 == 0 { chroma() }
        if frames % 24 == 0, !silent { estimateTempo() }

        if usePLP { plpStep(t: t) }

        // Beat grid
        if state.bpm > 0 {
            while t >= state.beatTime + state.period {
                state.beatTime += state.period
                state.beatCount += 1
                onBeat(silent: silent)
            }
        } else if t - lastSyntheticBeat > 0.5 {
            // No tempo yet (ambient, no drums): keep sections alive on a fixed clock
            state.beatCount += 1
            state.beatTime = t
            onBeat(silent: silent)
        }

        fastSectionChecks(t: t)
        if frames % 188 == 0 { estimateKeyMoodStyle() }
        if silent, state.section != .silence { setSection(.silence) }
    }

    func fft(_ frame: [Float], setup: FFTSetup, log2n: vDSP_Length, re: inout [Float], im: inout [Float], out: inout [Float]) {
        let half = frame.count / 2
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                out.withUnsafeMutableBufferPointer { mp in
                    vDSP_zvabs(&split, 1, mp.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }
    }

    /// Harmonic/percussive separation: median over time = harmonic, median over frequency = percussive.
    func hpss() {
        let base = ringPos * nb
        for k in 0..<nb { hRing[base + k] = mags[k] }
        ringPos = (ringPos + 1) % W
        for k in 0..<nb {
            for j in 0..<W { tmp[j] = hRing[j * nb + k] }
            let h = median(W)
            let lo = max(0, k - 4), hi = min(nb - 1, k + 4)
            for j in lo...hi { tmp[j - lo] = mags[j] }
            let p = median(hi - lo + 1)
            let p2 = p * p, h2 = h * h
            perc[k] = mags[k] * p2 / (p2 + h2 + 1e-12)
        }
    }

    func median(_ count: Int) -> Float {
        for i in 1..<count {
            let v = tmp[i]
            var j = i - 1
            while j >= 0 && tmp[j] > v { tmp[j + 1] = tmp[j]; j -= 1 }
            tmp[j + 1] = v
        }
        return tmp[count / 2]
    }

    func isOnset(_ v: Float, _ hist: inout [Float], last: Double, gap: Double, k: Float = 1.5, ratio: Float = 1.3) -> Bool {
        defer { hist.append(v); if hist.count > 43 { hist.removeFirst() } }
        guard hist.count >= 10, state.time - last > gap else { return false }
        let m = mean(hist)
        let sd = sqrt(mean(hist.map { ($0 - m) * ($0 - m) }))
        return v > m + k * sd && v > ratio * m && v > 1e-3
    }

    func onKick(t: Double, strength: Float) {
        state.lastKick = t
        state.kickStrength = max(0.3, strength)
        kickSinceBeat = true
        kickTimes.append(t)
        if state.bpm > 0 {
            // Phase-lock the grid on kicks close to a predicted beat
            let k = ((t - state.beatTime) / state.period).rounded()
            let err = t - (state.beatTime + k * state.period)
            if abs(err) < 0.25 * state.period {
                if !phaseLocked { state.beatTime += 0.25 * err }
                slots[((state.beatCount + Int(k)) % 4 + 4) % 4] += 0.5 * strength
            }
        } else {
            state.beatTime = t
            state.beatCount += 1
            onBeat(silent: false)
        }
    }

    /// Chroma from a long FFT (8192 → 5.9 Hz resolution), spectral peaks only to ignore drum noise.
    func chroma() {
        guard history.count >= longN else { return }
        var frame = history
        vDSP.multiply(frame, longWindow, result: &frame)
        fft(frame, setup: longSetup, log2n: 13, re: &lReal, im: &lImag, out: &lMags)
        var c = [Float](repeating: 0, count: 12)
        for k in 12..<720 where pcLong[k] >= 0 {
            let m = lMags[k]
            if m > lMags[k - 1] && m >= lMags[k + 1] { c[pcLong[k]] += m }
        }
        let tot = c.reduce(0, +)
        guard tot > 0 else { return }
        for i in 0..<12 { accChroma[i] += c[i] / tot; keyChroma[i] += c[i] / tot }
    }
}
