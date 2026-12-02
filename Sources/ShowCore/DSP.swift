import Foundation

/// Plain-Swift versions of the few Accelerate routines the analysis uses, giving the same numbers (checked against
/// vDSP in DSPTests). On macOS the analysis still calls Accelerate; on Linux and Windows the vDSP names below map here.
enum PortableDSP {
    /// Real FFT of 2·`half` samples given as vDSP_ctoz leaves them (even samples in `re`, odd in `im`), in place,
    /// with vDSP_fft_zrip's output: 2× the DFT, DC in re[0] and Nyquist in im[0].
    final class RealFFT {
        let half: Int
        private let cosT: [Float], sinT: [Float]       // e^{-2πik/N}, N = 2·half, for k < half
        private let bitrev: [Int]

        init(log2n: Int) {
            let n = 1 << log2n
            half = n / 2
            cosT = (0..<half).map { Float(cos(-2 * Double.pi * Double($0) / Double(n))) }
            sinT = (0..<half).map { Float(sin(-2 * Double.pi * Double($0) / Double(n))) }
            let bits = log2n - 1
            bitrev = (0..<half).map { i in (0..<bits).reduce(0) { $0 << 1 | (i >> $1 & 1) } }
        }

        func forward(_ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>) {
            let m = half
            guard m > 1 else { return }
            // complex FFT of z[k] = x[2k] + i·x[2k+1], size m (radix 2, twiddles of size m = every 2nd of size 2m)
            for i in 0..<m where bitrev[i] > i { swap(&re[i], &re[bitrev[i]]); swap(&im[i], &im[bitrev[i]]) }
            var len = 2
            while len <= m {
                let step = 2 * m / len
                for s in stride(from: 0, to: m, by: len) {
                    for j in 0..<(len / 2) {
                        let wr = cosT[j * step], wi = sinT[j * step]
                        let a = s + j, b = a + len / 2
                        let tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr
                        re[b] = re[a] - tr; im[b] = im[a] - ti
                        re[a] += tr; im[a] += ti
                    }
                }
                len *= 2
            }
            // split into the real signal's spectrum: X[k] = (Z[k] + Z*[m-k])/2 - i·W^k (Z[k] - Z*[m-k])/2, then ×2
            let r0 = re[0], i0 = im[0]
            re[0] = 2 * (r0 + i0); im[0] = 2 * (r0 - i0)
            for k in 1...(m / 2) {
                let j = m - k
                let ar = re[k], ai = im[k], br = re[j], bi = im[j]
                let er = ar + br, ei = ai - bi           // Z[k] + Z*[j]
                let dr = ar - br, di = ai + bi           // Z[k] - Z*[j]
                // -i·W^k·d, with W^k = c + i·s
                let c = cosT[k], s = sinT[k]
                let tr = c * di + s * dr, ti = -(c * dr - s * di)
                re[k] = er + tr; im[k] = ei + ti
                if j != k {
                    // same for j: W^j = -c + i·s (W^{m-k} = -conj(W^k))
                    let er2 = br + ar, ei2 = bi - ai, dr2 = br - ar, di2 = bi + ai
                    let tr2 = -c * di2 + s * dr2, ti2 = -(-c * dr2 - s * di2)
                    re[j] = er2 + tr2; im[j] = ei2 + ti2
                }
            }
        }
    }

    /// Periodic Hann window, as vDSP's `.hanningDenormalized`.
    static func hann(_ n: Int) -> [Float] { (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) } }

    /// Cascaded biquads, coefficients [b0, b1, b2, a1, a2] per section, as vDSP.Biquad (state kept between calls).
    struct Biquad {
        let c: [Double]
        var s: [Double]          // x1, x2, y1, y2 per section

        init(_ coefficients: [Double]) { c = coefficients; s = .init(repeating: 0, count: coefficients.count / 5 * 4) }

        mutating func apply(_ x: [Float]) -> [Float] {
            var y = x.map(Double.init)
            for k in 0..<(c.count / 5) {
                let b0 = c[5 * k], b1 = c[5 * k + 1], b2 = c[5 * k + 2], a1 = c[5 * k + 3], a2 = c[5 * k + 4]
                var x1 = s[4 * k], x2 = s[4 * k + 1], y1 = s[4 * k + 2], y2 = s[4 * k + 3]
                for i in y.indices {
                    let v = y[i], out = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                    x2 = x1; x1 = v; y2 = y1; y1 = out
                    y[i] = out
                }
                s[4 * k] = x1; s[4 * k + 1] = x2; s[4 * k + 2] = y1; s[4 * k + 3] = y2
            }
            return y.map(Float.init)
        }
    }

    /// Band-limited resampling of mono audio (windowed sinc, 16 zero crossings), for platforms without AVAudioConverter.
    static func resample(_ x: [Float], from sr: Double, to out: Double) -> [Float] {
        guard sr != out, !x.isEmpty else { return x }
        let ratio = out / sr, cutoff = min(1, ratio), zeros = 16
        let count = Int(Double(x.count) * ratio), reach = Double(zeros) / cutoff
        var y = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / ratio
            let lo = max(0, Int((t - reach).rounded(.up))), hi = min(x.count - 1, Int((t + reach).rounded(.down)))
            guard lo <= hi else { continue }
            var acc = 0.0
            for j in lo...hi {
                let d = (Double(j) - t) * cutoff
                let sinc = d == 0 ? 1 : sin(Double.pi * d) / (Double.pi * d)
                let w = 0.5 + 0.5 * cos(Double.pi * d / Double(zeros))     // Hann over ±zeros crossings
                acc += Double(x[j]) * sinc * w
            }
            y[i] = Float(acc * cutoff)
        }
        return y
    }
}

