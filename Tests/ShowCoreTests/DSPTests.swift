#if canImport(Accelerate)
import Accelerate
@testable import ShowCore
import XCTest

/// The plain-Swift DSP used on Linux and Windows must give the same numbers as Accelerate on the Mac.
final class DSPTests: XCTestCase {
    func testRealFFTMatchesVDSP() {
        for log2n in [4, 10, 11] {
            let n = 1 << log2n, half = n / 2
            var g = SystemRandomNumberGenerator()
            let x = (0..<n).map { _ in Float.random(in: -1...1, using: &g) }
            func split(_ x: [Float]) -> ([Float], [Float]) {
                (stride(from: 0, to: n, by: 2).map { x[$0] }, stride(from: 1, to: n, by: 2).map { x[$0] })
            }
            var (re, im) = split(x)
            let fft = vDSP.FFT(log2n: vDSP_Length(log2n), radix: .radix2, ofType: DSPSplitComplex.self)!
            re.withUnsafeMutableBufferPointer { r in
                im.withUnsafeMutableBufferPointer { i in
                    var sc = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    fft.forward(input: sc, output: &sc)
                }
            }
            var (pr, pi) = split(x)
            PortableDSP.RealFFT(log2n: log2n).forward(&pr, &pi)
            for k in 0..<half {
                XCTAssertEqual(pr[k], re[k], accuracy: 1e-3, "re[\(k)] n=\(n)")
                XCTAssertEqual(pi[k], im[k], accuracy: 1e-3, "im[\(k)] n=\(n)")
            }
        }
    }

    func testWindowAndBiquad() {
        let w = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 64, isHalfWindow: false)
        for (a, b) in zip(w, PortableDSP.hann(64)) { XCTAssertEqual(a, b, accuracy: 1e-6) }

        let coef = MusicAnalyzer.kWeighting(sampleRate: 48000)
        var apple = vDSP.Biquad(coefficients: coef, channelCount: 1, sectionCount: 2, ofType: Float.self)!
        var mine = PortableDSP.Biquad(coef)
        let x = (0..<2000).map { Float(sin(Double($0) * 0.05)) + Float($0 % 7) * 0.1 }
        for chunk in [x[..<700], x[700...]] {
            // Accelerate runs the filter in single precision, this one in double: ~1e-4 apart, nothing in LUFS
            for (a, b) in zip(apple.apply(input: Array(chunk)), mine.apply(Array(chunk))) { XCTAssertEqual(a, b, accuracy: 1e-3) }
        }
    }

    func testResampleKeepsATone() {
        let x = (0..<48000).map { Float(sin(2 * Double.pi * 440 * Double($0) / 48000)) }
        let y = PortableDSP.resample(x, from: 48000, to: 22050)
        XCTAssertEqual(y.count, 22050)
        for i in stride(from: 1000, to: 21000, by: 997) {
            XCTAssertEqual(y[i], Float(sin(2 * Double.pi * 440 * Double(i) / 22050)), accuracy: 0.01)
        }
    }
}
#endif
