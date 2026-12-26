import Foundation

/// Colour of the board around the picture, with matching caption inks.
public enum FrameMatte: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case white, warmWhite, charcoal

    public var id: String { rawValue }

    /// sRGB-encoded.
    public var paper: RGBValue {
        switch self {
        case .white: RGBValue(red: 1, green: 1, blue: 1)
        case .warmWhite: RGBValue(red: 247.0 / 255, green: 242.0 / 255, blue: 233.0 / 255)
        case .charcoal: RGBValue(red: 28.0 / 255, green: 28.0 / 255, blue: 30.0 / 255)
        }
    }

    public var ink: RGBValue { tone(0.88) }
    public var secondaryInk: RGBValue { tone(0.52) }

    private func tone(_ amount: Double) -> RGBValue {
        let target = self == .charcoal ? 1.0 : 0.0
        func mix(_ value: Double) -> Double { value + (target - value) * amount }
        return RGBValue(red: mix(paper.red), green: mix(paper.green), blue: mix(paper.blue))
    }
}

public enum FrameShape: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    /// The same margin on every side.
    case border
    /// A 4:5 upright sheet.
    case portrait
    case square
    /// A deep lower edge, as on instant film.
    case instant

    public var id: String { rawValue }
}

public enum FrameCaptionField: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case stock, camera, lens, exposure, date, number

    public var id: String { rawValue }
}

/// A gallery margin and a small caption around an exported picture.
public struct ExportFrame: Codable, Hashable, Sendable {
    public var matte: FrameMatte
    public var shape: FrameShape
    /// Margin as a share of the shorter side of the picture.
    public var margin: Double
    public var caption: [FrameCaptionField]

    public static let marginRange = 0.02...0.3
    public static let defaultMargin = 0.08

    public init(matte: FrameMatte = .white, shape: FrameShape = .border, margin: Double = Self.defaultMargin,
                caption: [FrameCaptionField] = [.stock, .camera, .lens, .number]) {
        self.matte = matte
        self.shape = shape
        self.margin = margin
        self.caption = caption
    }

    public var normalized: ExportFrame {
        var value = self
        value.margin = margin.isFinite
            ? min(Self.marginRange.upperBound, max(Self.marginRange.lowerBound, margin)) : Self.defaultMargin
        value.caption = FrameCaptionField.allCases.filter(caption.contains)
        return value
    }

    /// Two lines at most: the film first, then how and where it was exposed.
    /// Fields without a value are left out.
    public func lines(_ values: [FrameCaptionField: String]) -> [FrameCaptionLine] {
        func text(_ field: FrameCaptionField) -> String? {
            guard caption.contains(field) else { return nil }
            let value = values[field]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? nil : value
        }
        let details = [text(.camera), text(.lens), text(.exposure), text(.date), text(.number).map { "№ " + $0 }].compactMap { $0 }
        return [text(.stock).map { FrameCaptionLine(text: $0, isTitle: true) },
                details.isEmpty ? nil : FrameCaptionLine(text: details.joined(separator: "   ·   "), isTitle: false)]
            .compactMap { $0 }
    }
}

public struct FrameCaptionLine: Hashable, Sendable {
    public let text: String
    /// The name of the film, set stronger than the details.
    public let isTitle: Bool

    public init(text: String, isTitle: Bool) {
        self.text = text
        self.isTitle = isTitle
    }
}

