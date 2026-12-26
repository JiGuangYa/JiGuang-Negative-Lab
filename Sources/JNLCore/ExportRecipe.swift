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

/// Whether an export carries the finished creative look or a grading-ready
/// density master. Optional recipe storage keeps old queue documents readable.
public enum ExportRenderMode: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case finished
    case flatMaster

    public var id: String { rawValue }
}

public enum SharpeningTarget: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case screen, glossy, matte
    public var id: String { rawValue }
}

public enum SharpeningStrength: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case low, standard, high
    public var id: String { rawValue }
}

/// Output sharpening for one way of looking at the file.
///
/// Scaling a scan down softens it, and ink spreads on paper. Both renderers
/// apply the same luminance-only unsharp mask to the finished pixels, after
/// scaling and before the gallery margin. Detail at the level of film grain is
/// left alone and halos are limited, so grain does not turn into noise.
public struct ExportSharpening: Codable, Hashable, Sendable {
    public var target: SharpeningTarget
    public var strength: SharpeningStrength

    public init(target: SharpeningTarget = .screen, strength: SharpeningStrength = .standard) {
        self.target = target
        self.strength = strength
    }

    /// Rows and columns the filter reads on each side of a pixel.
    public static let radius = 4
    /// Detail below this, in gamma 2 luminance, is treated as grain.
    public static let grain = 0.008
    /// The most an edge can be lightened or darkened, in gamma 2 luminance.
    public static let limit = 0.14

    /// Standard deviation of the blur, in output pixels. Paper needs more.
    public var sigma: Double {
        switch target {
        case .screen: 0.6
        case .glossy: 0.9
        case .matte: 1.2
        }
    }

    public var amount: Double {
        let base = switch target {
        case .screen: 0.9
        case .glossy: 1.2
        case .matte: 1.5
        }
        return switch strength {
        case .low: base * 0.55
        case .standard: base
        case .high: base * 1.6
        }
    }

    /// Nine symmetric, normalized Gaussian weights.
    public var weights: [Double] {
        let raw = (-Self.radius...Self.radius).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let sum = raw.reduce(0, +)
        return raw.map { $0 / sum }
    }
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
    /// Write rating, label, title and film information as XMP. nil = on.
    public var embedsMetadata: Bool?
    /// Request a single channel only for neutral black-and-white prints.
    public var grayscale: Bool?
    /// Optional `ExportFilenameTemplate`; nil keeps the source filename.
    public var filenameTemplate: String?
    /// Optional gallery margin; nil exports the bare picture.
    public var frame: ExportFrame?
    /// Optional output sharpening; nil writes the pixels as rendered.
    public var sharpening: ExportSharpening?
    /// A flat master intentionally omits creative tone and colour operations.
    /// Missing means the normal finished export for pre-flat-master queues.
    public var renderMode: ExportRenderMode?
    /// Optional paper size and resolution, in place of `maxLongEdge`.
    public var printSize: ExportPrintSize?

    public static let longEdgeRange = 256...30_000

    /// Common sharing sizes offered by export UIs.
    public static let longEdgePresets = [6_000, 4_096, 3_000, 2_048, 1_600, 1_080]

    public init(
        format: ExportFileFormat = .jpeg,
        bitDepth: ExportBitDepth = .eight,
        colorSpace: ExportColorSpace = .sRGB,
        jpegQuality: Double = 0.95,
        filenameSuffix: String = "-JNL",
        maxLongEdge: Int? = nil,
        embedsMetadata: Bool? = nil,
        grayscale: Bool? = nil,
        filenameTemplate: String? = nil,
        frame: ExportFrame? = nil,
        sharpening: ExportSharpening? = nil,
        renderMode: ExportRenderMode? = nil,
        printSize: ExportPrintSize? = nil
    ) {
        self.format = format
        self.bitDepth = bitDepth
        self.colorSpace = colorSpace
        self.jpegQuality = jpegQuality
        self.filenameSuffix = filenameSuffix
        self.maxLongEdge = maxLongEdge
        self.embedsMetadata = embedsMetadata
        self.grayscale = grayscale == true ? true : nil
        self.filenameTemplate = filenameTemplate
        self.frame = frame
        self.sharpening = sharpening
        self.renderMode = renderMode
        self.printSize = printSize
    }

    public var resolvedEmbedsMetadata: Bool { embedsMetadata ?? true }

