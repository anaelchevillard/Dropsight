import Accelerate
import Foundation

extension MusicAnalyzer {
    // MARK: - Beats, phrases, sections

    func onBeat(silent: Bool) {
        lastSyntheticBeat = state.time
        let e = accN > 0 ? accE / accN : 0
        let b = accN > 0 ? accB / accN : 0
        let h = accAll > 0 ? accH / accAll : 0
        let c = accN > 0 ? accC / accN : 0
        let tot = accChroma.reduce(0, +)
        let chromaBeat = tot > 0 ? accChroma.map { $0 / tot } : accChroma
        // Chord change: chroma moved a lot since the previous beat
        var chordChange: Float = 0
        if let prev = beatChroma.last, tot > 0 {
            chordChange = max(0, 1 - cosine(prev, chromaBeat))
            if chordChange > 0.25 { state.lastChordChange = state.time }
        }
        if tot > 0, let m = chromaBeat.indices.max(by: { chromaBeat[$0] < chromaBeat[$1] }) { state.pitchClass = m }

        beatE.append(e); beatB.append(b); beatH.append(h); beatC.append(c)
        beatPE.append(peakE); beatPB.append(peakB); beatS.append(Float(accS))
        beatK.append(kickSinceBeat); beatChroma.append(chromaBeat)
        accE = 0; accB = 0; accH = 0; accAll = 0; accC = 0; accN = 0; accS = 0; peakE = 0; peakB = 0
        accChroma = .init(repeating: 0, count: 12)
        let specTot = accSpec.reduce(0, +)
        beatSpec.append(specTot > 0 ? accSpec.map { $0 / specTot } : accSpec)
        accSpec = .init(repeating: 0, count: 16)
        if beatSpec.count > 64 { beatSpec.removeFirst() }
        let snareHit = state.time - state.lastSnare < state.period * 0.5
        kickSinceBeat = false
        if beatE.count > 64 {
            beatE.removeFirst(); beatB.removeFirst(); beatH.removeFirst(); beatC.removeFirst()
            beatPE.removeFirst(); beatPB.removeFirst(); beatS.removeFirst(); beatK.removeFirst(); beatChroma.removeFirst()
        }

        // Downbeat: chord changes and crashes land on "1", snares on 2 and 4
        let slot = ((state.beatCount - 1) % 4 + 4) % 4
        for i in 0..<4 { slots[i] *= 0.98 }
        slots[slot] += chordChange * 1.5 + (state.time - state.lastCrash < state.period ? 1 : 0) - (snareHit ? 0.3 : 0)
        if let m = slots.indices.max(by: { slots[$0] < slots[$1] }), slots[m] > 0 { state.downbeat = m }

        if !silent, state.section != .drop, state.section != .buildup {   // a build's rising energy is not the new normal
            refE = refE == 0 ? e : refE + (e - refE) / 64
            refB = refB == 0 ? b : refB + (b - refB) / 64
        }
        classify(silent: silent)
        if state.bpm > 0, (state.beatCount - state.downbeat) % 4 == 0 { onBar() }
    }

    func isTension(_ s: Section) -> Bool { s == .buildup || s == .breakdown }

    func setSection(_ s: Section) {
        pending2 = nil
        guard s != state.section else { return }
        let since = state.beatCount - state.sectionStartBeat
        if (state.section == .chorus || state.section == .drop), since >= 8 {
            chorusPrints.append(meanChroma(min(since, 32)))
            if chorusPrints.count > 8 { chorusPrints.removeFirst() }
        }
        if state.section == .drop { lastDropEnd = state.time }
        // Tension (break + build) is counted as one span; a fake drop does not reset it
        if isTension(s), !isTension(state.section), state.section != .drop { tensionStart = state.beatCount }
        if s == .buildup, state.section != .buildup {
            buildH0 = mean(beatH.suffix(4)); buildS0 = mean(beatS.suffix(4)); buildTension = 0
            buildMax = 0; buildPeakBeat = state.beatCount
        }
        state.section = s
        state.sectionStart = state.time
        state.sectionStartBeat = state.beatCount
        state.stop = false
        state.buildup = 0
    }

