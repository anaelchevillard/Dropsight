import Foundation
@testable import ShowCore
import XCTest

/// Placing the LEDs in the room: ready-made layouts, strips placed by hand, settings saved by older versions.
final class RoomTests: XCTestCase {
    func zones(_ n: Int) -> [Zone] { (0..<n).map { _ in var z = Zone(); z.host = "10.0.0.2"; z.ledCount = 60; return z } }

    func testPresets() {
        let six = zones(6)
        for p in RoomPreset.allCases {
            let z = p.apply(to: six)
            XCTAssertTrue(z.allSatisfy { $0.placed == true }, "\(p)")
            XCTAssertTrue(z.allSatisfy { [$0.start, $0.end].allSatisfy { $0.min() >= 0 && $0.max() <= 1 } }, "\(p): inside the room")
        }
        let round = RoomPreset.perimeter.apply(to: six)
        for (a, b) in zip(round, round.dropFirst()) { XCTAssertEqual(a.end, b.start, "round the walls, end to end") }
        XCTAssertEqual(round.last!.end, round.first!.start, "the loop closes")
        let corners = RoomPreset.corners.apply(to: zones(4))
        XCTAssertTrue(corners.allSatisfy { $0.start.x == $0.end.x && $0.start.y == $0.end.y && $0.end.z > 0.9 }, "vertical")
        XCTAssertEqual(Set(corners.map { [$0.start.x, $0.start.y] }).count, 4, "one per corner")
    }

    /// A strip placed by hand stays where it is when its chain is laid out again (LED count changed).
    func testPlacedStripStays() {
        var chain = zones(1)[0].split(into: 3)
        chain[1].start = SIMD3(0.02, 0.2, 0.1); chain[1].end = SIMD3(0.02, 0.8, 0.1); chain[1].placed = true
        let again = chain.settingLEDs(50, of: chain[0].id)
        XCTAssertEqual(again[1].start, SIMD3(0.02, 0.2, 0.1))
        XCTAssertNotEqual(again[0].start.z, 0.1, "the others keep the ceiling layout")
    }

    /// Zones saved before `placed` existed still load.
    func testOldSettingsLoad() throws {
        var json = String(decoding: try JSONEncoder().encode([Zone()]), as: UTF8.self)
        json = json.replacingOccurrences(of: #","placed":null"#, with: "")
        XCTAssertFalse(json.contains("placed"))
        XCTAssertEqual(try JSONDecoder().decode([Zone].self, from: Data(json.utf8)).count, 1)
    }
}
