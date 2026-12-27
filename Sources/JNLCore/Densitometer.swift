import Foundation

/// The eleven zones of the Zone System, read from the finished picture. Zone 0
/// is the black and zone X the white of the paper; zone V is middle grey. One
/// zone is a tenth of the lightness scale, so the steps look equally large.
public enum ToneZone {
    public static let count = 11
    public static let names = ["0", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X"]
    /// The luminance at which each zone after the first begins.
    public static let limits: [Double] = (1..<count).map { luminance(lightness: Double($0) * 10 - 5) }

    public static func index(luminance: Double) -> Int { limits.firstIndex { luminance < $0 } ?? count - 1 }

    /// CIE lightness, 0...100.
    public static func lightness(luminance y: Double) -> Double {
        y > 216.0 / 24_389 ? 116 * cbrt(y) - 16 : y * 24_389 / 27
    }

    public static func luminance(lightness: Double) -> Double {
        lightness > 8 ? pow((lightness + 16) / 116, 3) : lightness * 27 / 24_389
    }

    /// Of sRGB values as they are stored, 0...1.
    public static func luminance(_ color: RGBValue) -> Double {
        let linear = color.decodedSRGB
        return 0.2126 * linear.red + 0.7152 * linear.green + 0.0722 * linear.blue
    }

    /// The share of the picture in each zone.
    public static func shares(of picture: PrintRaster) -> [Double] {
        var counts = [Int](repeating: 0, count: count)
        visit(picture) { counts[$1] += 1 }
        let total = Double(picture.width * picture.height)
        return counts.map { Double($0) / total }
    }

    /// An associated-alpha RGBA8 layer that tints everything in `zone`.
    public static func overlay(_ zone: Int, of picture: PrintRaster) -> [UInt8] {
        var layer = [UInt8](repeating: 0, count: picture.width * picture.height * 4)
        let alpha = Int(tintOpacity)
        let color = tint.map { UInt8((Int($0) * alpha + 127) / 255) } + [tintOpacity]
        layer.withUnsafeMutableBufferPointer { output in
            visit(picture) { pixel, index in
                guard index == zone else { return }
                for channel in 0..<4 { output[pixel * 4 + channel] = color[channel] }
            }
        }
        return layer
    }

    public static let tint: [UInt8] = [52, 211, 110]
    public static let tintOpacity: UInt8 = 178

    /// 8-bit values need just one table: luminance adds up from the channels,
    /// so the boundaries can be compared in whole numbers.
    private static func visit(_ picture: PrintRaster, _ body: (Int, Int) -> Void) {
        let scale = 65_536.0
        let linear = (0...255).map { value -> Double in
            let step = Double(value) / 255
            return RGBValue(red: step, green: step, blue: step).decodedSRGB.red
        }
        func table(_ weight: Double) -> [Int32] { linear.map { Int32(($0 * weight * scale).rounded()) } }
        let red = table(0.2126), green = table(0.7152), blue = table(0.0722)
        let bounds = limits.map { Int32(($0 * scale).rounded(.up)) }
        picture.rgba.withUnsafeBufferPointer { bytes in
            for pixel in 0..<(picture.width * picture.height) {
                let i = pixel * 4
                let y = red[Int(bytes[i])] + green[Int(bytes[i + 1])] + blue[Int(bytes[i + 2])]
                var zone = 0
                while zone < bounds.count, y >= bounds[zone] { zone += 1 }
                body(pixel, zone)
            }
        }
    }
}

/// How the untouched scan's channel ceiling should be interpreted for clipping.
public enum ScanClippingMode: String, Codable, Hashable, Sendable {
    case display
    case sensor
    case unavailable
}

/// A small copy of the untouched scan in linear light, the top row first. It
/// answers what the densitometer asks while the pointer moves.
public struct ScanMap: Hashable, Sendable {
    public static let longEdge = 768
    public let width: Int
    public let height: Int
    private let rgba: [Float]
    public let clippingMode: ScanClippingMode
    public let clippingLimits: RGBValue?
    public let clippingMask: [UInt8]?

    public init?(width: Int, height: Int, rgba: [Float], clippingMode: ScanClippingMode = .display, clippingLimits: RGBValue? = nil, clippingMask: [UInt8]? = nil) {
        guard width > 0, height > 0, width <= Int.max / height / 4 else { return nil }
        guard rgba.count == width * height * 4 else { return nil }
        guard clippingMask == nil || clippingMask?.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.rgba = rgba
        self.clippingMode = clippingMode
        self.clippingLimits = clippingLimits
        self.clippingMask = clippingMask
    }

