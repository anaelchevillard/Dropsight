import Accelerate
import CoreML
import Foundation

/// Music style recognition with Discogs-EffNet (Alonso-Jiménez, Serra & Bogdanov, ISMIR 2022, MTG-UPF, CC BY-NC-SA 4.0),
/// converted to Core ML: 400 Discogs styles ("Electronic---Hard Techno"…) from 2 s patches of 16 kHz audio.
/// It hears the music itself, so it works on any source (YouTube, DJ mixes…), unlike tags from the player.
public final class StyleNet {
    public static let sampleRate = 16000.0
    static let frame = 512, hop = 256, bins = 257, nMels = 96, patch = 128, patchHop = 62

    let model: MLModel
    public let labels: [String]

    public init?() {
        var c: [URL] = []
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("EffNetDiscogs.mlmodelc")) }
        c.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Models/EffNetDiscogs.mlmodelc"))
        guard let url = c.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let m = try? MLModel(contentsOf: url),
              let json = m.modelDescription.metadata[.creatorDefinedKey].flatMap({ ($0 as? [String: String])?["classes"] }),
              let l = try? JSONDecoder().decode([String].self, from: Data(json.utf8)), l.count == 400 else { return nil }
        model = m
        labels = l
    }

    // MARK: - Spectrogram (Essentia's TensorflowInputMusiCNN: max diff 6e-5 with the original)

    static let window: [Float] = (0..<frame).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(frame - 1)) }   // symmetric Hann
    static let fbank: [Float] = {        // bins × mels, Slaney mel scale 0…8 kHz, unit-area triangles
        func mel(_ f: Double) -> Double { f < 1000 ? 3 * f / 200 : 15 + 27 * log(f / 1000) / log(6.4) }
        func hz(_ m: Double) -> Double { m < 15 ? 200 * m / 3 : 1000 * exp((m - 15) * log(6.4) / 27) }
        let hi = mel(8000)
        let e = (0..<(nMels + 2)).map { hz(hi * Double($0) / Double(nMels + 1)) }
        var fb = [Float](repeating: 0, count: bins * nMels)
        for k in 0..<bins {
            let fk = Double(k) * sampleRate / Double(frame)
            for m in 0..<nMels {
                let tri = max(0, min((fk - e[m]) / (e[m + 1] - e[m]), (e[m + 2] - fk) / (e[m + 2] - e[m + 1])))
                fb[k * nMels + m] = Float(tri * 2 / (e[m + 2] - e[m]))
            }
        }
        return fb
    }()
    static let fft = vDSP.FFT(log2n: 9, radix: .radix2, ofType: DSPSplitComplex.self)!

    /// Log-mel frames (row-major, 96 per frame) of 16 kHz audio, frames starting at sample 0.
    public static func logMel(_ x: [Float]) -> [Float] {
        guard x.count >= frame else { return [] }
        let count = 1 + (x.count - frame) / hop, half = frame / 2
        var pow = [Float](repeating: 0, count: count * bins)
        var buf = [Float](repeating: 0, count: frame)
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        for t in 0..<count {
            vDSP.multiply(x[(t * hop)..<(t * hop + frame)], window, result: &buf)
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    buf.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &sc, 1, vDSP_Length(half)) }
                    }
                    fft.forward(input: sc, output: &sc)
                    let o = t * bins   // zrip output is 2× the DFT; DC and Nyquist packed in [0]
                    pow[o] = rp[0] * rp[0] / 4
                    pow[o + half] = ip[0] * ip[0] / 4
                    for k in 1..<half { pow[o + k] = (rp[k] * rp[k] + ip[k] * ip[k]) / 4 }
                }
            }
        }
        var mel = [Float](repeating: 0, count: count * nMels)
        vDSP_mmul(pow, 1, fbank, 1, &mel, 1, vDSP_Length(count), vDSP_Length(nMels), vDSP_Length(bins))
        return mel.map { log10(1 + 10000 * $0) }
    }

    // MARK: - Model

    /// Mean style activations (0…1, 400 values) over every 2 s patch of 16 kHz audio; nil if shorter than one patch.
    public func activations(samples x: [Float]) -> [Float]? {
        let spect = Self.logMel(x), n = spect.count / Self.nMels, P = Self.patch, M = Self.nMels
        guard n >= P, let a = try? MLMultiArray(shape: [1, NSNumber(value: P), NSNumber(value: M)], dataType: .float32) else { return nil }
        let p = a.dataPointer.bindMemory(to: Float.self, capacity: P * M)
        var sum = [Float](repeating: 0, count: 400), count = 0
        for s in stride(from: 0, through: n - P, by: Self.patchHop) {
            spect.withUnsafeBufferPointer { p.update(from: $0.baseAddress! + s * M, count: P * M) }
            guard let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["mel": a])),
                  let r = out.featureValue(for: "styles")?.multiArrayValue else { continue }
            for i in 0..<400 { sum[i] += r[i].floatValue }
            count += 1
        }
        return count > 0 ? sum.map { $0 / Float(count) } : nil
    }

    /// The app's style of the strongest Discogs style that maps to one (nil below 0.1), with the strongest one for the log.
    public func style(_ act: [Float]) -> (style: String?, top: String, score: Float) {
        let order = act.indices.sorted { act[$0] > act[$1] }
        let style = order.prefix { act[$0] > 0.1 }.lazy.compactMap { i -> String? in
            let parts = self.labels[i].components(separatedBy: "---")
            return Self.appStyle(genre: parts.last!) ?? Self.appStyle(genre: parts[0])
        }.first
        return (style, labels[order[0]].components(separatedBy: "---").last!, act[order[0]])
    }

    /// App style for a genre name (Discogs style, player tag or online genre).
    public static func appStyle(genre: String) -> String? {
        let g = genre.lowercased()
        return switch true {
        case g.contains("rock"), g.contains("metal"), g.contains("alternative"), g.contains("folk"), g.contains("punk"): "Rock / Acoustique"
        case g.contains("hard"), g.contains("trance"), g.contains("schranz"), g.contains("gabber"), g.contains("donk"): "Trance / Hard"
        case g.contains("techno"): "Techno"
        case g.contains("house"), g.contains("bassline"), g.contains("garage"), g.contains("disco"), g.contains("funk"): "House"
        case g.contains("dubstep"), g.contains("drum"), g.contains("bass"), g.contains("jungle"), g.contains("breaks"), g.contains("grime"): "Drum & Bass"
        case g.contains("rap"), g.contains("hip"), g.contains("trap"): "Hip-Hop / Trap"
        case g.contains("jazz"), g.contains("classi"), g.contains("ambient"), g.contains("chill"), g.contains("downtempo"): "Ambient / Chill"
        case g.contains("pop"), g.contains("variét"), g.contains("chanson"): "Pop / Dance"
        default: nil
        }
    }
}
