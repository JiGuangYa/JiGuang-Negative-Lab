import Foundation

/// How a photo sits on a sheet of printer paper.
public enum PrintFit: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    /// The whole photo, as large as it goes.
    case paper
    /// The whole area inside the margin. What does not fit is cut off.
    case fill

    public var id: Self { self }
}

/// A sheet as the printer driver describes it, in millimetres. The printer
/// cannot reach the outermost edges.
public struct PrinterPaper: Codable, Hashable, Sendable {
    public var width: Double
    public var height: Double
    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double

    public init(width: Double, height: Double, left: Double = 0, top: Double = 0, right: Double = 0, bottom: Double = 0) {
        self.width = width
        self.height = height
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public static let a4 = PrinterPaper(width: 210, height: 297, left: 4.2, top: 4.2, right: 4.2, bottom: 4.2)

    public var isValid: Bool {
        [width, height, left, top, right, bottom].allSatisfy(\.isFinite) && width > 10 && height > 10
            && left >= 0 && top >= 0 && right >= 0 && bottom >= 0 && left + right < width - 5 && top + bottom < height - 5
    }

    /// Where ink can go, at least `margin` from every edge.
    public func area(margin: Double = 0) -> PrintRect {
        let margin = min(max(0, margin), min(width, height) / 2 - 2.5)
        let x = max(left, margin), y = max(top, margin)
        return PrintRect(x: x, y: y, width: width - x - max(right, margin), height: height - y - max(bottom, margin))
    }
}

public struct PhotoPrintSettings: Codable, Hashable, Sendable {
    public var fit: PrintFit = .paper
    /// White around the photo, in millimetres.
    public var margin: Double = 5

    public static let marginRange = 0.0...40.0

    public init(fit: PrintFit = .paper, margin: Double = 5) {
        self.fit = fit
        self.margin = margin
    }

    public var normalized: Self {
        guard margin.isFinite else { return Self(fit: fit) }
        return Self(fit: fit, margin: min(Self.marginRange.upperBound, max(Self.marginRange.lowerBound, margin)))
    }
}

/// Where a picture goes on the paper.
public struct PrintPlacement: Hashable, Sendable {
    /// Turned by a quarter to use more of the paper.
    public let isTurned: Bool
    /// The part of the picture that is printed, as fractions of it, before turning.
    public let crop: PrintRect
    /// On the paper, in millimetres from its top left corner.
    public let rect: PrintRect

    private static let whole = PrintRect(x: 0, y: 0, width: 1, height: 1)

    public static func photo(width: Double, height: Double, on paper: PrinterPaper, _ settings: PhotoPrintSettings) -> Self {
        let settings = settings.normalized
        let area = paper.area(margin: settings.margin)
        guard width > 0, height > 0 else { return Self(isTurned: false, crop: whole, rect: area) }
        // A square photo or square paper gains nothing.
        let turned = (width > height && area.height > area.width) || (width < height && area.height < area.width)
        let size = turned ? (height, width) : (width, height)
        guard settings.fit == .fill else {
            return Self(isTurned: turned, crop: whole, rect: area.fitting(size.0, size.1))
        }
        let box = turned ? (area.height, area.width) : (area.width, area.height)
        let shown = PrintRect(x: 0, y: 0, width: width, height: height).fitting(box.0, box.1)
        return Self(isTurned: turned, crop: PrintRect(x: shown.x / width, y: shown.y / height,
                                                      width: shown.width / width, height: shown.height / height), rect: area)
    }

    /// A finished sheet keeps its size where the printer can reach all of it.
    /// Otherwise it is made smaller, never larger and never cut.
    public static func sheet(width: Double, height: Double, on paper: PrinterPaper) -> (placement: Self, scale: Double) {
        let area = paper.area()
        guard width > 0, height > 0 else { return (Self(isTurned: false, crop: whole, rect: area), 1) }
        func scale(_ width: Double, _ height: Double) -> Double { min(1, area.width / width, area.height / height) }
        let upright = scale(width, height), sideways = scale(height, width)
        let turned = sideways > upright + 0.001, factor = max(upright, sideways)
        let size = turned ? (height * factor, width * factor) : (width * factor, height * factor)
        let rect = PrintRect(x: area.x + (area.width - size.0) / 2, y: area.y + (area.height - size.1) / 2,
                             width: size.0, height: size.1)
        return (Self(isTurned: turned, crop: whole, rect: rect), factor)
    }

    /// Only the pixels that go on the paper, the way round they go.
    public func picture(_ raster: PrintRaster) -> PrintRaster {
        let part = raster.cropped(to: crop)
        return isTurned ? part.turned() : part
    }

    /// The longest side of the whole picture, before cropping, that gives
    /// `pixelsPerInch` on paper.
    public func longEdge(width: Double, height: Double, pixelsPerInch: Double) -> Double {
        guard width > 0, height > 0 else { return 1 }
        let across = (isTurned ? rect.height : rect.width) / 25.4 * pixelsPerInch / crop.width
        return across * max(1, height / width)
    }
}

public extension PrintRaster {
    /// The part inside these fractions, at least one pixel.
    func cropped(to part: PrintRect) -> PrintRaster {
        let left = min(width - 1, max(0, Int((part.x * Double(width)).rounded())))
        let top = min(height - 1, max(0, Int((part.y * Double(height)).rounded())))
        let columns = min(width - left, max(1, Int((part.width * Double(width)).rounded())))
        let rows = min(height - top, max(1, Int((part.height * Double(height)).rounded())))
        guard columns < width || rows < height else { return self }
        var pixels = [UInt8]()
        pixels.reserveCapacity(columns * rows * 4)
        for y in top..<(top + rows) {
            let start = (y * width + left) * 4
            pixels += rgba[start..<(start + columns * 4)]
        }
        return PrintRaster(width: columns, height: rows, rgba: pixels)!
    }

    /// A quarter turn clockwise.
    func turned() -> PrintRaster {
        let (columns, rows) = (width, height)
        let pixels = [UInt8](unsafeUninitializedCapacity: rgba.count) { out, count in
            rgba.withUnsafeBytes { source in
                let from = source.bindMemory(to: UInt32.self)
                let to = UnsafeMutableRawPointer(out.baseAddress!).bindMemory(to: UInt32.self, capacity: columns * rows)
                for y in 0..<rows {
                    for x in 0..<columns { to[x * rows + rows - 1 - y] = from[y * columns + x] }
                }
            }
            count = columns * rows * 4
        }
        return PrintRaster(width: rows, height: columns, rgba: pixels)!
    }
}