    func startDrop(at t0: Double, manual: Bool = false) {
        setSection(.drop)
        manualDrop = manual
        state.sectionStart = t0
        let back = Int(((state.time - t0) / state.period).rounded())
        state.sectionStartBeat = state.beatCount - back
        phraseOffset = Double(((state.sectionStartBeat % 16) + 16) % 16)   // drops land on phrase starts
        state.dropETA = .infinity
    }

    func kickDensity(_ n: Int) -> Float {
        let k = beatK.suffix(n)
        return k.isEmpty ? 0 : Float(k.filter { $0 }.count) / Float(k.count)
    }

    /// Beats spent in the current break/build span (0 when not in tension).
    var tensionBeats: Int { isTension(state.section) ? state.beatCount - tensionStart : 0 }

    /// Per-frame: instant drop detection, the "stop" before the drop, drop countdown.
    func fastSectionChecks(t: Double) {
        let s = state.section
        // Kick rush: more than ~1.6 kicks per beat over the last 2 s; lets go under 1.2 (no flicker on the edge)
        if state.bpm > 0 {
            let perBeat = Double(kickTimes.reduce(0) { $0 + (t - $1 < 2 ? 1 : 0) }) * state.period / 2
            state.kickRush = perBeat >= (state.kickRush ? 1.2 : 1.6)
        } else { state.kickRush = false }
        if s == .buildup {
            if shortE < refE * 0.12 { state.stop = true } else if shortE > refE * 0.3 { state.stop = false }
            // Time alone takes a build to 0.7 in 4 bars; only growing tension (riser, roll) takes it to the top,
            // so a 32-bar build keeps climbing instead of maxing out after 4 bars
            let since = Double(state.beatCount - state.sectionStartBeat)
            state.buildup = max(0.7 * Float(min(1, since / 16)), buildTension)
            // A countdown only when the build is near its peak: a long build crosses many 4-bar phrase ends
            if since >= 4, state.buildup >= 0.85 {
                let beatsF = Double(state.beatCount) + (t - state.beatTime) / state.period
                let pos = (beatsF - phraseOffset).truncatingRemainder(dividingBy: 16)
                state.dropETA = 16 - (pos < 0 ? pos + 16 : pos)
            }
        } else {
            state.dropETA = .infinity
        }

        // What the crowd hears as the drop: the kick + bass back in full after 4+ bars without it (whatever the
        // section was called meanwhile: a build is often heard as a verse until its last bars)
        let span = Array(beatB.suffix(17).dropLast())
        let spanPeak = beatPB.suffix(17).dropLast().max() ?? 0     // a kick alone in the build peaks in the bass band too
        if s != .drop, refBMain > 0, span.count == 16, mean(span) < refBMain * 0.6, shortB > refBMain * 0.85 * dropBias,
           shortB > spanPeak * 1.15,
           t - state.lastKick < 0.1, t - lastDropEnd > 8 * state.period, t - state.lastFakeDrop > 8 * state.period {
            return startDrop(at: state.lastKick)
        }
        // A drop only exists after tension: kicks coming back after a 1-bar gap or in a DJ blend are not drops
        guard isTension(s), tensionBeats >= 8, beatPE.count >= 8, t - lastDropEnd > 4 * state.period else { return }
        // Compare to the previous *peaks*, so regular kicks never look like a drop
        let base = beatPE.suffix(8).max() ?? 0, baseB = beatPB.suffix(8).max() ?? 0
        let bassBack = refBMain > 0 ? shortB > refBMain * 0.8 : true
        if shortE > base * 1.4 * dropBias, shortB > baseB * 1.6 * dropBias, bassBack, shortE > refE * 0.8 {
            let k = ((t - state.beatTime) / state.period).rounded()
            let tb = state.beatTime + k * state.period
            startDrop(at: abs(tb - t) < 0.15 ? min(tb, t) : t)
        }
    }

