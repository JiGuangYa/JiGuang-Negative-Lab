import Foundation
import JNLCore

/// Linear interpolation in a precomputed scalar transfer. Out-of-domain
/// extended values take the analytic path in the caller.
struct Curve: Sendable {
    let samples: [Float]
    let scale: Float
    init(_ count: Int = 4096, upper: Float = 1, _ transform: (Float) -> Float) {
        let factor = Float(count) / upper
        scale = factor
        samples = (0...count + 1).map { transform(Float($0) / factor) }
    }

    @inline(__always) func at(_ value: Float) -> Float {
        let t = value * scale
        let i = Int(t)
        return samples[i] + (samples[i + 1] - samples[i]) * (t - Float(i))
    }

    static let encoding = Curve(16384) { RGBColor.encode($0) }
    static let decoding = Curve { RGBColor.decode($0) }
    static let adobe = Curve(65536) { RGBColor.encode($0, space: .adobeRGB1998) }

    static func encode(_ c: RGB) -> RGB {
        func map(_ v: Float) -> Float { (0...1).contains(v) ? encoding.at(v) : RGBColor.encode(v) }
        return RGB(map(c.x), map(c.y), map(c.z))
    }
    static func decode(_ c: RGB) -> RGB {
        func map(_ v: Float) -> Float { (0...1).contains(v) ? decoding.at(v) : RGBColor.decode(v) }
        return RGB(map(c.x), map(c.y), map(c.z))
    }
}

struct Recovery: Sendable {
    let shadows: [RGB]
    let highlights: Curve?
    let power, multiplier, bias, shadowContrast: Float

    init(highlights h: Double, shadows s: Double) {
        let amount = Float(min(1, max(0, -h)))
        let coefficients: [Float] = [
            1, 0.999645, 0.998356, 0.996492, 0.993839, 0.990105, 0.984898,
            0.984551, 0.983361, 0.980362, 0.974354, 0.963929, 0.947558, 0.923774, 0.891479, 0.8503,
            0.800937, 0.745287, 0.686244, 0.627163, 0.571171
        ]
        let i = min(19, Int(amount * 20))
        let a = coefficients[i] + (coefficients[i + 1] - coefficients[i]) * (amount * 20 - Float(i))
        let b = min(0, amount * (0.03 - 0.1 * amount))
        let p = 1 + amount
        multiplier = a
        bias = b
        power = p
        highlights = amount == 0 ? nil : Curve(8192, upper: 2) { a * pow($0, p) + b - $0 }
        let position = Float(min(1, max(-1, s))) * 20 + 20
        let slice = min(39, Int(position))
        let t = position - Float(slice)
        let n = 17 * 17 * 17
        shadows =
            s == 0
            ? []
            : measuredResponses.withUnsafeBytes { data in
                func offset(_ index: Int) -> RGB {
                    func sample(_ j: Int) -> Float {
                        Float(
                            Int16(
                                littleEndian: data.loadUnaligned(
                                    fromByteOffset: (index * 3 + j) * 2, as: Int16.self)))
                    }
                    return RGB(sample(0), sample(1), sample(2))
                }
                return (0..<n).map { k in
                    let left = offset(slice * n + k)
                    let right = offset((slice + 1) * n + k)
                    return (left + (right - left) * t) / 65535
                }
            }
        shadowContrast = 1 + 2 * (shadows.last?.x ?? 0)
    }

    // A tetrahedral interpolant follows the neutral diagonal and the ridges
    // where the identity of the brightest channel changes.
    @inline(__always) func shadowOffset(_ c: RGB) -> RGB {
        let t = c.squareRoot() * 16
        let x = min(Int(t.x), 15)
        let y = min(Int(t.y), 15)
        let z = min(Int(t.z), 15)
        let index = x + y * 17 + z * 289
        let fraction =
            (c * 256 - RGB(Float(x * x), Float(y * y), Float(z * z)))
            / RGB(Float(2 * x + 1), Float(2 * y + 1), Float(2 * z + 1))
        var a = fraction.x
        var b = fraction.y
        var d = fraction.z
        var i = 1
        var j = 17
        var k = 289
        if a < b {
            swap(&a, &b)
            swap(&i, &j)
        }
        if b < d {
            swap(&b, &d)
            swap(&j, &k)
        }
        if a < b {
            swap(&a, &b)
            swap(&i, &j)
        }
        let lo = shadows[index] * (1 - a) + shadows[index + i] * (a - b)
        let hi = shadows[index + i + j] * (b - d) + shadows[index + 307] * d
        return lo + hi
    }

