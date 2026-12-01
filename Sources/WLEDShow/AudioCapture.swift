import CoreMedia
import ScreenCaptureKit

struct CaptureError: LocalizedError {
    let errorDescription: String?
}

/// Captures system audio, or a single app's audio, with ScreenCaptureKit. Delivers mono Float32 @ 48 kHz.
final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    static let sampleRate = 48000.0
    private let queue: DispatchQueue
    private let onSamples: ([Float]) -> Void
    private var stream: SCStream?
    var onStop: ((Error) -> Void)?

    init(queue: DispatchQueue, onSamples: @escaping ([Float]) -> Void) {
        self.queue = queue
        self.onSamples = onSamples
    }

    static func runningApps() async throws -> [SCRunningApplication] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let mine = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return content.applications
            .filter { !$0.applicationName.isEmpty && $0.bundleIdentifier != mine && seen.insert($0.bundleIdentifier).inserted }
            .sorted { $0.applicationName.localizedCaseInsensitiveCompare($1.applicationName) == .orderedAscending }
    }

    /// `bundleID == nil` captures the whole system.
    func start(bundleID: String?) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw CaptureError(errorDescription: "Aucun écran trouvé") }
        let filter: SCContentFilter
        if let bundleID {
            guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) else {
                throw CaptureError(errorDescription: "Application introuvable (fermée ?)")
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        }
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.sampleRate = Int(Self.sampleRate)
        cfg.channelCount = 2
        cfg.excludesCurrentProcessAudio = true
        cfg.width = 2; cfg.height = 2                                   // we only want audio
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)  // avoids SCK "output not found" spam
        try await s.startCapture()
        stream = s
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid else { return }
        try? sb.withAudioBufferList { abl, _ in
            var mono: [Float] = []
            var channels = 0
            for buf in abl {
                guard let data = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let ch = max(1, Int(buf.mNumberChannels))
                let frames = Int(buf.mDataByteSize) / 4 / ch
                if mono.isEmpty { mono = .init(repeating: 0, count: frames) }
                for f in 0..<min(frames, mono.count) {
                    for c in 0..<ch { mono[f] += data[f * ch + c] }
                }
                channels += ch
            }
            guard channels > 0 else { return }
            let k = 1 / Float(channels)
            onSamples(mono.map { $0 * k })
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        onStop?(error)
    }
}
