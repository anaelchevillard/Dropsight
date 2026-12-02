import ShowCore
import Carbon
import CoreAudio
import CoreMIDI
import Foundation
import Network

/// Live-desk actions, reachable from the UI, global hotkeys, MIDI pads and OSC.
enum ShowAction: String, CaseIterable, Codable, Identifiable {
    case tap, drop, mega, reset, notDrop, blackout, strobe, freeze, palette, keepLook, flash, auto
    var id: String { rawValue }

    var label: String {
        switch self {
        case .tap: "Tap tempo"
        case .drop: "DROP !"
        case .mega: "Mega drop"
        case .reset: "Tout arrêter"
        case .notDrop: "Pas un drop"
        case .blackout: "Blackout"
        case .strobe: "Strobe (maintenu)"
        case .freeze: "Figer"
        case .palette: "Autres couleurs"
        case .keepLook: "Garder ces couleurs"
        case .flash: "Flash"
        case .auto: "Tout en auto"
        }
    }

    var key: String {
        switch self {
        case .tap: "T"
        case .drop: "D"
        case .mega: "M"
        case .reset: "X"
        case .notDrop: "N"
        case .blackout: "B"
        case .strobe: "S"
        case .freeze: "F"
        case .palette: "P"
        case .keepLook: "K"
        case .flash: "E"
        case .auto: "A"
        }
    }

    /// Carbon virtual key codes (ANSI layout).
    var keyCode: UInt32 {
        switch self {
        case .tap: 17
        case .drop: 2
        case .mega: 46
        case .reset: 7
        case .notDrop: 45
        case .blackout: 11
        case .strobe: 1
        case .freeze: 3
        case .palette: 35
        case .keepLook: 40
        case .flash: 14
        case .auto: 0
        }
    }
}

/// Continuous desk controls (UI sliders and MIDI knobs / faders).
enum Fader: String, CaseIterable, Codable, Identifiable {
    case intensity = "Intensité", darkness = "Obscurité", strobe = "Strobe"
    var id: String { rawValue }
}

/// One-click moods: darkness, profile, brightness, strobe.
enum Ambiance: String, CaseIterable, Identifiable {
    case apero = "Apéro", soiree = "Soirée", after = "After", festival = "Festival"
    var id: String { rawValue }
    var values: (darkness: Double, profile: Profile, brightness: Double, strobe: Double) {
        switch self {
        case .apero: (0.4, .soft, 0.6, 0)
        case .soiree: (0.7, .club, 0.8, 0.5)
        case .after: (0.9, .club, 0.6, 0.3)
        case .festival: (0.6, .festival, 1, 0.9)
        }
    }
}

// MARK: - MIDI

/// Listens to every MIDI source: notes / CCs for pads, MIDI clock for tempo. Callbacks on main.
final class MIDIInput {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var ticks: [Double] = []
    private var tickCount = 0
    private let onNote: (Int) -> Void
    var onCC: ((Int, Int) -> Bool)?      // returns true when a fader took the CC
    private let onClockBeat: (Double, Double) -> Void

