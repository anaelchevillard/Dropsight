import Foundation

/// DDP (Distributed Display Protocol), natively supported by WLED on UDP 4048.
public enum DDP {
    public static let port: UInt16 = 4048
    static let maxPayload = 1440   // fits a 1500-byte MTU, divisible by 3 and 4

    /// `pixelOffset` is the first LED of the zone on the controller.
    public static func packets(_ data: [UInt8], sequence: UInt8, rgbw: Bool = false, pixelOffset: Int = 0) -> [Data] {
        var out: [Data] = []
        var off = 0
        let base = pixelOffset * (rgbw ? 4 : 3)
        while off < data.count {
            let len = min(maxPayload, data.count - off)
            let last = off + len >= data.count
            let o = base + off
            var d = Data([
                0x40 | (last ? 0x01 : 0x00),   // version 1, push flag on the last packet
                sequence & 0x0F,
                rgbw ? 0x1B : 0x0B,             // RGB(W), 8 bits per channel
                0x01,                           // default output device
                UInt8(o >> 24 & 0xFF), UInt8(o >> 16 & 0xFF), UInt8(o >> 8 & 0xFF), UInt8(o & 0xFF),
                UInt8(len >> 8 & 0xFF), UInt8(len & 0xFF),
            ])
            d.append(contentsOf: data[off..<(off + len)])
            out.append(d)
            off += len
        }
        return out
    }
}

/// Art-Net 4 ArtDmx (UDP 6454).
public enum ArtNet {
    public static let port: UInt16 = 6454

    public static func dmx(universe: Int, sequence: UInt8, data: [UInt8]) -> Data {
        var len = min(512, max(2, data.count))
        len += len % 2
        var d = Data("Art-Net".utf8)
        d.append(contentsOf: [0, 0x00, 0x50, 0, 14, sequence, 0,
                              UInt8(universe & 0xFF), UInt8(universe >> 8 & 0x7F),
                              UInt8(len >> 8), UInt8(len & 0xFF)])
        var payload = Array(data.prefix(len))
        payload += [UInt8](repeating: 0, count: len - payload.count)
        d.append(contentsOf: payload)
        return d
    }
}

/// sACN / ANSI E1.31 data packet (UDP 5568), 512 slots.
public enum SACN {
    public static let port: UInt16 = 5568

    public static func dmx(universe: Int, sequence: UInt8, data: [UInt8], cid: UUID, source: String = "wLED Music Show") -> Data {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        var d = Data()
        // Root layer
        d.append(contentsOf: u16(0x0010) + u16(0))
        d.append(contentsOf: [0x41, 0x53, 0x43, 0x2D, 0x45, 0x31, 0x2E, 0x31, 0x37, 0x00, 0x00, 0x00])
        d.append(contentsOf: u16(0x7000 | (638 - 16)) + [0, 0, 0, 4])
        d.append(contentsOf: withUnsafeBytes(of: cid.uuid) { Array($0) })
        // Framing layer
        d.append(contentsOf: u16(0x7000 | (638 - 38)) + [0, 0, 0, 2])
        var name = Array(source.utf8.prefix(63)); name += [UInt8](repeating: 0, count: 64 - name.count)
        d.append(contentsOf: name)
        d.append(contentsOf: [100] + u16(0) + [sequence, 0] + u16(universe))
        // DMP layer
        d.append(contentsOf: u16(0x7000 | (638 - 115)) + [0x02, 0xA1] + u16(0) + u16(1) + u16(513) + [0])
        var slots = Array(data.prefix(512)); slots += [UInt8](repeating: 0, count: 512 - slots.count)
        d.append(contentsOf: slots)
        return d
    }
}

/// WLED Sound Reactive "audio sync" v2 packet (UDP 11988, multicast 239.0.0.1):
/// lets WLED's own audio-reactive effects follow the Mac's analysis.
public enum WLEDAudioSync {
    public static let port: UInt16 = 11988
    public static let group = "239.0.0.1"

    public static func packet(_ s: MusicState, counter: UInt8, peak: Bool) -> Data {
        var d = Data("00002".utf8)
        d.append(contentsOf: [0, 0, 0])                                  // \0 + 2 padding bytes
        func f32(_ v: Float) { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        f32(s.level * 255)                                               // sampleRaw
        f32(s.level * 255)                                               // sampleSmth
        d.append(contentsOf: [peak ? 1 : 0, counter])
        d.append(contentsOf: s.spectrum.map { UInt8(min(255, max(0, $0 * 255))) })
        d.append(contentsOf: [0, 0])                                     // zero crossings / padding
        f32(s.level * 4096)                                              // FFT_Magnitude
        f32(200 * pow(40, s.centroid))                                   // FFT_MajorPeak (Hz)
        return d
    }
}

/// Minimal OSC 1.0 message parser (address + int/float/string args as Float).
public enum OSC {
    public static func parse(_ data: Data) -> (address: String, args: [Float])? {
        let b = [UInt8](data)
        func string(at i: inout Int) -> String? {
            guard let end = b[i...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: b[i..<end], as: UTF8.self)
            i = (end + 4) & ~3
            return s
        }
        var i = 0
        guard let addr = string(at: &i), addr.hasPrefix("/") else { return nil }
        guard i < b.count, let tags = string(at: &i), tags.hasPrefix(",") else { return (addr, []) }
        var args: [Float] = []
        for tag in tags.dropFirst() {
            switch tag {
            case "i", "f":
                guard i + 4 <= b.count else { return nil }
                let raw = UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
                args.append(tag == "i" ? Float(Int32(bitPattern: raw)) : Float(bitPattern: raw))
                i += 4
            case "s":
                _ = string(at: &i)
            case "T": args.append(1)
            case "F": args.append(0)
            default: return (addr, args)
            }
        }
        return (addr, args)
    }
}
