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
        let net = try XCTUnwrap(StyleNet())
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
