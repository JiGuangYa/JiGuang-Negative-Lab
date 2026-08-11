import Foundation

public enum TonalRange: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case shadows
    case midtones
    case highlights

    public var id: String { rawValue }
}

public struct TonalColorAdjustment: Codable, Hashable, Sendable {
    public var hueDegrees: Double
    public var amount: Double

    public init(hueDegrees: Double = 0, amount: Double = 0) {
        self.hueDegrees = hueDegrees
        self.amount = amount
    }

    public static let neutral = TonalColorAdjustment()

    public var clamped: TonalColorAdjustment {
        TonalColorAdjustment(
            hueDegrees: hueDegrees.isFinite
                ? hueDegrees.truncatingRemainder(dividingBy: 360) + (hueDegrees < 0 ? 360 : 0)
                : 0,
            amount: min(1, max(0, amount.isFinite ? amount : 0))
        )
    }
}

public struct ThreeWayColorGrading: Codable, Hashable, Sendable {
    public var shadows: TonalColorAdjustment
    public var midtones: TonalColorAdjustment
    public var highlights: TonalColorAdjustment

    public init(
        shadows: TonalColorAdjustment = .neutral,
        midtones: TonalColorAdjustment = .neutral,
        highlights: TonalColorAdjustment = .neutral
    ) {
        self.shadows = shadows
        self.midtones = midtones
        self.highlights = highlights
    }

    public static let neutral = ThreeWayColorGrading()

    public var isNeutral: Bool {
        shadows.amount == 0 && midtones.amount == 0 && highlights.amount == 0
    }

    public subscript(range: TonalRange) -> TonalColorAdjustment {
        get {
            switch range {
            case .shadows: shadows
            case .midtones: midtones
            case .highlights: highlights
            }
        }
        set {
            switch range {
            case .shadows: shadows = newValue
            case .midtones: midtones = newValue
            case .highlights: highlights = newValue
            }
        }
    }
}

/// Cross-platform reference for JNL's luminance-aware three-way color wheels.
public enum ThreeWayColorGrader {
    public static func grade(
        _ color: RGBValue,
        grading: ThreeWayColorGrading
    ) -> RGBValue {
        let luminance = clamp(
            color.red * 0.2126 + color.green * 0.7152 + color.blue * 0.0722
        )
        let shadowsWeight = pow(1 - luminance, 2)
        let midtonesWeight = 4 * luminance * (1 - luminance)
        let highlightsWeight = pow(luminance, 2)

        var result = color
        result = adding(
            result,
            tint: grading.shadows,
            weight: shadowsWeight
        )
        result = adding(
            result,
            tint: grading.midtones,
            weight: midtonesWeight
        )
        result = adding(
            result,
            tint: grading.highlights,
            weight: highlightsWeight
        )
        return RGBValue(
            red: clamp(result.red),
            green: clamp(result.green),
            blue: clamp(result.blue)
        )
    }

    /// A luminance-neutral vector shared with the Core Image implementation.
    public static func tintVector(for adjustment: TonalColorAdjustment) -> RGBValue {
        let safe = adjustment.clamped
        let angle = safe.hueDegrees * .pi / 180
        let raw = RGBValue(
            red: cos(angle),
            green: cos(angle - 2 * .pi / 3),
            blue: cos(angle + 2 * .pi / 3)
        )
        let luminance = raw.red * 0.2126 + raw.green * 0.7152 + raw.blue * 0.0722
        return RGBValue(
            red: raw.red - luminance,
            green: raw.green - luminance,
            blue: raw.blue - luminance
        )
    }

    private static func adding(
        _ color: RGBValue,
        tint adjustment: TonalColorAdjustment,
        weight: Double
    ) -> RGBValue {
        let safe = adjustment.clamped
        guard safe.amount > 0 else { return color }
        let vector = tintVector(for: safe)
        let scale = safe.amount * weight * 0.18
        return RGBValue(
            red: color.red + vector.red * scale,
            green: color.green + vector.green * scale,
            blue: color.blue + vector.blue * scale
        )
    }

    private static func clamp(_ value: Double) -> Double {
        min(1, max(0, value))
    }
}
