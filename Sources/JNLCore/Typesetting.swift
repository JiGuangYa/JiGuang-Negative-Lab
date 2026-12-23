import Foundation

/// Coverage of one line of text, rows from the top. The pen starts at the
/// left edge; the baseline runs below row `ascent - 1`.
public struct TextMask: Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let ascent: Int
    public let coverage: [UInt8]

    public init?(width: Int, height: Int, ascent: Int, coverage: [UInt8]) {
        guard width > 0, height > 0, coverage.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.ascent = ascent
        self.coverage = coverage
    }
}

/// Draws a line of text with the interface font of the platform: Core Text on
/// macOS, GDI on Windows. Everything else about a print is shared.
public protocol TextRasterizer: Sendable {
    func mask(_ text: String, size: Double, emphasized: Bool) -> TextMask?
}

public extension TextRasterizer {
    /// The line at `size`, or smaller when it would not fit.
    func mask(_ text: String, size: Double, emphasized: Bool, fitting width: Int) -> TextMask? {
        guard let full = mask(text, size: size, emphasized: emphasized) else { return nil }
        guard full.width > width, width > 0 else { return full }
        let reduced = size * Double(width) / Double(full.width)
        guard let fitted = mask(text, size: reduced * 0.995, emphasized: emphasized) else { return nil }
        return fitted.width <= width ? fitted : mask(text, size: reduced * 0.97, emphasized: emphasized)
    }
}

/// An opaque sRGB raster, rows from the top.
public struct PixelPatch: Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    /// Four bytes per pixel, alpha 255.
    public let rgba: [UInt8]

    public init(x: Int, y: Int, width: Int, height: Int, rgba: [UInt8]) {
        precondition(rgba.count == width * height * 4)
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.rgba = rgba
    }

    /// Text on a plain background, blended the way text is drawn on screen.
    public init(_ mask: TextMask, x: Int, y: Int, ink: RGBValue, on paper: RGBValue) {
        var bytes = [UInt8](repeating: 255, count: mask.width * mask.height * 4)
        for (i, coverage) in mask.coverage.enumerated() {
            let amount = Double(coverage) / 255
            func channel(_ ink: Double, _ paper: Double) -> UInt8 {
                UInt8((min(1, max(0, paper + (ink - paper) * amount)) * 255).rounded())
            }
            bytes[i * 4] = channel(ink.red, paper.red)
            bytes[i * 4 + 1] = channel(ink.green, paper.green)
            bytes[i * 4 + 2] = channel(ink.blue, paper.blue)
        }
        self.init(x: x, y: y, width: mask.width, height: mask.height, rgba: bytes)
    }

    public func contains(_ column: Int, _ row: Int) -> Bool {
        column >= x && column < x + width && row >= y && row < y + height
    }
}
