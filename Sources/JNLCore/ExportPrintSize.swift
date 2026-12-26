import Foundation

public enum PrintLengthUnit: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case centimetres, inches

    public var id: String { rawValue }
    /// How many of them are an inch.
    public var perInch: Double { self == .centimetres ? 2.54 : 1 }
}

/// The paper a file is meant for and how finely it will be printed.
///
/// The photo is fitted onto the paper in its own orientation, whole and never
/// enlarged. A scan with too few pixels keeps all it has, and the file says
/// how fine the print will really be.
public struct ExportPrintSize: Codable, Hashable, Sendable {
    public var longSide: Double
    public var shortSide: Double
    public var unit: PrintLengthUnit
    public var pixelsPerInch: Int

    public static let resolutionRange = 72...1_200
    public static let resolutions = [200, 240, 300, 360, 600]
    /// In inches.
    public static let sideRange = 1.0...120.0

    /// The papers most labs offer, longer side first.
    public static func papers(_ unit: PrintLengthUnit) -> [[Double]] {
        switch unit {
        case .centimetres: [[15, 10], [18, 13], [20, 15], [30, 20], [40, 30], [60, 40]]
        case .inches: [[6, 4], [7, 5], [10, 8], [14, 11], [20, 16], [24, 20]]
        }
    }

    public init(longSide: Double = 30, shortSide: Double = 20, unit: PrintLengthUnit = .centimetres, pixelsPerInch: Int = 300) {
        self.longSide = longSide
        self.shortSide = shortSide
        self.unit = unit
        self.pixelsPerInch = pixelsPerInch
    }

    public var normalized: ExportPrintSize {
        func side(_ value: Double, _ fallback: Double) -> Double {
            guard value.isFinite else { return fallback }
            let range = Self.sideRange, scaled = min(range.upperBound, max(range.lowerBound, value / unit.perInch)) * unit.perInch
            return (scaled * 100).rounded() / 100
        }
        let a = side(longSide, 30), b = side(shortSide, 20)
        return ExportPrintSize(longSide: max(a, b), shortSide: min(a, b), unit: unit, pixelsPerInch:
            min(Self.resolutionRange.upperBound, max(Self.resolutionRange.lowerBound, pixelsPerInch)))
    }

    /// The same paper measured in the other unit.
    public func measured(in other: PrintLengthUnit) -> ExportPrintSize {
        guard other != unit else { return self }
        func convert(_ value: Double) -> Double { (value / unit.perInch * other.perInch * 100).rounded() / 100 }
        return ExportPrintSize(longSide: convert(longSide), shortSide: convert(shortSide), unit: other, pixelsPerInch: pixelsPerInch)
    }

    /// The longest edge of a file for this paper.
    public var longEdge: Int { pixels(longSide) }

    private func pixels(_ side: Double) -> Int { max(1, Int((side / unit.perInch * Double(pixelsPerInch)).rounded())) }

    /// The longest edge that fits when the longer side measures `aspect`
    /// times the shorter one.
    func longEdge(aspect: Double) -> Int {
        let longest = Double(pixels(longSide)), byShortSide = Double(pixels(shortSide)) * max(1, aspect)
        return max(1, Int((min(longest, byShortSide) + 1e-6).rounded(.down)))
    }

    /// What a finished file of this size really prints at.
    func resolution(width: Int, height: Int) -> Int {
        let long = Double(max(width, height)) / (longSide / unit.perInch), short = Double(min(width, height)) / (shortSide / unit.perInch)
        return min(pixelsPerInch, max(1, Int(max(long, short).rounded())))
    }
}

/// What the export settings come to for the smallest photo.
public struct ExportPrintCheck: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var pixelsPerInch: Int
    /// How many photos have fewer pixels than the paper asks for.
    public var tooSmall: Int

    public init(width: Int, height: Int, pixelsPerInch: Int, tooSmall: Int) {
        self.width = width
        self.height = height
        self.pixelsPerInch = pixelsPerInch
        self.tooSmall = tooSmall
    }
}

public extension ExportRecipe {
    /// The long edge the finished file may have at most, with its margin.
    /// nil keeps every pixel.
    func longEdgeLimit(width: Double, height: Double, captionLines: Int = 0) -> Int? {
        let recipe = normalized
        guard let print = recipe.printSize else { return recipe.maxLongEdge }
        let sheet = recipe.frame.map { ExportFrameLayout.size(width, height, frame: $0, lines: captionLines) } ?? (width, height)
        let long = max(sheet.0, sheet.1), short = min(sheet.0, sheet.1)
        guard long.isFinite, short > 0 else { return print.longEdge }
        return print.longEdge(aspect: long / short)
    }

    /// What the finished file says about its print size. nil leaves it as it
    /// always was.
    func pixelsPerInch(width: Int, height: Int) -> Int? {
        normalized.printSize?.resolution(width: width, height: height)
    }

    /// The finished files of photos with these sizes, described by the
    /// coarsest one. nil without a paper size.
    func printCheck(_ photos: [(width: Double, height: Double)]) -> ExportPrintCheck? {
        let recipe = normalized
        guard let print = recipe.printSize else { return nil }
        let lines = recipe.frame.map { $0.caption.isEmpty ? 0 : 2 } ?? 0
        let files = photos.filter { $0.width >= 1 && $0.height >= 1 }.map { photo -> ExportPrintCheck in
            let scale = recipe.downscaleFactor(width: photo.width, height: photo.height, captionLines: lines)
            var width = max(1, Int((photo.width * scale).rounded())), height = max(1, Int((photo.height * scale).rounded()))
            if let frame = recipe.frame {
                let sheet = ExportFrameLayout(
                    picture: width, height, frame: frame, lines: lines,
                    longEdge: recipe.longEdgeLimit(width: photo.width, height: photo.height, captionLines: lines)
                )
                (width, height) = (sheet.width, sheet.height)
            }
            let resolution = print.resolution(width: width, height: height)
            return ExportPrintCheck(width: width, height: height, pixelsPerInch: resolution,
                                    tooSmall: resolution < print.pixelsPerInch ? 1 : 0)
        }
        guard var worst = files.min(by: { $0.pixelsPerInch < $1.pixelsPerInch }) else { return nil }
        worst.tooSmall = files.reduce(0) { $0 + $1.tooSmall }
        return worst
    }
}
