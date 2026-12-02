import Foundation

func hex(_ v: UInt32) -> RGB {
    RGB(Float((v >> 16) & 0xFF), Float((v >> 8) & 0xFF), Float(v & 0xFF)) / 255
}

func lerp(_ a: RGB, _ b: RGB, _ k: Float) -> RGB { a + (b - a) * k }

func hsv(_ h: Float, _ s: Float, _ v: Float) -> RGB {
    let h6 = (h - floor(h)) * 6
    let c = v * s, x = c * (1 - abs(h6.truncatingRemainder(dividingBy: 2) - 1)), m = v - c
    let rgb: RGB = switch Int(h6) {
    case 0: RGB(c, x, 0)
    case 1: RGB(x, c, 0)
    case 2: RGB(0, c, x)
    case 3: RGB(0, x, c)
    case 4: RGB(x, 0, c)
    default: RGB(c, 0, x)
    }
    return rgb + m
}

/// The same colour turned `deg` degrees round the colour wheel, its saturation times `sat` (LEDs: vivid stays vivid).
func shiftHue(_ c: RGB, _ deg: Float, sat k: Float = 1) -> RGB {
    let mx = max(c.x, c.y, c.z), d = mx - min(c.x, c.y, c.z)
    guard mx > 0, d > 1e-4 else { return c }            // white, grey, black: no hue to turn
    let h6 = mx == c.x ? (c.y - c.z) / d : mx == c.y ? 2 + (c.z - c.x) / d : 4 + (c.x - c.y) / d
    return hsv(h6 / 6 + deg / 360, d / mx * k, mx)
}

// MARK: - OKLCH interpolation (no muddy grey between complementary colors)

private func toLinear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
private func toSRGB(_ c: Float) -> Float { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(max(c, 0), 1 / 2.4) - 0.055 }

func oklab(_ c: RGB) -> SIMD3<Float> {
    let r = toLinear(c.x), g = toLinear(c.y), b = toLinear(c.z)
    let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
}

func fromOklab(_ lab: SIMD3<Float>) -> RGB {
    let l = pow(lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z, 3)
    let m = pow(lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z, 3)
    let s = pow(lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z, 3)
    let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
    let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
    let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
    return RGB(toSRGB(r), toSRGB(g), toSRGB(b)).clamped(lowerBound: .zero, upperBound: RGB(1, 1, 1))
}

/// Interpolates lightness, chroma and hue (shortest way round).
func mixOKLCH(_ a: RGB, _ b: RGB, _ k: Float) -> RGB {
    let la = oklab(a), lb = oklab(b)
    let ca = (la.y * la.y + la.z * la.z).squareRoot(), cb = (lb.y * lb.y + lb.z * lb.z).squareRoot()
    var ha = atan2(la.z, la.y), hb = atan2(lb.z, lb.y)
    if ca < 1e-4 { ha = hb }
    if cb < 1e-4 { hb = ha }
    var dh = hb - ha
    if dh > .pi { dh -= 2 * .pi } else if dh < -.pi { dh += 2 * .pi }
    let L = la.x + (lb.x - la.x) * k, C = ca + (cb - ca) * k, H = ha + dh * k
    return fromOklab(SIMD3(L, C * cos(H), C * sin(H)))
}
