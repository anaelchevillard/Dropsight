import Foundation
import ShowCore
#if os(macOS)
import AppKit
import AVFoundation
import SoundAnalysis
#endif

/// A local audio file, fully analyzed before playback: the show knows every drop in advance.
struct LoadedTrack {
    let url: URL
    let title: String
    let artist: String
    let palette: [RGB]?
    let timeline: Timeline
}

#if os(macOS)

enum TrackLoader {
    static func load(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> LoadedTrack {
        let asset = AVURLAsset(url: url)
        let meta = (try? await asset.load(.commonMetadata)) ?? []
        func value(_ key: AVMetadataKey) async -> AVMetadataItem? {
            AVMetadataItem.metadataItems(from: meta, withKey: key, keySpace: .common).first
        }
        let title = (try? await value(.commonKeyTitle)?.load(.stringValue)) ?? url.deletingPathExtension().lastPathComponent
        let artist = (try? await value(.commonKeyArtist)?.load(.stringValue)) ?? ""
        let art = (try? await value(.commonKeyArtwork)?.load(.dataValue)).flatMap { $0 }

        return try await Task.detached(priority: .userInitiated) {
            let (samples, sr) = try AudioFile.mono(url: url)
            let vocals = VocalTrack(url: url)
            let tl = Timeline.analyze(samples: samples, sampleRate: sr, vocalsAt: vocals.value(at:), progress: progress)
            return LoadedTrack(url: url, title: title ?? url.lastPathComponent, artist: artist ?? "",
                               palette: art.flatMap(paletteFromArtwork), timeline: tl)
        }.value
    }
}

/// Offline singing detection over a whole file.
final class VocalTrack: NSObject, SNResultsObserving {
    private var points: [(Double, Float)] = []

    init(url: URL) {
        super.init()
        guard let a = try? SNAudioFileAnalyzer(url: url),
              let req = try? SNClassifySoundRequest(classifierIdentifier: .version1),
              (try? a.add(req, withObserver: self)) != nil else { return }
        a.analyze()
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        points.append((r.timeRange.start.seconds, Float(r.classification(forIdentifier: "singing")?.confidence ?? 0)))
    }

    func value(at t: Double) -> Float {
        guard !points.isEmpty else { return 0 }
        var lo = 0, hi = points.count - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if points[m].0 <= t { lo = m } else { hi = m - 1 } }
        return points[lo].1
    }
}

/// 4 dominant, saturated colors from album art (hue buckets weighted by saturation × brightness).
func paletteFromArtwork(_ data: Data) -> [RGB]? {
    guard let img = NSImage(data: data), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let w = 24, h = 24
    var px = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    var buckets = [(sum: RGB, weight: Float)](repeating: (.zero, 0), count: 12)
    for i in 0..<(w * h) {
        let c = RGB(Float(px[i * 4]), Float(px[i * 4 + 1]), Float(px[i * 4 + 2])) / 255
        let mx = max(c.x, c.y, c.z), mn = min(c.x, c.y, c.z)
        guard mx > 0.15, mx - mn > 0.15 else { continue }
        var hue: Float
        if mx == c.x { hue = (c.y - c.z) / (mx - mn) } else if mx == c.y { hue = 2 + (c.z - c.x) / (mx - mn) } else { hue = 4 + (c.x - c.y) / (mx - mn) }
        hue = (hue / 6 + 1).truncatingRemainder(dividingBy: 1)
        let wgt = (mx - mn) / mx * mx
        let b = min(11, Int(hue * 12))
        buckets[b].sum += c * wgt
        buckets[b].weight += wgt
    }
    let top = buckets.filter { $0.weight > 0.5 }.sorted { $0.weight > $1.weight }.prefix(4)
    guard top.count >= 2 else { return nil }
    // Boost to LED-friendly saturated colors
    return top.map { b in
        let c = b.sum / b.weight
        let mx = max(c.x, c.y, c.z), mn = min(c.x, c.y, c.z)
        return ((c - mn) / max(mx - mn, 1e-3)).clamped(lowerBound: .zero, upperBound: RGB(1, 1, 1))
    }
}

// MARK: - Latency calibration

/// Plays clicks, hears them with the microphone, sees them in the tap: computes how much the lights
/// must be advanced (or delayed, e.g. Bluetooth speakers) to land exactly when the sound is heard.
@MainActor
final class LatencyCalibrator {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var micOnsets: [Double] = []
    private var noise: Float = 0.01

    func run(pipeline: ShowPipeline, wledHost: String?) async throws -> Double {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw ShowError("Accès au micro refusé (Réglages Système › Confidentialité › Micro).")
        }
        let out = engine.outputNode.outputFormat(forBus: 0)
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: out.sampleRate, channels: 1),
              let click = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(out.sampleRate * 0.8)) else {
            throw ShowError("Sortie audio indisponible")
        }
        click.frameLength = click.frameCapacity
        for i in 0..<Int(out.sampleRate * 0.01) { click.floatChannelData![0][i] = (i % 2 == 0 ? 0.9 : -0.9) }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: fmt)
        let input = engine.inputNode
        let inFmt = input.outputFormat(forBus: 0)
        micOnsets = []
        var lastOnset = 0.0
        input.installTap(onBus: 0, bufferSize: 512, format: inFmt) { [weak self] buf, when in
            guard let self, let d = buf.floatChannelData?[0] else { return }
            let host = hostSeconds(when.hostTime)
            for i in 0..<Int(buf.frameLength) {
                let a = abs(d[i])
                let t = host + Double(i) / inFmt.sampleRate
                Task { @MainActor in
                    if a > max(0.05, self.noise * 8), t - lastOnset > 0.3 { self.micOnsets.append(t); lastOnset = t }
                    self.noise = self.noise * 0.9999 + a * 0.0001
                }
            }
        }
        pipeline.beginCalibration()
        try engine.start()
        for _ in 0..<6 { player.scheduleBuffer(click, completionHandler: nil) }
        player.play()
        try await Task.sleep(for: .seconds(5.5))
        player.stop(); input.removeTap(onBus: 0); engine.stop()
        let tapOnsets = pipeline.endCalibration()

        let deltas = micOnsets.compactMap { m in tapOnsets.min { abs($0 - m) < abs($1 - m) }.map { $0 - m } }
            .filter { abs($0) < 0.5 }
            .sorted()
        guard deltas.count >= 3 else {
            throw ShowError("Clics non détectés : monte le volume, utilise les haut-parleurs (pas un casque) et lance le show sur « Tout le système ».")
        }
        // Network: half the HTTP round trip to the WLED
        var net = 0.01
        if let host = wledHost, !host.isEmpty {
            let t0 = CACurrentMediaTime()
            if (try? await WLEDInfo.fetch(host: host)) != nil { net = min(0.05, (CACurrentMediaTime() - t0) / 2) }
        }
        let analysisDelay = 0.03
        return deltas[deltas.count / 2] + analysisDelay + net
    }
}
#endif
