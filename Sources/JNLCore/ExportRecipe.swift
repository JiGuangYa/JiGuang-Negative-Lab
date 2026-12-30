import Foundation

public enum ExportPicture: String, CaseIterable, Codable, Sendable {
    case finished, flatMaster
}

public enum ExportFileFormat: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case jpeg
    case tiff
    case avif

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .tiff: "tif"
        case .avif: "avif"
        }
    }
}

public enum ExportBitDepth: Int, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case eight = 8
    /// AVIF's native 10-bit profile. It is intentionally omitted from
    /// `allCases` so legacy TIFF/sequence loops remain 8/16-bit only.
    case ten = 10
    case sixteen = 16

    public static var allCases: [Self] { [.eight, .sixteen] }

    public var id: Int { rawValue }
}

public enum ExportColorSpace: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case sRGB
    case displayP3
    case adobeRGB1998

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
    /// AVIF sample depth. Absent keeps the legacy 8-bit default. The field is
    /// optional so every JPEG, TIFF and older queue document keeps its wire
    /// representation unchanged.
    public var avifBitDepth: Int?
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
    /// Optional paper size and resolution, in place of `maxLongEdge`.
    public var printSize: ExportPrintSize?
    /// Absent for a finished picture, including every pre-master recipe.
    public var picture: ExportPicture? {
        didSet { if picture == .finished { picture = nil } }
    }

    /// Separate flag so existing JPEG, TIFF and flat master recipes retain
    /// their wire representation. Only concrete jobs fix the encoding.
    public var linearDNG: Bool?

    public var isLinearDNG: Bool { linearDNG == true }
    public var isFlatMaster: Bool { picture == .flatMaster && !isLinearDNG }
    public var isNegativeMaster: Bool { isFlatMaster || isLinearDNG }

    /// TIFF tag 270 is technical information, independent of catalogue XMP.
    public var imageDescription: String? {
        isFlatMaster ? "JNL Flat Density. RGB16/65535 = 0.10 + 0.75 * normalized optical density (Dmin/Dmax, calibrated when available). Linear TRC, sRGB primaries." : nil
    }

    public static let longEdgeRange = 256...30_000

    /// Common sharing sizes offered by export UIs.
    public static let longEdgePresets = [6_000, 4_096, 3_000, 2_048, 1_600, 1_080]

    public init(
        format: ExportFileFormat = .jpeg,
        bitDepth: ExportBitDepth = .eight,
        colorSpace: ExportColorSpace = .sRGB,
        jpegQuality: Double = 0.95,
        avifBitDepth: Int? = nil,
        filenameSuffix: String = "-JNL",
        maxLongEdge: Int? = nil,
        embedsMetadata: Bool? = nil,
        grayscale: Bool? = nil,
        filenameTemplate: String? = nil,
        frame: ExportFrame? = nil,
        sharpening: ExportSharpening? = nil,
        printSize: ExportPrintSize? = nil,
        picture: ExportPicture? = nil,
        linearDNG: Bool? = nil
    ) {
        self.format = format
        self.bitDepth = bitDepth
        self.colorSpace = colorSpace
        self.jpegQuality = jpegQuality
        self.avifBitDepth = avifBitDepth == 10 ? 10 : nil
        self.filenameSuffix = filenameSuffix
        self.maxLongEdge = maxLongEdge
        self.embedsMetadata = embedsMetadata
        self.grayscale = grayscale == true ? true : nil
        self.filenameTemplate = filenameTemplate
        self.frame = frame
        self.sharpening = sharpening
        self.printSize = printSize
        self.linearDNG = linearDNG == true ? true : nil
        self.picture = linearDNG != true && picture == .flatMaster ? picture : nil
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
        return result
    }

    /// Resolves combinations unsupported by common image encoders and makes
    /// free-form values safe to persist and use as filenames.
    public var normalized: ExportRecipe {
        var value = normalizedDraft
        if value.isNegativeMaster {
            value.format = .tiff
            value.bitDepth = .sixteen
            value.colorSpace = .sRGB // Primaries only. The transfer curve is identity.
            value.filenameSuffix = value.isLinearDNG ? "-negative" : "-flat"
            value.grayscale = nil
            value.sharpening = nil
            value.frame = nil
        }
        return value
    }

    /// In the sheet and saved plans keep the finished settings behind the
    /// switch. Only a concrete export job bakes in the fixed encoding above.
    public var normalizedDraft: ExportRecipe {
        var value = self
        if value.linearDNG == false { value.linearDNG = nil }
        if value.picture == .finished || value.isLinearDNG { value.picture = nil }
        if value.grayscale == false { value.grayscale = nil }
        if value.format == .jpeg {
            value.bitDepth = .eight
        }
        if value.format != .avif {
            value.avifBitDepth = nil
        } else if value.avifBitDepth != 10 {
            value.avifBitDepth = nil
            value.bitDepth = .eight
        } else {
            value.bitDepth = .eight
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

    public var fileExtension: String { isLinearDNG ? "dng" : format.fileExtension }

    public var resolvedAVIFBitDepth: Int { format == .avif && avifBitDepth == 10 ? 10 : 8 }

    /// Grading and looks follow the monochrome conversion. All film edge
    /// tones and the non-white gallery boards contain some colour as well.
    /// Keep the selected RGB space for every ineligible picture.
    public func forOutput(_ adjustments: FilmAdjustments, isConverted: Bool, hasColorLook: Bool) -> Self {
        if isNegativeMaster { return normalized }
        guard grayscale == true else { return self }
        var result = self
        let a = adjustments.rendered
        if let mono = a.activeMonochrome, mono.print == nil, a.resolvedColorGrading.isNeutral,
           (!hasColorLook || adjustments.pausedSections?.contains(.lut) == true),
           !(isConverted && a.resolvedFilmEdgeChoice != .none), (frame?.matte ?? .white) == .white {
            result.colorSpace = .sRGB
        } else {
            result.grayscale = nil
        }
        return result
    }

    public var outputProfile: Data {
        if isFlatMaster { return ICCProfile.flatDensity }
        return grayscale == true ? ICCProfile.gray : ICCProfile.data(for: colorSpace)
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
        Token(key: "name", title: InterfaceText.localized("原文件名")),
        Token(key: "title", title: InterfaceText.localized("标题")),
        Token(key: "caption", title: InterfaceText.localized("说明")),
        Token(key: "roll", title: InterfaceText.localized("胶卷")),
        Token(key: "stock", title: InterfaceText.localized("胶片型号")),
        Token(key: "seq", title: InterfaceText.localized("序号")),
        Token(key: "date", title: InterfaceText.localized("日期")),
        Token(key: "rating", title: InterfaceText.localized("评分")),
        Token(key: "camera", title: InterfaceText.localized("胶片机身")),
        Token(key: "iso", title: InterfaceText.localized("感光度")),
        Token(key: "frame", title: InterfaceText.localized("帧号")),
        Token(key: "shot", title: InterfaceText.localized("拍摄日期")),
        Token(key: "sleeve", title: InterfaceText.localized("底片编号")),
        Token(key: "developer", title: InterfaceText.localized("显影液")),
        Token(key: "push", title: InterfaceText.localized("迫冲"))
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
