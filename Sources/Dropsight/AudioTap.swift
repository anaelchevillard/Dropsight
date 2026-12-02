import Foundation
#if os(macOS)
import AppKit
import AudioToolbox
import CoreAudio
#endif

struct ShowError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = tr(s) }
}

/// An app (with its helper processes) that talks to Core Audio.
struct AudioApp: Identifiable, Hashable {
    let id: String          // bundle id of the app the user sees
    let name: String
    let playing: Bool
    let objects: [AudioObjectID]
}

#if os(macOS)
private func check(_ s: OSStatus, _ what: String) throws {
    if s != noErr { throw ShowError(tr(what) + " (code \(s))") }
}

private func address(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

extension AudioObjectID {
    func read<T>(_ sel: AudioObjectPropertySelector, _ initial: T) throws -> T {
        var addr = address(sel), size = UInt32(MemoryLayout<T>.size), v = initial
        try check(AudioObjectGetPropertyData(self, &addr, 0, nil, &size, &v), "Core Audio")
        return v
    }

    func readString(_ sel: AudioObjectPropertySelector) -> String? {
        var addr = address(sel), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var v: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(self, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return v?.takeRetainedValue() as String?
    }
}

/// System or per-app audio capture with Core Audio process taps (macOS 14.2+).
/// Needs only the "audio recording" permission, not screen recording.
final class AudioTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private(set) var sampleRate = 48000.0

    /// Apps currently known to Core Audio, helpers grouped under their app (Chrome Helper → Chrome).
    /// Listing them needs no permission.
    static func apps() -> [AudioApp] {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }

        var groups: [String: (name: String, playing: Bool, objects: [AudioObjectID])] = [:]
        for id in ids {
            guard let pid = try? id.read(kAudioProcessPropertyPID, pid_t(0)), pid != me else { continue }
            let bundle = id.readString(kAudioProcessPropertyBundleID) ?? ""
            let playing = ((try? id.read(kAudioProcessPropertyIsRunningOutput, UInt32(0))) ?? 0) != 0
            let owner = NSRunningApplication(processIdentifier: pid)
            // Map helpers to the visible app whose bundle id prefixes theirs
            let app = running.first { !bundle.isEmpty && bundle.hasPrefix($0.bundleIdentifier ?? "\u{0}") }
                ?? (owner?.activationPolicy == .regular ? owner : nil)
            let key = app?.bundleIdentifier ?? (bundle.isEmpty ? "pid.\(pid)" : bundle)
            let name = app?.localizedName ?? owner?.localizedName ?? (bundle.isEmpty ? "PID \(pid)" : bundle)
            var g = groups[key] ?? (name, false, [])
            g.playing = g.playing || playing
            g.objects.append(id)
            groups[key] = g
        }
        return groups.map { AudioApp(id: $0.key, name: $0.value.name, playing: $0.value.playing, objects: $0.value.objects) }
            .sorted { ($0.playing ? 0 : 1, $0.name.lowercased()) < ($1.playing ? 0 : 1, $1.name.lowercased()) }
    }

    /// `appID == nil` taps everything the Mac plays. `onSamples(mono, hostTimeOfFirstSample)` runs on `queue`.
    func start(appID: String?, queue: DispatchQueue, onSamples: @escaping ([Float], UInt64) -> Void) throws {
        stop()
        let desc: CATapDescription
        if let appID {
            guard let app = Self.apps().first(where: { $0.id == appID }) else {
                throw ShowError("Cette app n'utilise pas l'audio pour l'instant : lance la lecture puis réessaie.")
            }
            desc = CATapDescription(stereoMixdownOfProcesses: app.objects)
        } else {
            desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        }
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        try check(AudioHardwareCreateProcessTap(desc, &tapID), "Création du tap audio")

        let fmt = try tapID.read(kAudioTapPropertyFormat, AudioStreamBasicDescription())
        sampleRate = fmt.mSampleRate
        let outDevice = try AudioObjectID(kAudioObjectSystemObject).read(kAudioHardwarePropertyDefaultSystemOutputDevice, AudioObjectID(0))
        guard let outUID = outDevice.readString(kAudioDevicePropertyDeviceUID) else { throw ShowError("Sortie audio introuvable") }
        let agg: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Dropsight Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID), "Création du périphérique agrégé")

        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggID, queue) { _, input, inputTime, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            var mono: [Float] = []
            var channels = 0
            for buf in abl {
                guard let data = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let ch = max(1, Int(buf.mNumberChannels))
                let frames = Int(buf.mDataByteSize) / 4 / ch
                if mono.isEmpty { mono = .init(repeating: 0, count: frames) }
                for f in 0..<min(frames, mono.count) { for c in 0..<ch { mono[f] += data[f * ch + c] } }
                channels += ch
            }
            guard channels > 0, !mono.isEmpty else { return }
            let k = 1 / Float(channels)
            onSamples(mono.map { $0 * k }, inputTime.pointee.mHostTime)
        }, "Callback audio")
        try check(AudioDeviceStart(aggID, ioProc), "Démarrage de la capture")
    }

    func stop() {
        if let p = ioProc {
            AudioDeviceStop(aggID, p)
            AudioDeviceDestroyIOProcID(aggID, p)
        }
        ioProc = nil
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}

/// Host time (mach) → seconds, same clock as CACurrentMediaTime().
func hostSeconds(_ host: UInt64) -> Double { Double(AudioConvertHostTimeToNanos(host)) / 1e9 }
#endif
