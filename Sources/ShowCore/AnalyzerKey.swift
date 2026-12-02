#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

extension MusicAnalyzer {
    // MARK: - Key, mood, style

    static let majorProfile: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minorProfile: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
    static let noteNames = ["Do", "Do#", "Ré", "Mib", "Mi", "Fa", "Fa#", "Sol", "Lab", "La", "Sib", "Si"]

    func estimateKeyMoodStyle() {
        let t = state.time
        kickTimes.removeAll { t - $0 > 8 }
        hatTimes.removeAll { t - $0 > 8 }
        guard state.section != .silence, keyChroma.reduce(0, +) > 0 else { return }

        var bestR: Float = -2, bestKey = 0, minor = false
        for root in 0..<12 {
            let rotated = (0..<12).map { keyChroma[($0 + root) % 12] }
            for (isMinor, profile) in [(false, Self.majorProfile), (true, Self.minorProfile)] {
                let r = correlation(rotated, profile)
                if r > bestR { bestR = r; bestKey = root; minor = isMinor }
            }
        }
        for i in 0..<12 { keyChroma[i] *= 0.85 }   // ~30 s memory
        state.key = "\(Self.noteNames[bestKey]) \(minor ? "mineur" : "majeur")"
        state.minor = minor

        let bpmN = Float(min(1, max(0, (state.bpm - 70) / 80)))
        let kickRate = min(1, Float(kickTimes.count) / 8 / 2.5)
        let hatRate = min(1, Float(hatTimes.count) / 8 / 6)
        let arousal = 0.4 * bpmN + 0.3 * kickRate + 0.3 * hatRate
        let valence = (minor ? 0.25 : 0.75) * 0.6 + centroidAvg * 0.4
        switch (valence > 0.45, arousal > 0.5) {
        case (true, true): state.mood = .euphoric
        case (false, true): state.mood = .intense
        case (true, false): state.mood = .chill
        case (false, false): state.mood = .melancholic
        }

        let recentKicks = beatK.suffix(32)
        let fourOnFloor = recentKicks.isEmpty ? 0 : Float(recentKicks.filter { $0 }.count) / Float(recentKicks.count)
        let bpm = state.bpm
        state.style = switch true {
        case bpm == 0: "—"
        case bpm >= 160 && hatRate > 0.4: "Drum & Bass"
        case fourOnFloor > 0.75 && bpm >= 118 && bpm < 135: centroidAvg < 0.35 ? "Techno" : "House"
        case fourOnFloor > 0.75 && bpm >= 135: "Trance / Hard"
        case bpm < 105 && kickRate > 0.3: "Hip-Hop / Trap"
        case arousal < 0.35: "Ambient / Chill"
        case fourOnFloor > 0.5: "Pop / Dance"
        default: "Rock / Acoustique"
        }
        if let s = netStyle ?? styleHint { state.style = s }
    }
}
