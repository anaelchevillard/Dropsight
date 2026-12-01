import Foundation

/// DDP (Distributed Display Protocol) packets, natively supported by WLED on UDP 4048.
public enum DDP {
    public static let port: UInt16 = 4048
    static let maxPayload = 1440   // 480 RGB pixels, fits a 1500-byte MTU

    public static func packets(_ rgb: [UInt8], sequence: UInt8) -> [Data] {
        var out: [Data] = []
        var off = 0
        while off < rgb.count {
            let len = min(maxPayload, rgb.count - off)
            let last = off + len >= rgb.count
            var d = Data([
                0x40 | (last ? 0x01 : 0x00),   // version 1, push flag on the last packet
                sequence & 0x0F,
                0x0B,                           // RGB, 8 bits per channel
                0x01,                           // default output device
                UInt8(off >> 24 & 0xFF), UInt8(off >> 16 & 0xFF), UInt8(off >> 8 & 0xFF), UInt8(off & 0xFF),
                UInt8(len >> 8 & 0xFF), UInt8(len & 0xFF),
            ])
            d.append(contentsOf: rgb[off..<(off + len)])
            out.append(d)
            off += len
        }
        return out
    }
}