    @inline(__always) func apply(_ input: RGB) -> RGB {
        if highlights == nil && shadows.isEmpty { return input }
        let m = input.max()
        if m <= 0 { return input }
        var result = input
        if !shadows.isEmpty {
            if m <= 1 {
                result += shadowOffset(input.bounded)
            } else {
                result += (input - 0.5) * (2 * shadowOffset((input / m).bounded).max())
            }
        }
        if m > 0.04, let highlights {
            let root = min(1, sqrt(m))
            let t = min(1, (root - 0.2) / 0.6)
            let w = m * root * t * t * (3 - 2 * t) * shadowContrast
            func delta(_ x: Float) -> Float {
                if x <= 0 { return 0 }
                return x <= 2 ? highlights.at(x) : multiplier * pow(x, power) + bias - x
            }
            result += w * RGB(delta(input.x), delta(input.y), delta(input.z))
        }
        return result.clamped(
            lowerBound: input.clamped(lowerBound: RGB(repeating: -.infinity), upperBound: .zero),
            upperBound: RGB(repeating: .infinity))
    }
}

struct GlobalTone: Sendable {
    let exposure, contrast, saturation, offset: Float
    let levels: Curve?
    let temperature: Matrix?
    let recovery: Recovery

    init(_ a: FilmAdjustments) {
        exposure = exp2(Float(a.exposure))
        contrast = Float(1 + a.contrast)
        saturation = Float(1 + a.saturation)
        offset = Float((a.resolvedToneModel == .levelsV1 ? 0 : (a.whites + a.blacks) * 0.035) - a.contrast * 0.5)
        recovery = Recovery(highlights: a.highlights, shadows: a.shadows)
        levels = a.toneLevels.map { tone in
            Curve(16384, upper: 4) { RGBColor.decode(Float(tone.apply(Double($0) - 1))) }
        }
        temperature = a.temperature == 0 && a.tint == 0 ? nil : Self.balance(a.temperature, a.tint)
    }

    static func balance(_ temperature: Double, _ tint: Double) -> Matrix {
        let x = min(40, max(0, temperature / 100 + 20))
        let y = min(20, max(0, tint / 10 + 10))
        let i = min(39, Int(x))
        let j = min(19, Int(y))
        let dx = Float(x - Double(i))
        let dy = Float(y - Double(j))
        return measuredResponses.withUnsafeBytes { bytes in
            func column(_ index: Int, _ c: Int) -> RGB {
                let start = 41 * 17 * 17 * 17 * 6 + index * 36 + c * 12
                func value(_ n: Int) -> Float {
                    Float(
                        bitPattern: UInt32(
                            littleEndian: bytes.loadUnaligned(fromByteOffset: start + n, as: UInt32.self)))
                }
                return RGB(value(0), value(4), value(8))
            }
            let base = i * 21 + j
            func sample(_ c: Int) -> RGB {
                let l = column(base, c) * (1 - dy) + column(base + 1, c) * dy
                let r = column(base + 21, c) * (1 - dy) + column(base + 22, c) * dy
                return l * (1 - dx) + r * dx
            }
            return Matrix(r: sample(0), g: sample(1), b: sample(2))
        }
    }

    @inline(__always) func apply(_ color: RGB) -> RGB {
        var c = recovery.apply(color * exposure)
        let y = c.x * 0.2125 + c.y * 0.7154 + c.z * 0.0721
        c = (y + (c - y) * saturation) * contrast + offset
        if let levels {
            let e = (Curve.encode(c) + 1).clamped(lowerBound: .zero, upperBound: RGB(repeating: 4))
            c = RGB(levels.at(e.x), levels.at(e.y), levels.at(e.z))
        }
        return temperature?.apply(c) ?? c
    }
}