    /// Scale to apply to an image of the given size, never enlarging. The
    /// limit applies to the finished file, including a gallery margin.
    public func downscaleFactor(width: Double, height: Double, captionLines: Int = 0) -> Double {
        guard let limit = longEdgeLimit(width: width, height: height, captionLines: captionLines) else { return 1 }
        if let frame, width > 0, height > 0 {
            return ExportFrameLayout.scale(width, height, frame: frame, lines: captionLines, longEdge: limit)
        }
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

    /// A grading master that preserves the scan's density range in a wide,
    /// 16-bit TIFF. The suffix makes it hard to confuse with a finished print.
    public static let flatMasterTIFF = ExportRecipe(
        format: .tiff, bitDepth: .sixteen, colorSpace: .adobeRGB1998,
        jpegQuality: 1, filenameSuffix: "-flat", renderMode: .flatMaster
    )

    /// Switches to a quick preset's encoding (format, depth, color space,
    /// quality, suffix and size) while keeping the user's naming template,
    /// metadata choice, margin and sharpening.
    public func adoptingEncoding(of preset: ExportRecipe) -> ExportRecipe {
        var result = preset
        result.filenameTemplate = filenameTemplate
        result.embedsMetadata = embedsMetadata
        result.grayscale = grayscale
        result.frame = frame
        result.sharpening = sharpening
        result.renderMode = renderMode
        return result
    }

    /// Resolves combinations unsupported by common image encoders and makes
    /// free-form values safe to persist and use as filenames.
    public var normalized: ExportRecipe {
        var value = self
        if value.grayscale == false { value.grayscale = nil }
        if value.format == .jpeg {
            value.bitDepth = .eight
        }
        if value.renderMode == .flatMaster {
            value.format = .tiff
            value.bitDepth = .sixteen
            if value.filenameSuffix == "-JNL" || value.filenameSuffix.isEmpty { value.filenameSuffix = "-flat" }
            value.sharpening = nil
            value.grayscale = nil
        }
        value.jpegQuality = min(1, max(0.1, value.jpegQuality.isFinite ? value.jpegQuality : 0.95))
        value.filenameSuffix = Self.sanitizedSuffix(value.filenameSuffix)
        value.printSize = value.printSize?.normalized
        value.maxLongEdge = value.printSize != nil ? nil : value.maxLongEdge.map {
            min(Self.longEdgeRange.upperBound, max(Self.longEdgeRange.lowerBound, $0))
        }
        let template = value.filenameTemplate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        value.filenameTemplate = template.isEmpty ? nil : String(template.prefix(160))
        value.frame = value.frame?.normalized
        return value
    }

    public var fileExtension: String { format.fileExtension }

    /// Grading and looks follow the monochrome conversion. All film edge
    /// tones and the non-white gallery boards contain some colour as well.
    /// Keep the selected RGB space for every ineligible picture.
    public func forOutput(_ adjustments: FilmAdjustments, isConverted: Bool, hasColorLook: Bool) -> Self {
        guard grayscale == true else { return self }
        var result = self
        let a = adjustments.rendered
        if let mono = a.activeMonochrome, mono.print == nil, a.resolvedColorGrading.isNeutral,
           (!hasColorLook || adjustments.pausedSections?.contains(.lut) == true),
           !(isConverted && a.preserveSprockets), (frame?.matte ?? .white) == .white {
            result.colorSpace = .sRGB
        } else {
            result.grayscale = nil
        }
        return result
    }

    public var outputProfile: Data {
        grayscale == true ? ICCProfile.gray : ICCProfile.data(for: colorSpace)
    }

    private static func sanitizedSuffix(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let allowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-_ "))
        let safeScalars = trimmed.unicodeScalars.filter(allowed.contains)
        return String(String.UnicodeScalarView(safeScalars)).prefix(48).description
    }
}

/// Export filename templates such as `{roll}-{seq}-{name}`. Unknown tokens
/// are kept literally so a typo is visible in the preview instead of
/// silently disappearing; every substituted value is made filename-safe.
public enum ExportFilenameTemplate {
    public struct Token: Hashable, Sendable {
        public var key: String
        public var title: String
    }

    public static let tokens: [Token] = [
        Token(key: "name", title: "原文件名"),
        Token(key: "title", title: "标题"),
        Token(key: "caption", title: "说明"),
        Token(key: "roll", title: "胶卷"),
        Token(key: "stock", title: "胶片型号"),
        Token(key: "seq", title: "序号"),
        Token(key: "date", title: "日期"),
        Token(key: "rating", title: "评分"),
        Token(key: "camera", title: "胶片机身"),
        Token(key: "iso", title: "感光度"),
        Token(key: "frame", title: "帧号"),
        Token(key: "shot", title: "拍摄日期"),
        Token(key: "sleeve", title: "底片编号"),
        Token(key: "developer", title: "显影液"),
        Token(key: "push", title: "迫冲")
    ]

    public static func render(_ template: String, values: [String: String]) -> String {
        var output = ""
        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "{",
               let close = template[index...].firstIndex(of: "}") {
                let key = String(template[template.index(after: index)..<close])
                if let value = values[key] {
                    output += sanitizedComponent(value)
                } else {
                    output += String(template[index...close])
                }
                index = template.index(after: close)
            } else {
                output.append(template[index])
                index = template.index(after: index)
            }
        }
        let cleaned = sanitizedComponent(output)
        if !cleaned.isEmpty { return cleaned }
        let name = values["name"].map(sanitizedComponent) ?? ""
        return name.isEmpty ? "JNL" : name
    }

    /// Removes path separators and characters Finder, Windows or SMB shares
    /// reject, collapses whitespace and caps the length.
    public static func sanitizedComponent(_ value: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        let scalars = value.unicodeScalars.map { forbidden.contains($0) ? " " : Character($0) }
        let collapsed = String(scalars)
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let safe = String(collapsed.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        // Windows device names are reserved even with a suffix like ".jpg".
        // Windows applies its device-name rule to the stem even when an
        // extension follows it. A template can contain a literal dot, so
        // inspect only the component before the first dot and trim it the
        // same way Windows does before comparing.
        let stem = safe.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() } ?? ""
        if ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(stem)
            || (["COM", "LPT"].contains(String(stem.prefix(3))) && stem.count == 4 && "123456789¹²³".contains(stem.last!)) {
            return "_" + safe
        }
        return safe
    }
}
