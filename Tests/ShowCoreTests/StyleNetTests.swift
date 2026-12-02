import ShowCore
import XCTest

final class StyleNetTests: XCTestCase {
    /// Same values as Essentia's TensorflowInputMusiCNN on 440 Hz + 3 kHz sines (16 kHz, frame 10).
    func testLogMelMatchesEssentia() {
        let x = (0..<16000).map { i -> Float in
            let t = Double(i) / 16000
            return Float(0.3 * sin(2 * .pi * 440 * t) + 0.1 * sin(2 * .pi * 3000 * t))
        }
        let s = StyleNet.logMel(x), f = 10 * 96
        for (m, v) in [(13, 5.6454644), (14, 5.2311192), (12, 4.9364181), (65, 4.1820021), (20, 0.0187300)] {
            XCTAssertEqual(s[f + m], Float(v), accuracy: 1e-3, "mel \(m)")
        }
    }

    func testModelRuns() throws {
        guard let net = StyleNet() else { throw XCTSkip("model files missing") }
        let x = (0..<48000).map { Float(sin(2 * .pi * 55 * Double($0) / 16000)) * ($0 % 8000 < 1500 ? 0.9 : 0.05) }
        let act = try XCTUnwrap(net.activations(samples: x))
        XCTAssertEqual(act.count, 400)
        XCTAssert(act.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    func testStyleMapping() {
        XCTAssertEqual(StyleNet.appStyle(genre: "Hard Techno"), "Trance / Hard")
        XCTAssertEqual(StyleNet.appStyle(genre: "Schranz"), "Trance / Hard")
        XCTAssertEqual(StyleNet.appStyle(genre: "Deep House"), "House")
        XCTAssertEqual(StyleNet.appStyle(genre: "Drum n Bass"), "Drum & Bass")
        XCTAssertEqual(StyleNet.appStyle(genre: "Bassline"), "House")
        XCTAssertNil(StyleNet.appStyle(genre: "Electronic"))
    }
}

final class TrackPrintTests: XCTestCase {
    func testNewTrackOnlyWhenTheSoundStaysDifferent() {
        let a = (0..<1280).map { Float($0 % 2) }, b = (0..<1280).map { Float(($0 + 1) % 2) }
        var tp = TrackPrint(), t = 0.0
        func feed(_ e: [Float], _ n: Int) -> [Double] {
            (0..<n).compactMap { _ in t += 5; return tp.add(e, at: t) ? t : nil }
        }
        XCTAssertEqual(feed(a, 20), [])                  // 100 s of one track
        XCTAssertEqual(feed(b, 1), [])                   // one odd window (a break, a drop) is not enough
        XCTAssertEqual(feed(a, 10), [])
        let found = feed(b, 10)                          // the new track
        XCTAssertEqual(found.count, 1)
        XCTAssertLessThanOrEqual(found[0] - 155, 30)
    }
}
