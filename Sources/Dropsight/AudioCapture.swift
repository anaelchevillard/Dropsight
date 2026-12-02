#if !os(macOS)
import Foundation

typealias AudioObjectID = UInt32

/// Linux capture: what the machine plays (PulseAudio / PipeWire monitor) or its line input (ALSA), read from a
/// recorder process as raw 48 kHz mono floats. `DROPSIGHT_CAPTURE` replaces the command, e.g.
/// `arecord -q -D hw:1 -t raw -f FLOAT_LE -r 48000 -c 1` for a USB sound card's input.
final class AudioTap {
    private(set) var sampleRate = 48000.0
    private var process: Process?

    /// No per-app capture on Linux: only the whole sound.
    static func apps() -> [AudioApp] { [] }

    /// Run by /bin/sh, so it may be a pipeline.
    static var command: String {
        if let c = ProcessInfo.processInfo.environment["DROPSIGHT_CAPTURE"], !c.isEmpty { return c }
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":")
        if path.contains(where: { FileManager.default.isExecutableFile(atPath: "\($0)/parec") }) {
            // in WSL on Windows the machine's sound is Windows' own: its default recording device (Stereo Mix, a virtual cable)
            let device = FileManager.default.fileExists(atPath: "/mnt/wslg/PulseServer") ? "RDPSource" : "@DEFAULT_MONITOR@"
            return "parec --raw --format=float32le --rate=48000 --channels=1 --latency-msec=20 -d \(device)"
        }
        return "arecord -q -t raw -f FLOAT_LE -r 48000 -c 1"
    }

    /// `onSamples(mono, hostTimeOfFirstSample in ns)` runs on `queue`.
    func start(appID: String?, queue: DispatchQueue, onSamples: @escaping ([Float], UInt64) -> Void) throws {
        stop()
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", Self.command]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw ShowError("Capture audio impossible : installe pulseaudio-utils (parec) ou alsa-utils (arecord).") }
        process = p
        let sr = sampleRate
        Thread.detachNewThread {
            let h = out.fileHandleForReading
            var carry = Data()
            while true {
                let d = h.availableData          // blocks until the recorder writes; empty once it ends
                if d.isEmpty { return }
                carry.append(d)
                let n = carry.count / 4
                guard n > 0 else { continue }
                let samples = carry.withUnsafeBytes { b in (0..<n).map { b.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
                carry.removeFirst(n * 4)
                let first = UInt64(max(0, (CACurrentMediaTime() - Double(n) / sr) * 1e9))
                queue.async { onSamples(samples, first) }
            }
        }
    }

    func stop() {
        process?.terminate()
        process = nil
    }

    deinit { stop() }
}

/// Capture time (ns of the monotonic clock) → seconds, same clock as CACurrentMediaTime().
func hostSeconds(_ host: UInt64) -> Double { Double(host) / 1e9 }
#endif