    /// Density of every pixel, the top row first. Where the scan holds nothing
    /// it is as dark as a scan can be.
    var density: [Float] {
        var result = [Float](repeating: 0, count: width * height)
        for i in 0..<result.count {
            let light = 0.25 * rgba[i * 4] + 0.5 * rgba[i * 4 + 1] + 0.25 * rgba[i * 4 + 2]
            result[i] = -log10(light > 0.0002 ? min(light, 4) : 0.0002)
        }
        return result
    }

    /// Red, green, blue and alpha of every pixel, the top row first.
    func withPixels(_ body: (UnsafeBufferPointer<Float>) -> Void) { rgba.withUnsafeBufferPointer(body) }

    /// The light at a point of the frame, whose origin is at the bottom left.
    public func light(at point: NormalizedPoint) -> RGBValue? {
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        let column = min(width - 1, Int(point.x * Double(width)))
        let row = min(height - 1, Int((1 - point.y) * Double(height)))
        var sum = SIMD3<Double>.zero
        var count = 0.0
        for y in max(0, row - 1)...min(height - 1, row + 1) {
            for x in max(0, column - 1)...min(width - 1, column + 1) {
                let i = (y * width + x) * 4
                let light = SIMD3<Double>(Double(rgba[i]), Double(rgba[i + 1]), Double(rgba[i + 2]))
                guard light.x.isFinite, light.y.isFinite, light.z.isFinite else { continue }
                sum += light
                count += 1
            }
        }
        guard count > 0 else { return nil }
        sum /= count
        return RGBValue(red: sum.x, green: sum.y, blue: sum.z)
    }
}

/// What the densitometer says about one spot: the tone it has in the finished
/// picture and how much more light than the clear film it holds back.
public struct DensityReading: Codable, Hashable, Sendable {
    /// The spot in the finished picture, 0...255.
    public var red: Int
    public var green: Int
    public var blue: Int
    /// CIE lightness, 0...100.
    public var lightness: Double
    public var zone: Int
    /// Density above the film base. Missing for a positive scan.
    public var density: RGBValue?

    public init(color: RGBValue, density: RGBValue? = nil) {
        func byte(_ value: Double) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        red = byte(color.red)
        green = byte(color.green)
        blue = byte(color.blue)
        let light = ToneZone.luminance(color)
        lightness = ToneZone.lightness(luminance: light)
        zone = ToneZone.index(luminance: light)
        self.density = density
    }

    /// The mean of the three filters.
    public var meanDensity: Double? { density.map { ($0.red + $0.green + $0.blue) / 3 } }

    /// The mean colour around a point; the origin is at the top left.
    public static func color(of picture: PrintRaster, at point: NormalizedPoint) -> RGBValue {
        let radius = max(1, Int((Double(min(picture.width, picture.height)) * aperture).rounded()))
        let column = min(picture.width - 1, max(0, Int(point.x * Double(picture.width))))
        let row = min(picture.height - 1, max(0, Int(point.y * Double(picture.height))))
        var sum = SIMD3<Double>.zero
        var count = 0.0
        for y in max(0, row - radius)...min(picture.height - 1, row + radius) {
            for x in max(0, column - radius)...min(picture.width - 1, column + radius) {
                let color = picture.color(x, y)
                sum += SIMD3(color.red, color.green, color.blue)
                count += 1
            }
        }
        sum /= count
        return RGBValue(red: sum.x, green: sum.y, blue: sum.z)
    }

    /// Half the side of the measured square, as a share of the short edge.
    private static let aperture = 0.003

    /// Density above the film base for each filter.
    public static func density(base: RGBValue, light: RGBValue) -> RGBValue {
        func density(_ base: Double, _ light: Double) -> Double {
            let floor = DensityDevelopmentProfile.minimumSignal
            return log10(max(base, floor) / max(light, floor))
        }
        return RGBValue(
            red: density(base.red, light.red), green: density(base.green, light.green), blue: density(base.blue, light.blue)
        )
    }

    /// "1.24"; no minus sign in front of a zero.
    public static func label(density: Double) -> String {
        let rounded = (density * 100).rounded() / 100
        return String(format: "%.2f", rounded == 0 ? 0 : rounded)
    }
}