    /// Sections from what DJ sets are made of: kick + bass presence, not loudness (sets are mastered flat).
    func classify(silent: Bool) {
        if silent { return setSection(.silence) }
        let c = beatE.count
        guard c >= 10 else {
            if state.section == .silence { setSection(.intro) }
            return
        }
        let recent = mean(beatE.suffix(2)), prev = mean(beatE[(c - 10)..<(c - 2)])
        let bRecent = mean(beatB.suffix(2))
        let last8 = Array(beatE.suffix(8))
        let eSlope = slope(last8) / max(mean(last8), 1e-6)
        let hSlope = slope(Array(beatH.suffix(8)))
        let cSlope = slope(Array(beatC.suffix(8)))
        let snRecent = beatS.suffix(4).reduce(0, +), snPrev = beatS[(c - 8)..<(c - 4)].reduce(0, +)
        let kd2 = kickDensity(2), kd4 = kickDensity(4), kd8 = kickDensity(8)
        state.kickDensity = kd8
        if kd8 >= 0.75, !isTension(state.section) {   // reference of the "full" groove of this track
            refBMain = refBMain == 0 ? bRecent : refBMain + (bRecent - refBMain) / 32
            let h = mean(beatH.suffix(2)), sn = mean(beatS.suffix(2))
            refHMain = refHMain == 0 ? h : refHMain + (h - refHMain) / 32
            refSMain += (sn - refSMain) / 32
        }
        let bassRatio = refBMain > 0 ? bRecent / refBMain : 1
        // Kick loop: 32 beats of near-constant kick at a decent level. Engages over ~4 bars, lets go fast.
        let loop: Float = beatK.count >= 32 && kickDensity(32) >= 0.85 && state.level > 0.3 ? 1 : 0
        state.drive += (loop - state.drive) * (loop > state.drive ? 0.06 : 0.25)
        // Impact: a kick after 4+ kick-less beats (techno cut, DJ trick). Not always a drop, always a hit.
        let k5 = Array(beatK.suffix(5))
        if k5.count == 5, k5[4], !k5[0..<4].contains(true) { state.lastImpact = state.beatTime }
        let cur = state.section
        let since = state.beatCount - state.sectionStartBeat
        if recent > refE * 1.1 { everLoud = true }

        // Fake drop: the hit did not bring a steady kick + bass groove
        if cur == .drop, since == 4, !manualDrop, kd4 < 0.5 || bassRatio < 0.5 {
            state.lastFakeDrop = state.time
            setSection(.buildup)
            return
        }
        // In a build over a steady kick, louder is just the build growing: the drop is when the riser is cut
        // (the sound gets darker at once) and the bass comes back
        let kickedBuild = kickDensity(16) >= 0.6
        let riserCut = mean(beatH.suffix(2)) < mean(beatH[(c - 10)..<(c - 2)]) * 0.7
        let bassJump = bRecent > mean(beatB[(c - 10)..<(c - 2)]) * 1.15
        if isTension(cur), tensionBeats >= 8, kd2 >= 0.5, bassRatio > 0.7 * dropBias, recent > prev * 1.15 * dropBias,
           !kickedBuild || (riserCut && bassJump) {
            return startDrop(at: state.beatTime - state.period)
        }
        if cur == .drop, since < 64, kd8 >= 0.5 { return }

        let riser = cSlope > 0.01 || hSlope > 0.01                          // noise sweep / filter opening
        let roll = snRecent >= 6 || (snRecent >= 4 && snRecent > snPrev * 1.8)   // dense or accelerating snare roll
        let rising = eSlope > 0.04
        // Roll vs. the break's own start: a break with busy percussion is not a build, its doubling is
        let tb = tensionBeats
        if (1...8).contains(tb) { tensionDensity = mean(beatS.suffix(tb)) }
        let densityRoll = tb > 8 && mean(beatS.suffix(2)) >= 1.8 * max(tensionDensity, 0.5)
        // Tension against the track's own groove: brighter (riser / white noise) or a snare roll far denser than usual.
        // Measured against the groove, not the last few beats, so a 16-32 bar build that grows slowly still counts.
        let hUp = refHMain > 0 && mean(beatH.suffix(4)) > refHMain * 1.4
        let snUp = mean(beatS.suffix(4)) >= max(refSMain * 2, 1.5)
        let tensionUp = hUp || snUp
        // A build-up lasts until the drop: it only ends when the groove is back without tension for 2 bars,
        // or when it fades out into a break
        if cur == .buildup {
            let hGrow = buildH0 > 0 ? mean(beatH.suffix(4)) / buildH0 - 1 : 0
            let sGrow = mean(beatS.suffix(4)) / max(buildS0, 0.5) - 1
            buildTension = max(buildTension * 0.98, min(1, max(hGrow / 1.5, sGrow / 2)))   // never drops fast mid-build
            let calm = kd8 >= 0.75 && bassRatio >= 0.85 && !tensionUp && !riser && !roll
            buildCalm = calm ? buildCalm + 1 : 0
            let faded = kd8 < 0.6 && !tensionUp && !riser && !roll && !densityRoll && eSlope < -0.03
            if buildTension > buildMax + 0.02 { buildMax = buildTension; buildPeakBeat = state.beatCount }
            // Real tracks have busy percussion that looks like a roll forever: a build that stopped growing for
            // 8 bars, or that lasts more than 32 bars, is let go (it was a groove after all)
            let stale = state.beatCount - buildPeakBeat > 32 || since > 128
            if buildCalm < 8, !faded, !stale { pending2 = nil; return }
        } else {
            buildCalm = 0
        }
        let cand: Section
        let noKick = isTension(cur) ? kd8 < 0.6 : kd8 < 0.3                  // hysteresis: stray onsets don't end a break
        if noKick {                                                          // no kick: break or build
            // Slopes only count once the window is free of kicks: the kick stopping itself brightens the sound
            let clean = kd8 == 0
            cand = (clean && (riser || rising)) || roll || densityRoll ? .buildup : .breakdown
        } else if kd4 >= 0.75, kd8 >= 0.75, refBMain > 0, mean(beatB.suffix(4)) / refBMain < 0.55, riser || roll {
            cand = .buildup                                                  // kick roll with the bass filtered out (a whole bar)
        } else if kd8 >= 0.75, hUp, riser || roll || snUp {
            cand = .buildup                                                  // build over a steady kick: riser + roll on top
        } else if recent > refE * 1.05 || (recent > refE * 0.85 && repeatsChorus()) {
            cand = .chorus
        } else {
            let grooving = everLoud || (kd8 >= 0.75 && state.beatCount - state.trackStartBeat > 32)
            cand = grooving ? .verse : (cur == .verse || cur == .chorus ? cur : .intro)
        }
        // Hysteresis: a new section must hold a full bar
        if cand == cur { pending2 = nil; return }
        if cand == pending2 {
            pendingCount += 1
            // the density test already spans 2 beats, so half a bar more makes a full bar of evidence
            if pendingCount >= (densityRoll && cand == .buildup ? 2 : 4) { setSection(cand) }
        } else {
            pending2 = cand; pendingCount = 1
        }
    }

