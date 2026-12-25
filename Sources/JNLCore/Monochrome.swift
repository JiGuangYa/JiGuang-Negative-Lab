import Foundation

/// A coloured filter in front of the lens. Panchromatic film sees its own
/// colour brighter and the opposite one darker.
public enum MonochromeFilter: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case none, yellow, orange, red, green

    public var id: String { rawValue }

    /// Share of red, green and blue light in the picture. Each set adds up
    /// to one, as if the exposure had been corrected for the filter, so a
    /// neutral grey never changes.
    var weights: RGBValue {
        switch self {
        case .none: RGBValue(red: 0.2126, green: 0.7152, blue: 0.0722)
        case .yellow: RGBValue(red: 0.42, green: 0.58, blue: 0)
        case .orange: RGBValue(red: 0.66, green: 0.36, blue: -0.02)
        case .red: RGBValue(red: 1.02, green: 0.04, blue: -0.06)
        case .green: RGBValue(red: 0.08, green: 0.87, blue: 0.05)
        }
    }
}

/// How the finished print is treated in the darkroom.
public enum MonochromeToning: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    /// Selenium works from the shadows up and deepens them slightly, sepia
    /// from the highlights down. Cold is a blue-black paper developer.
    case none, selenium, sepia, cold

    public var id: String { rawValue }
}

/// Black-and-white rendering of a developed picture. Missing in libraries and
/// presets written before 0.26, which stay in colour.
public struct MonochromeSettings: Codable, Hashable, Sendable {
    /// Turning black and white off keeps the other settings for later.
    public var isEnabled: Bool
    public var filter: MonochromeFilter
    public var filterStrength: Double
    public var toning: MonochromeToning
    public var toningStrength: Double
    /// -1 is a cool, 1 a warm paper base.
    public var paperWarmth: Double
    /// Contrast grade of the paper, -1 for grade 00. Missing means grade 2,
    /// which changes nothing.
    public var paperGrade: Double?
    /// Grade of the light tones alone; `paperGrade` is that of the dark ones
    /// then. Missing means one grade for the whole print.
    public var highlightGrade: Double?

    public init(
        isEnabled: Bool = true,
        filter: MonochromeFilter = .none,
        filterStrength: Double = 1,
        toning: MonochromeToning = .none,
        toningStrength: Double = 0.5,
        paperWarmth: Double = 0,
        paperGrade: Double? = nil,
        highlightGrade: Double? = nil
    ) {
        self.isEnabled = isEnabled
        self.filter = filter
        self.filterStrength = filterStrength
        self.toning = toning
        self.toningStrength = toningStrength
        self.paperWarmth = paperWarmth
        self.paperGrade = paperGrade
        self.highlightGrade = highlightGrade
    }

    /// Weights of the three channels in linear light.
    public var weights: RGBValue {
        let amount = Self.unit(filterStrength)
        let plain = MonochromeFilter.none.weights
        let colored = filter.weights
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * amount }
        return RGBValue(red: mix(plain.red, colored.red), green: mix(plain.green, colored.green),
                        blue: mix(plain.blue, colored.blue))
    }

    /// The toning step, or nil when the print stays neutral.
    public var print: MonochromePrint? {
        let result = MonochromePrint(self)
        return result.isNeutral ? nil : result
    }

    static func unit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
}

/// Toning and paper colour of a print, applied to sRGB-encoded values. The
/// GPU kernel and the portable renderer evaluate exactly this:
///
///     y = luma, clamped to 0...1
///     rgb *= 1 - density * (1 - y)²
///     rgb += tint * y * (1 - y) * (balance.0 + balance.1 * y)
///     rgb *= paper
///
/// The tints carry no luma, so toning alone never changes the brightness.
public struct MonochromePrint: Hashable, Sendable {
    public let tint: RGBValue
    public let balance: SIMD2<Double>
    public let density: Double
    public let paper: RGBValue

    init(_ settings: MonochromeSettings) {
        let strength = MonochromeSettings.unit(settings.toningStrength)
        func tint(_ red: Double, _ blue: Double) -> RGBValue {
            RGBValue(red: red * strength, green: -(0.2126 * red + 0.0722 * blue) / 0.7152 * strength, blue: blue * strength)
        }
        switch settings.toning {
        case .none:
            self.tint = RGBValue(red: 0, green: 0, blue: 0)
            balance = SIMD2(0, 0)
            density = 0
        case .selenium:
            self.tint = tint(0.055, 0.050)
            balance = SIMD2(6.75, -6.75)
            density = 0.14 * strength
        case .sepia:
            self.tint = tint(0.13, -0.17)
            balance = SIMD2(1.35, 5.4)
            density = 0
        case .cold:
            self.tint = tint(-0.055, 0.10)
            balance = SIMD2(4, 0)
            density = 0
        }
        let warmth = settings.paperWarmth.isFinite ? min(1, max(-1, settings.paperWarmth)) : 0
        let base = warmth >= 0 ? RGBValue(red: 1, green: 0.955, blue: 0.85) : RGBValue(red: 0.90, green: 0.955, blue: 1)
        func shade(_ value: Double) -> Double { 1 + (value - 1) * abs(warmth) }
        paper = RGBValue(red: shade(base.red), green: shade(base.green), blue: shade(base.blue))
    }

    var isNeutral: Bool {
        density == 0 && [tint.red, tint.green, tint.blue].allSatisfy { $0 == 0 }
            && [paper.red, paper.green, paper.blue].allSatisfy { $0 == 1 }
    }
}