#if !canImport(Accelerate)
// The vDSP names the analysis calls, backed by PortableDSP.
typealias vDSP_Length = UInt
typealias vDSP_Stride = Int
typealias FFTSetup = PortableDSP.RealFFT
typealias FFTRadix = Int32
typealias FFTDirection = Int32
let kFFTRadix2: Int32 = 0
let FFT_FORWARD: Int32 = 1

struct DSPComplex { var real: Float; var imag: Float }
struct DSPSplitComplex {
    var realp: UnsafeMutablePointer<Float>
    var imagp: UnsafeMutablePointer<Float>
}

func vDSP_create_fftsetup(_ log2n: vDSP_Length, _ radix: FFTRadix) -> FFTSetup? { PortableDSP.RealFFT(log2n: Int(log2n)) }
func vDSP_destroy_fftsetup(_ setup: FFTSetup?) {}

func vDSP_ctoz(_ c: UnsafePointer<DSPComplex>, _ ic: vDSP_Stride, _ z: UnsafePointer<DSPSplitComplex>, _ iz: vDSP_Stride, _ n: vDSP_Length) {
    let z = z.pointee
    for k in 0..<Int(n) { z.realp[k] = c[k].real; z.imagp[k] = c[k].imag }
}

func vDSP_fft_zrip(_ setup: FFTSetup, _ z: UnsafePointer<DSPSplitComplex>, _ iz: vDSP_Stride, _ log2n: vDSP_Length, _ dir: FFTDirection) {
    setup.forward(z.pointee.realp, z.pointee.imagp)
}

func vDSP_zvabs(_ z: UnsafePointer<DSPSplitComplex>, _ iz: vDSP_Stride, _ out: UnsafeMutablePointer<Float>, _ io: vDSP_Stride, _ n: vDSP_Length) {
    let z = z.pointee
    for k in 0..<Int(n) { out[k] = (z.realp[k] * z.realp[k] + z.imagp[k] * z.imagp[k]).squareRoot() }
}

func vDSP_dotpr(_ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>, _ ib: vDSP_Stride, _ out: UnsafeMutablePointer<Float>, _ n: vDSP_Length) {
    var s: Float = 0
    for i in 0..<Int(n) { s += a[i] * b[i] }
    out.pointee = s
}

/// C (m×n) = A (m×p) · B (p×n), row-major.
func vDSP_mmul(_ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>, _ ib: vDSP_Stride,
               _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ m: vDSP_Length, _ n: vDSP_Length, _ p: vDSP_Length) {
    let m = Int(m), n = Int(n), p = Int(p)
    for i in 0..<m {
        for j in 0..<n { c[i * n + j] = 0 }
        for k in 0..<p where a[i * p + k] != 0 {
            let v = a[i * p + k]
            for j in 0..<n { c[i * n + j] += v * b[k * n + j] }
        }
    }
}

enum vDSP {
    enum WindowSequence { case hanningDenormalized }

    static func window(ofType: Float.Type, usingSequence: WindowSequence, count: Int, isHalfWindow: Bool) -> [Float] {
        PortableDSP.hann(count)
    }

    static func multiply<A: Collection, B: Collection>(_ a: A, _ b: B) -> [Float] where A.Element == Float, B.Element == Float {
        zip(a, b).map { $0 * $1 }
    }

    static func multiply<A: Collection, B: Collection>(_ a: A, _ b: B, result: inout [Float]) where A.Element == Float, B.Element == Float {
        for (i, v) in zip(a, b).enumerated() { result[i] = v.0 * v.1 }
    }

    static func meanSquare<A: Collection>(_ a: A) -> Float where A.Element == Float {
        a.isEmpty ? 0 : a.reduce(0) { $0 + $1 * $1 } / Float(a.count)
    }

    static func rootMeanSquare<A: Collection>(_ a: A) -> Float where A.Element == Float { meanSquare(a).squareRoot() }

    static func indexOfMaximum<A: Collection>(_ a: A) -> (UInt, Float) where A.Element == Float {
        var best = 0, v = -Float.infinity
        for (i, x) in a.enumerated() where x > v { best = i; v = x }
        return (UInt(best), v)
    }

    static func squareMagnitudes(_ z: DSPSplitComplex, result: inout [Float]) {
        for k in result.indices { result[k] = z.realp[k] * z.realp[k] + z.imagp[k] * z.imagp[k] }
    }

    struct FFT<T> {
        let fft: PortableDSP.RealFFT
        init?(log2n: vDSP_Length, radix: Radix, ofType: T.Type) { fft = PortableDSP.RealFFT(log2n: Int(log2n)) }
        func forward(input: DSPSplitComplex, output: inout DSPSplitComplex) {
            if input.realp != output.realp {
                output.realp.update(from: input.realp, count: fft.half); output.imagp.update(from: input.imagp, count: fft.half)
            }
            fft.forward(output.realp, output.imagp)
        }
    }
    enum Radix { case radix2 }

    struct Biquad<T> {
        var b: PortableDSP.Biquad
        init?(coefficients: [Double], channelCount: vDSP_Length, sectionCount: vDSP_Length, ofType: T.Type) {
            b = PortableDSP.Biquad(coefficients)
        }
        mutating func apply(input: [Float]) -> [Float] { b.apply(input) }
    }
}
#endif

#if !canImport(simd)
func simd_length(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }
func simd_distance<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { ((a - b) * (a - b)).sum().squareRoot() }
#endif