    /// A chorus is the loud part that comes back: same harmony as a previous chorus/drop.
    func repeatsChorus() -> Bool {
        let cur = meanChroma(8)
        return chorusPrints.contains { cosine($0, cur) > 0.9 }
    }

    func meanChroma(_ beats: Int) -> [Float] {
        var m = [Float](repeating: 0, count: 12)
        for c in beatChroma.suffix(beats) { for i in 0..<12 { m[i] += c[i] } }
        return m
    }

    // MARK: - Track changes inside a DJ set

    /// Track change = the last 8 bars no longer sound like *anything* heard in this track so far
    /// (its whole memory, not the previous section): another key, another kick/bass sound, another tempo.
    /// Comparing with the whole track keeps a drop, a chorus or a break from looking like a new track.
    func onBar() {
        let ch = meanChroma(4)
        var tb = [Float](repeating: 0, count: 16)
        for b in beatSpec.suffix(4) { for i in 0..<16 { tb[i] += b[i] } }
        barChroma.append(ch); barTimbre.append(tb); barMain.append(kickDensity(4) >= 0.75); barBPM.append(state.bpm)
        if barChroma.count > 64 { barChroma.removeFirst(); barTimbre.removeFirst(); barMain.removeFirst(); barBPM.removeFirst() }
        let n = barChroma.count
        guard n > 8 else { state.transition = 0; return }
        // The bar 8 bars ago joins the memory: the recent window is never compared with itself
        let old = n - 9
        let nc = norm(barChroma[old])
        for i in 0..<12 { memChroma[i] += nc[i] }
        if barMain[old] { let nt = norm(barTimbre[old]); for i in 0..<16 { memTimbre[i] += nt[i] }; memMainBars += 1 }
        if barBPM[old] > 0 { memBPM += (barBPM[old] - memBPM) / Double(memBars + 1) }
        memBars += 1
        guard memBars >= 16 else { state.transition = 0; return }

        let rec = (n - 8)..<n
        var rc = [Float](repeating: 0, count: 12)
        for r in rec { let c = norm(barChroma[r]); for i in 0..<12 { rc[i] += c[i] } }
        let dC = 1 - cosine(rc, memChroma)
        let recMain = rec.filter { barMain[$0] }
        var rt = [Float](repeating: 0, count: 16)
        for r in recMain { let t = norm(barTimbre[r]); for i in 0..<16 { rt[i] += t[i] } }
        let dT = recMain.count >= 6 && memMainBars >= 8 ? 1 - cosine(rt, memTimbre) : 0
        let bpmRec = barBPM.suffix(4).reduce(0, +) / 4
        let dB = memBPM > 0 && bpmRec > 0 ? abs(bpmRec - memBPM) / memBPM : 0
        let mainNow = recMain.count >= 6
        // Measured on real tracks: inside one track the timbre jumps at every drop and the tempo estimate
        // can slip, but the harmony stays put. So a new track needs another key, confirmed by sound or tempo.
        // Thresholds from real tracks: inside one track dC stayed ≤ 0.072 once the memory had 24 bars;
        // real DJ blends and playlist changes held dC ≥ 0.08 for 6+ bars
        let changed = mainNow && memBars >= 24 && dC >= 0.08 && (dT >= 0.08 || dB >= 0.04)
        if mainNow { novelHits = changed ? novelHits + 1 : max(0, novelHits - 2) }   // kick-less bars prove nothing
        state.transition = Float(novelHits) / 6                              // how sure we are a new track is coming
        if novelHits >= 6 { newTrack() }
    }

