import Foundation

public enum ExportFileFormat: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case jpeg
    case tiff

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .tiff: "tif"
        }
    }
}

public enum ExportBitDepth: Int, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case eight = 8
    case sixteen = 16

    public var id: Int { rawValue }
}

public enum ExportColorSpace: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case sRGB
    case displayP3
    case adobeRGB1998

    public var id: String { rawValue }
}

/// A platform-neutral, persistent description of a rendered export.
///
/// macOS and Windows resolve the color space and image encoder locally, while
/// sharing the same recipe in queue documents and tests.
public struct ExportRecipe: Codable, Hashable, Sendable {
    public var format: ExportFileFormat
    public var bitDepth: ExportBitDepth
    public var colorSpace: ExportColorSpace
    public var jpegQuality: Double
    public var filenameSuffix: String
    /// Optional long-edge limit in pixels; nil exports at full resolution.
    /// Optional so queue documents written before 0.17 decode unchanged.
    public var maxLongEdge: Int?

    public static let longEdgeRange = 256...30_000

    /// Common sharing sizes offered by export UIs.
    public static let longEdgePresets = [6_000, 4_096, 3_000, 2_048, 1_600, 1_080]

    public init(
        format: ExportFileFormat = .jpeg,
        bitDepth: ExportBitDepth = .eight,
        colorSpace: ExportColorSpace = .sRGB,
        jpegQuality: Double = 0.95,
        filenameSuffix: String = "-JNL",
        maxLongEdge: Int? = nil
    ) {
        self.format = format
        self.bitDepth = bitDepth
        self.colorSpace = colorSpace
        self.jpegQuality = jpegQuality
        self.filenameSuffix = filenameSuffix
        self.maxLongEdge = maxLongEdge
    }

    /// Scale to apply to an image of the given size, never enlarging.
    public func downscaleFactor(width: Double, height: Double) -> Double {
        guard let limit = normalized.maxLongEdge else { return 1 }
        let longest = max(width, height)
        guard longest.isFinite, longest > Double(limit) else { return 1 }
        return Double(limit) / longest
    }

    public static let standardJPEG = ExportRecipe()

    public static let archivalTIFF = ExportRecipe(
        format: .tiff,
        bitDepth: .sixteen,
        colorSpace: .displayP3,
        jpegQuality: 1,
        filenameSuffix: "-JNL"
    )

    /// Resolves combinations unsupported by common image encoders and makes
    /// free-form values safe to persist and use as filenames.
    public var normalized: ExportRecipe {
        var value = self
        if value.format == .jpeg {
            value.bitDepth = .eight
        }
        value.jpegQuality = min(1, max(0.1, value.jpegQuality.isFinite ? value.jpegQuality : 0.95))
        value.filenameSuffix = Self.sanitizedSuffix(value.filenameSuffix)
        value.maxLongEdge = value.maxLongEdge.map {
            min(Self.longEdgeRange.upperBound, max(Self.longEdgeRange.lowerBound, $0))
        }
        return value
    }

    public var fileExtension: String { format.fileExtension }

    private static func sanitizedSuffix(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let allowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-_ "))
        let safeScalars = trimmed.unicodeScalars.filter(allowed.contains)
        return String(String.UnicodeScalarView(safeScalars)).prefix(48).description
    }
}