/// Where everything sits on the finished sheet, in pixels from the top left.
public struct ExportFrameLayout: Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let pictureX: Int
    public let pictureY: Int
    public let pictureWidth: Int
    public let pictureHeight: Int
    public let fontSize: Double
    /// Baselines of the caption lines.
    public let baselines: [Double]

    /// `longEdge` is the size the sheet was scaled for. The margins absorb
    /// the last pixels, so the file has exactly the requested size.
    public init(picture width: Int, _ height: Int, frame: ExportFrame, lines: Int, longEdge: Int? = nil) {
        let sheet = Sheet(Double(width), Double(height), frame.normalized, lines)
        var w = Int(sheet.width.rounded())
        var h = Int(sheet.height.rounded())
        if let longEdge, abs(max(w, h) - longEdge) <= 3 {
            switch frame.shape {
            case .square: w = longEdge; h = longEdge
            case .portrait: h = longEdge; w = Int((Double(longEdge) * 0.8).rounded())
            case .border, .instant: if w >= h { w = longEdge } else { h = longEdge }
            }
        }
        // Rounding must never push the sheet inside the picture.
        self.width = max(w, width)
        self.height = max(h, height)
        pictureWidth = width
        pictureHeight = height
        pictureX = (self.width - width) / 2
        pictureY = min(self.height - height, Int(sheet.top.rounded()))
        let size = sheet.fontSize
        fontSize = size
        let space = Double(self.height - pictureY - height)
        let block = Self.capHeight * size + Double(max(0, lines - 1)) * Self.lineHeight * size
        // Centred below the picture, but never far from it on a tall sheet.
        let center = frame.shape == .instant ? space * 0.46 : min(space / 2, 2.6 * size + block / 2)
        let first = Double(pictureY + height) + center - block / 2 + Self.capHeight * size
        baselines = (0..<max(0, lines)).map { first + Double($0) * Self.lineHeight * size }
    }

    static let lineHeight = 1.62
    static let capHeight = 0.7

    /// Scale from the full picture to one whose sheet fits `longEdge`.
    static func scale(_ width: Double, _ height: Double, frame: ExportFrame, lines: Int, longEdge: Int) -> Double {
        let sheet = Sheet(width, height, frame.normalized, lines)
        let longest = max(sheet.width, sheet.height)
        guard longest.isFinite, longest > Double(longEdge) else { return 1 }
        return Double(longEdge) / longest
    }

    /// The sheet around a picture of this size, before rounding.
    static func size(_ width: Double, _ height: Double, frame: ExportFrame, lines: Int) -> (Double, Double) {
        let sheet = Sheet(width, height, frame.normalized, lines)
        return (sheet.width, sheet.height)
    }

    private struct Sheet {
        let width, height, top, fontSize: Double

        init(_ w: Double, _ h: Double, _ frame: ExportFrame, _ lines: Int) {
            let short = min(w, h)
            let margin = short * frame.margin
            fontSize = short * 0.028
            let text = lines > 0
                ? fontSize * (ExportFrameLayout.capHeight + Double(lines - 1) * ExportFrameLayout.lineHeight + 3.4) : 0
            switch frame.shape {
            case .border:
                width = w + 2 * margin
                height = h + margin + max(margin, text)
                top = margin
            case .instant:
                width = w + 2 * margin
                height = h + margin + max(margin + short * 0.2, text)
                top = margin
            case .square, .portrait:
                let ratio = frame.shape == .square ? 1 : 0.8
                // Room for the caption, without moving the picture off centre.
                let needed = h + 2 * max(margin, text)
                width = max(w + 2 * margin, needed * ratio)
                height = width / ratio
                top = (height - h) / 2
            }
        }
    }
}

/// The finished sheet apart from the picture itself.
public struct FrameArtwork: Sendable {
    public let layout: ExportFrameLayout
    public let paper: RGBValue
    public let patches: [PixelPatch]

    public init(picture width: Int, _ height: Int, frame: ExportFrame, lines: [FrameCaptionLine], longEdge: Int? = nil,
                text rasterizer: (any TextRasterizer)?) {
        let layout = ExportFrameLayout(picture: width, height, frame: frame, lines: lines.count, longEdge: longEdge)
        self.layout = layout
        paper = frame.matte.paper
        let available = max(1, layout.width - 2 * min(layout.pictureX, Int(layout.fontSize * 2)))
        patches = zip(lines, layout.baselines).compactMap { line, baseline in
            guard let mask = rasterizer?.mask(line.text, size: layout.fontSize, emphasized: line.isTitle, fitting: available)
            else { return nil }
            return PixelPatch(mask, x: (layout.width - mask.width) / 2, y: Int(baseline.rounded()) - mask.ascent,
                              ink: line.isTitle ? frame.matte.ink : frame.matte.secondaryInk, on: frame.matte.paper)
        }
    }

    /// The sheet's own colour at a pixel outside the picture.
    public func color(_ x: Int, _ y: Int) -> RGBValue {
        for patch in patches where patch.contains(x, y) {
            let i = ((y - patch.y) * patch.width + x - patch.x) * 4
            return RGBValue(red: Double(patch.rgba[i]) / 255, green: Double(patch.rgba[i + 1]) / 255,
                            blue: Double(patch.rgba[i + 2]) / 255)
        }
        return paper
    }
}