    private func norm(_ v: [Float]) -> [Float] {
        let s = v.reduce(0, +)
        return s > 0 ? v.map { $0 / s } : v
    }

    func newTrack() {
        styleHint = nil
        state.trackID += 1
        state.trackStartBeat = state.beatCount
        state.trackSeed = Int.random(in: 0..<1000)
        state.transition = 0
        novelHits = 0
        chorusPrints.removeAll()
        for i in 0..<12 { keyChroma[i] *= 0.3 }
        // The new track's memory starts from its last 8 bars (the ones that showed the change)
        barChroma = Array(barChroma.suffix(8)); barTimbre = Array(barTimbre.suffix(8))
        barMain = Array(barMain.suffix(8)); barBPM = Array(barBPM.suffix(8))
        memChroma = .init(repeating: 0, count: 12); memTimbre = .init(repeating: 0, count: 16)
        memBars = 0; memMainBars = 0; memBPM = 0
    }

    func clearBeats() {
        beatE.removeAll(); beatB.removeAll(); beatH.removeAll(); beatC.removeAll(); beatSpec.removeAll()
        beatPE.removeAll(); beatPB.removeAll(); beatS.removeAll(); beatK.removeAll(); beatChroma.removeAll()
        barChroma.removeAll(); barTimbre.removeAll(); barMain.removeAll(); barBPM.removeAll()
        memChroma = .init(repeating: 0, count: 12); memTimbre = .init(repeating: 0, count: 16)
        memBars = 0; memMainBars = 0; memBPM = 0
    }

    func resetTrack() {
        state.bpm = 0; state.tempoSource = "Auto"; odf.removeAll(); clearBeats()
        refE = 0; refB = 0; refBMain = 0; everLoud = false; candidateHits = 0; octaveFactor = 1; lockUntil = -1
        keyChroma = .init(repeating: 0, count: 12); chorusPrints.removeAll()
        newTrack()
    }
}
