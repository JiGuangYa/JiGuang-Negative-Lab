import Foundation
import JNLCore

typealias RGB = SIMD3<Float>
typealias Pixel = SIMD4<Float>

extension RGB {
    init(_ color: RGBValue) { self.init(Float(color.red), Float(color.green), Float(color.blue)) }
    var value: RGBValue { RGBValue(red: Double(x), green: Double(y), blue: Double(z)) }
    var luma: Float { x * 0.2126 + y * 0.7152 + z * 0.0722 }
    var bounded: RGB { clamped(lowerBound: .zero, upperBound: .one) }
}

struct Matrix: Sendable {
    let r, g, b: RGB
    func apply(_ v: RGB) -> RGB { r * v.x + g * v.y + b * v.z }
}

/// All profiles share a D65 white. Do not clip to the working gamut on
/// input: a Display P3 primary can have negative linear sRGB components.
public enum RGBColor {
    public static func decode(_ x: Float, space: ExportColorSpace = .sRGB) -> Float {
        if space == .adobeRGB1998 { return gamma(x, exponent: 563 / 256) }
        let a = abs(x)
        return a <= 0.04045 ? x / 12.92 : copysign(pow((a + 0.055) / 1.055, 2.4), x)
    }

    public static func gamma(_ x: Float, exponent: Float) -> Float {
        copysign(pow(abs(x), exponent), x)
    }

    public static func encode(_ x: Float, space: ExportColorSpace = .sRGB) -> Float {
        if space == .adobeRGB1998 { return gamma(x, exponent: 256 / 563) }
        let a = abs(x)
        return a <= 0.0031308 ? x * 12.92 : copysign(1.055 * pow(a, 1 / 2.4) - 0.055, x)
    }

    public static func linearSRGB(_ rgb: SIMD3<Float>, from space: ExportColorSpace) -> SIMD3<Float> {
        switch space {
        case .sRGB: rgb
        case .displayP3:
            RGB(
                1.2249402 * rgb.x - 0.2249402 * rgb.y, -0.042057 * rgb.x + 1.042057 * rgb.y,
                -0.0196376 * rgb.x - 0.078636 * rgb.y + 1.0982736 * rgb.z)
        case .adobeRGB1998:
            RGB(1.398283 * rgb.x - 0.398283 * rgb.y, rgb.y, -0.042938 * rgb.y + 1.042938 * rgb.z)
        }
    }

    public static func fromLinearSRGB(_ c: SIMD3<Float>, to space: ExportColorSpace) -> SIMD3<Float> {
        switch space {
        case .sRGB: c
        case .displayP3:
            RGB(
                0.822462 * c.x + 0.177538 * c.y, 0.0331942 * c.x + 0.9668058 * c.y,
                0.0170826 * c.x + 0.0723974 * c.y + 0.91052 * c.z)
        case .adobeRGB1998:
            RGB(0.715163 * c.x + 0.284837 * c.y, c.y, 0.04117 * c.y + 0.95883 * c.z)
        }
    }
}

extension LinearImage {
    public init(
        _ image: RGBA8Image, encodedIn space: ExportColorSpace = .sRGB,
        alphaIsInfrared: Bool = false
    ) throws {
        guard image.width > 0, image.height > 0, image.width <= Int.max / 16 / image.height,
            image.pixels.count == image.width * image.height * 4
        else { throw RenderError.invalidImage }
        let table = (0...255).map { RGBColor.decode(Float($0) / 255, space: space) }
        let bytes = image.pixels
        let pixels = stride(from: 0, to: bytes.count, by: 4).map { i in
            let c = RGB(table[Int(bytes[i])], table[Int(bytes[i + 1])], table[Int(bytes[i + 2])])
            return Pixel(RGBColor.linearSRGB(c, from: space), 1)
        }
        let ir = alphaIsInfrared ? stride(from: 3, to: bytes.count, by: 4).map { Float(bytes[$0]) / 255 } : nil
        try self.init(width: image.width, height: image.height, pixels: pixels, infrared: ir)
    }

    /// P6 uses encoded sRGB and top-first rows. PF/Pf files carry bottom-first
    /// linear RGB/grey. The sign of the scale specifies byte order.
    public static func readPixmap(_ data: Data) throws -> Self {
        if data.starts(with: "P6".utf8) { return try Self(PortablePixmap.decode(data)) }
        var cursor = data.startIndex
        func line() throws -> String {
            while let end = data[cursor...].firstIndex(of: 10) {
                let s = String(decoding: data[cursor..<end], as: UTF8.self).trimmingCharacters(
                    in: .whitespacesAndNewlines)
                cursor = end + 1
                if !s.hasPrefix("#") && !s.isEmpty { return s }
            }
            throw RenderError.invalidFile
        }
        let kind = try line()
        let size = try line().split(whereSeparator: { $0.isWhitespace })
        let channels = kind == "PF" ? 3 : 1
        guard kind == "PF" || kind == "Pf", size.count == 2, let w = Int(size[0]), let h = Int(size[1]),
            w > 0, h > 0, w <= Int.max / 16 / h, let scale = Float(try line()), scale.isFinite, scale != 0,
            data.endIndex - cursor == w * h * channels * 4
        else { throw RenderError.invalidFile }
        let pixels = data[cursor...].withUnsafeBytes { bytes in
            (0..<(w * h)).map { i -> Pixel in
                let j = ((h - 1 - i / w) * w + i % w) * channels
                func sample(_ c: Int) -> Float {
                    let bits = bytes.loadUnaligned(fromByteOffset: (j + c) * 4, as: UInt32.self)
                    return Float(bitPattern: scale < 0 ? UInt32(littleEndian: bits) : UInt32(bigEndian: bits))
                        * abs(scale)
                }
                return Pixel(channels == 3 ? RGB(sample(0), sample(1), sample(2)) : RGB(repeating: sample(0)), 1)
            }
        }
        return try Self(width: w, height: h, pixels: pixels)
    }
}
