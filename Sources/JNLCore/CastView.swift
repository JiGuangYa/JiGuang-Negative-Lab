import Foundation

/// The colours a cast is named after, as printers name them.
public enum CastHue: String, CaseIterable, Codable, Hashable, Sendable {
    case red, yellow, green, cyan, blue, magenta

    /// Degrees around the a*b* plane, where red-green runs along a* and
    /// yellow-blue along b*. A weak cast lies near 20, 110, 144, 199, 291 or 325
    /// degrees; the borders are halfway.
    static func named(_ degrees: Double) -> Self {
        switch degrees {
        case 0..<65, 352...: .red
        case 65..<127: .yellow
        case 127..<171: .green
        case 171..<245: .cyan
        case 245..<308: .blue
        default: .magenta
        }
    }
}

/// The mean cast of one part of the tones: a direction, and its distance from
/// grey in whole Lab units. No hue when it rounds to nothing.
public struct ColorCast: Codable, Hashable, Sendable {
    public let hue: CastHue?
    public let amount: Int

    init(red: Double, green: Double, blue: Double) {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (t * 24389 / 27 + 16) / 116 }
        let r = linear(red), g = linear(green), b = linear(blue)
        // The rows add up to one, so that grey has neither a* nor b*.
        let x = f(0.43394 * r + 0.37620 * g + 0.18986 * b)
        let y = f(0.2126 * r + 0.7152 * g + 0.0722 * b)
        let z = f(0.01775 * r + 0.10945 * g + 0.87280 * b)
        let a = 500 * (x - y), yellow = 200 * (y - z)
        amount = Int((a * a + yellow * yellow).squareRoot().rounded())
        let degrees = atan2(yellow, a) * 180 / .pi
        hue = amount == 0 ? nil : CastHue.named(degrees < 0 ? degrees + 360 : degrees)
    }
}

/// What the nearly grey parts of a picture lean to. A part of the tones with
/// too few of them has no reading.
public struct CastReading: Codable, Hashable, Sendable {
    public let shadows: ColorCast?
    public let midtones: ColorCast?
    public let highlights: ColorCast?

    public init(shadows: ColorCast?, midtones: ColorCast?, highlights: ColorCast?) {
        self.shadows = shadows
        self.midtones = midtones
        self.highlights = highlights
    }

    /// False when the picture has too little grey to judge a cast by.
    public var hasGray: Bool { shadows != nil || midtones != nil || highlights != nil }
}

/// Shows faint casts at four times their strength, for looking only. It works
/// on the encoded bytes on screen, as the clipping warning does; the web
/// interface repeats exactly this in `CastView.ts`.
public enum CastView {
    public static let gain = 4.0
    /// Spread of the channels, 0...1. Up to the first a colour is shown at
    /// full gain; from the second on it is a colour of the subject and turns
    /// grey, so that the nearly neutral parts stand out.
    public static let fade = [0.16, 0.32]
    /// The spread up to which a pixel counts as grey with a cast.
    public static let grayLimit = 0.12
    /// Borders and bare paper say nothing about a cast.
    public static let tones = [0.05, 0.35, 0.65, 0.97]
    /// Shares of the picture needed for any reading, and for one of the three.
    public static let shares = [0.02, 0.004]

    @inline(__always)
    public static func boost(red: UInt8, green: UInt8, blue: UInt8) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let r = Double(red), g = Double(green), b = Double(blue)
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let spread = (max(r, g, b) - min(r, g, b)) / 255
        var k = gain * min(1, max(0, (fade[1] - spread) / (fade[1] - fade[0])))
        // One factor for all three channels keeps the hue at the edge.
        for value in [r, g, b] {
            let d = value - y
            if d > 0 { k = min(k, (255 - y) / d) } else if d < 0 { k = min(k, y / -d) }
        }
        func shown(_ value: Double) -> UInt8 { UInt8(min(255, max(0, (y + k * (value - y)).rounded()))) }
        return (shown(r), shown(g), shown(b))
    }

    /// An RGBA8 picture to lay over the original, in the same colour space.
    /// Transparent parts stay as they are. Empty for sizes that do not fit.
    public static func render(
        rgba: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int
    ) -> (pixels: [UInt8], reading: CastReading) {
        let empty: () -> (pixels: [UInt8], reading: CastReading) = {
            ([], CastReading(shadows: nil, midtones: nil, highlights: nil))
        }
        guard width > 0, height > 0, width <= Int.max / 4 else { return empty() }
        let minimumRowBytes = width * 4
        guard height <= Int.max / minimumRowBytes, rowBytes >= minimumRowBytes,
              height == 1 || rowBytes <= (Int.max - minimumRowBytes) / (height - 1) else { return empty() }
        let required = rowBytes * (height - 1) + minimumRowBytes
        guard rgba.count >= required else {
            return ([], CastReading(shadows: nil, midtones: nil, highlights: nil))
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var sums = [Double](repeating: 0, count: 9), counts = [0, 0, 0], total = 0
        pixels.withUnsafeMutableBufferPointer { output in
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * rowBytes + x * 4, o = (y * width + x) * 4
                    guard rgba[i + 3] == 255 else { continue }
                    let red = rgba[i], green = rgba[i + 1], blue = rgba[i + 2]
                    let shown = boost(red: red, green: green, blue: blue)
                    (output[o], output[o + 1], output[o + 2], output[o + 3]) = (shown.red, shown.green, shown.blue, 255)
                    total += 1
                    guard Double(max(red, green, blue) - min(red, green, blue)) <= grayLimit * 255 else { continue }
                    let luma = (0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)) / 255
                    guard luma >= tones[0], luma < tones[3] else { continue }
                    let band = luma < tones[1] ? 0 : luma < tones[2] ? 1 : 2
                    counts[band] += 1
                    sums[band * 3] += Double(red)
                    sums[band * 3 + 1] += Double(green)
                    sums[band * 3 + 2] += Double(blue)
                }
            }
        }
        let enough = Double(counts.reduce(0, +)) >= shares[0] * Double(max(1, total))
        func cast(_ band: Int) -> ColorCast? {
            guard enough, Double(counts[band]) >= shares[1] * Double(total), counts[band] > 0 else { return nil }
            let n = Double(counts[band]) * 255
            return ColorCast(red: sums[band * 3] / n, green: sums[band * 3 + 1] / n, blue: sums[band * 3 + 2] / n)
        }
        return (pixels, CastReading(shadows: cast(0), midtones: cast(1), highlights: cast(2)))
    }
}