    init(onNote: @escaping (Int) -> Void, onClockBeat: @escaping (Double, Double) -> Void) {
        self.onNote = onNote
        self.onClockBeat = onClockBeat
        MIDIClientCreateWithBlock("Dropsight" as CFString, &client) { [weak self] n in
            if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.connectAll() } }
        }
        MIDIInputPortCreateWithProtocol(client, "Dropsight In" as CFString, ._1_0, &port) { [weak self] list, _ in
            // Parse on the CoreMIDI thread, handle on main (all state lives on main)
            var events: [(UInt32, Double)] = []
            for packet in list.unsafeSequence() {
                let ts = packet.pointee.timeStamp
                let t = Double(AudioConvertHostTimeToNanos(ts != 0 ? ts : mach_absolute_time())) / 1e9
                for w in packet.words() { events.append((w, t)) }
            }
            DispatchQueue.main.async { events.forEach { self?.handle($0.0, at: $0.1) } }
        }
        connectAll()
    }

    private func connectAll() {
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            MIDIPortDisconnectSource(port, src)
            MIDIPortConnectSource(port, src, nil)
        }
    }

    private func handle(_ w: UInt32, at t: Double) {
        switch w >> 28 {
        case 0x2:   // MIDI 1.0 channel voice
            let status = (w >> 16) & 0xF0, d1 = Int((w >> 8) & 0x7F), d2 = w & 0x7F
            if status == 0x90, d2 > 0 { onNote(d1) }
            if status == 0xB0, onCC?(d1, Int(d2)) != true, d2 >= 64 { onNote(128 + d1) }
        case 0x1:   // system real-time
            switch (w >> 16) & 0xFF {
            case 0xFA, 0xFC:
                tickCount = 0; ticks.removeAll()
            case 0xF8:
                ticks.append(t)
                if ticks.count > 25 { ticks.removeFirst() }
                if tickCount % 24 == 0, ticks.count >= 2 {
                    let avg = (ticks.last! - ticks.first!) / Double(ticks.count - 1)
                    if avg > 0 { onClockBeat(t, 60 / (avg * 24)) }
                }
                tickCount += 1
            default: break
            }
        default: break
        }
    }

    func stop() {
        MIDIPortDispose(port)
        MIDIClientDispose(client)
    }

    deinit { stop() }
}

// MARK: - OSC

/// OSC over UDP (e.g. TouchOSC: /show/drop, /show/bpm 128). Callback on main.
final class OSCServer {
    private let listener: NWListener
    private let onMessage: (String, [Float]) -> Void

    init(port: UInt16, onMessage: @escaping (String, [Float]) -> Void) throws {
        guard let p = NWEndpoint.Port(rawValue: port) else { throw NWError.posix(.EINVAL) }
        listener = try NWListener(using: .udp, on: p)
        self.onMessage = onMessage
        listener.newConnectionHandler = { [weak self] c in
            c.start(queue: .main)
            self?.receive(c)
        }
        listener.start(queue: .main)
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, let m = Self.parse(data) { self?.onMessage(m.0, m.1) }
            if error == nil { self?.receive(c) }
        }
    }

    static func parse(_ data: Data) -> (String, [Float])? {
        let b = [UInt8](data)
        func string(_ i: inout Int) -> String? {
            guard i < b.count, let end = b[i...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: b[i..<end], as: UTF8.self)
            i = (end + 4) & ~3
            return s
        }
        var i = 0
        guard let addr = string(&i), addr.hasPrefix("/") else { return nil }
        guard let tags = string(&i), tags.hasPrefix(",") else { return (addr, []) }
        var args: [Float] = []
        for tag in tags.dropFirst() {
            switch tag {
            case "i", "f":
                guard i + 4 <= b.count else { return nil }
                let raw = UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
                args.append(tag == "i" ? Float(Int32(bitPattern: raw)) : Float(bitPattern: raw))
                i += 4
            case "s": _ = string(&i)
            case "T": args.append(1)
            case "F": args.append(0)
            default: return (addr, args)
            }
        }
        return (addr, args)
    }

    func stop() { listener.cancel() }

    deinit { stop() }
}

// MARK: - Global hotkeys (⌃⌥ + letter, work even when the app is in the background)

final class HotKeys {
    private static var handler: ((ShowAction) -> Void)?   // Carbon C callback cannot capture
    private var refs: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?

    init(onAction: @escaping (ShowAction) -> Void) {
        Self.handler = onAction
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let all = ShowAction.allCases
            if Int(hk.id) < all.count {
                let a = all[Int(hk.id)]
                DispatchQueue.main.async { HotKeys.handler?(a) }
            }
            return noErr
        }, 1, &spec, nil, &eventHandler)
        for (i, a) in ShowAction.allCases.enumerated() {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(a.keyCode, UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x574C_4544), id: UInt32(i)),
                                GetApplicationEventTarget(), 0, &ref)
            if let ref { refs.append(ref) }
        }
    }

    func stop() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        if let h = eventHandler { RemoveEventHandler(h) }
        eventHandler = nil
        Self.handler = nil
    }

    deinit { stop() }
}
