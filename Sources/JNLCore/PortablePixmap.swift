import Foundation

/// Straight-alpha RGBA8 pixels stored one top-to-bottom row at a time.
/// The transfer function is supplied by the decoder/caller rather than stored
/// in the buffer so the same type can represent WIC sRGB and Core Image data.
public struct RGBA8Image: Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) throws {
        guard width > 0, height > 0, width <= Int.max / height else {
            throw PortablePixmapError.invalidDimensions
        }
        guard pixels.count == width * height * 4 else {
            throw PortablePixmapError.invalidPixelCount
        }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Creates a deterministic nearest-neighbour preview without introducing a
    /// platform image framework. Rows remain in top-left memory order.
    public func resizedToFit(maxDimension: Int) throws -> RGBA8Image {
        guard maxDimension > 0 else { throw PortablePixmapError.invalidDimensions }
        let longest = max(width, height)
        guard longest > maxDimension else { return self }

        let scale = Double(maxDimension) / Double(longest)
        let outputWidth = max(1, Int((Double(width) * scale).rounded()))
        let outputHeight = max(1, Int((Double(height) * scale).rounded()))
        var output = [UInt8](repeating: 0, count: outputWidth * outputHeight * 4)

        for outputY in 0..<outputHeight {
            let sourceY = min(
                height - 1,
                Int((Double(outputY) + 0.5) * Double(height) / Double(outputHeight))
            )
            for outputX in 0..<outputWidth {
                let sourceX = min(
                    width - 1,
                    Int((Double(outputX) + 0.5) * Double(width) / Double(outputWidth))
                )
                let source = (sourceY * width + sourceX) * 4
                let destination = (outputY * outputWidth + outputX) * 4
                output[destination] = pixels[source]
                output[destination + 1] = pixels[source + 1]
                output[destination + 2] = pixels[source + 2]
                output[destination + 3] = pixels[source + 3]
            }
        }
        return try RGBA8Image(width: outputWidth, height: outputHeight, pixels: output)
    }
}

/// Transfer function carried by an RGBA8 buffer. Core Image analysis renders
/// linear sRGB bytes, while WIC and PPM files normally provide encoded sRGB.
public enum RGBA8TransferFunction: String, Codable, Hashable, Sendable {
    case linearSRGB
    case sRGB
}

/// Describes how consecutive RGBA8 rows map to image-space Y. JNL persists
/// apertures in bottom-left coordinates even when a decoder stores its first
/// row at the visual top of the image.
public enum RGBA8RowOrder: String, Codable, Hashable, Sendable {
    case bottomToTop
    case topToBottom
}

public enum PortablePixmapError: Error, Equatable, Sendable {
    case invalidHeader
    case invalidDimensions
    case unsupportedMaximumValue(Int)
    case invalidPixelCount
}

/// A tiny, dependency-free PPM (P6) adapter used to exercise JNLCore with an
/// actual image file on macOS, Linux and Windows. Production RAW/TIFF decoding
/// remains the responsibility of each platform adapter.
public enum PortablePixmap {
    public static func decode(_ data: Data) throws -> RGBA8Image {
        let bytes = [UInt8](data)
        var cursor = 0

        guard nextToken(in: bytes, cursor: &cursor) == "P6",
              let widthToken = nextToken(in: bytes, cursor: &cursor),
              let heightToken = nextToken(in: bytes, cursor: &cursor),
              let maximumToken = nextToken(in: bytes, cursor: &cursor),
              let width = Int(widthToken),
              let height = Int(heightToken),
              let maximum = Int(maximumToken)
        else {
            throw PortablePixmapError.invalidHeader
        }

        guard width > 0, height > 0, width <= Int.max / height else {
            throw PortablePixmapError.invalidDimensions
        }
        guard (1...255).contains(maximum) else {
            throw PortablePixmapError.unsupportedMaximumValue(maximum)
        }
        guard cursor < bytes.count, isWhitespace(bytes[cursor]) else {
            throw PortablePixmapError.invalidHeader
        }

        if bytes[cursor] == 13, cursor + 1 < bytes.count, bytes[cursor + 1] == 10 {
            cursor += 2
        } else {
            cursor += 1
        }

        let pixelCount = width * height
        guard pixelCount <= Int.max / 3,
              bytes.count - cursor == pixelCount * 3
        else {
            throw PortablePixmapError.invalidPixelCount
        }

        var rgba = [UInt8](repeating: 255, count: pixelCount * 4)
        for index in 0..<pixelCount {
            let source = cursor + index * 3
            let destination = index * 4
            if maximum == 255 {
                rgba[destination] = bytes[source]
                rgba[destination + 1] = bytes[source + 1]
                rgba[destination + 2] = bytes[source + 2]
            } else {
                rgba[destination] = scaled(bytes[source], maximum: maximum)
                rgba[destination + 1] = scaled(bytes[source + 1], maximum: maximum)
                rgba[destination + 2] = scaled(bytes[source + 2], maximum: maximum)
            }
        }
        return try RGBA8Image(width: width, height: height, pixels: rgba)
    }

    public static func encode(_ image: RGBA8Image) -> Data {
        var output = Data("P6\n\(image.width) \(image.height)\n255\n".utf8)
        var rgb = [UInt8]()
        rgb.reserveCapacity(image.width * image.height * 3)
        for offset in stride(from: 0, to: image.pixels.count, by: 4) {
            rgb.append(image.pixels[offset])
            rgb.append(image.pixels[offset + 1])
            rgb.append(image.pixels[offset + 2])
        }
        output.append(contentsOf: rgb)
        return output
    }

    private static func nextToken(in bytes: [UInt8], cursor: inout Int) -> String? {
        while cursor < bytes.count {
            if isWhitespace(bytes[cursor]) {
                cursor += 1
            } else if bytes[cursor] == 35 {
                while cursor < bytes.count, bytes[cursor] != 10, bytes[cursor] != 13 {
                    cursor += 1
                }
            } else {
                break
            }
        }

        let start = cursor
        while cursor < bytes.count, !isWhitespace(bytes[cursor]), bytes[cursor] != 35 {
            cursor += 1
        }
        guard cursor > start else { return nil }
        return String(bytes: bytes[start..<cursor], encoding: .ascii)
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 9 || byte == 10 || byte == 11 || byte == 12 || byte == 13 || byte == 32
    }

    private static func scaled(_ value: UInt8, maximum: Int) -> UInt8 {
        // A sample above the declared maximum is invalid input, not a trap.
        UInt8(min(255, (Int(value) * 255 + maximum / 2) / maximum))
    }
}
