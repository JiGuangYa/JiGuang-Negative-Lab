import Foundation

/// How the highlights, whites and blacks sliders are rendered.
public enum ToneModel: String, CaseIterable, Codable, Hashable, Sendable {
    /// JNL 0.21 and earlier. Whites and blacks are added into one small
    /// linear brightness offset, so both sliders shift the black level by the
    /// same amount and neither reaches the highlights; positive highlights do
    /// nothing. Kept so photos edited before 0.22 render unchanged.
    case offsetLegacy
    /// Whites move the white point, blacks move the black point and positive
    /// highlights brighten the upper midtones: one curve (`ToneLevels`) on
    /// sRGB-encoded values after the other tone controls.
    case levelsV1
}

/// The `ToneModel.levelsV1` curve on sRGB-encoded values.
///
/// Each slider adds a weighted offset: whites grow with the square of the
/// value (nothing at black, the full reach at white), blacks with the square
/// of the distance from white (the full reach at black, nothing at white) and
/// positive highlights with a hump at two thirds that vanishes at both ends.
/// Within 0...1 the sum stays strictly increasing for every slider position.
///
/// The result is not clipped. Raising whites pushes the brightest tones past
/// white and lowering blacks pushes the darkest below black, where they clip
/// when the picture is written, like a levels control. Values outside 0...1
/// (super-whites after an exposure boost, channels of colours outside sRGB
/// that a wide-gamut export still shows) take the offset of the nearest end
/// and so keep their distance from it.
public struct ToneLevels: Hashable, Sendable {
    /// Offset at white for whites = 1.
    public static let whiteReach = 0.20
    /// Offset at black for blacks = 1.
    public static let blackReach = 0.12
    /// Offset at the top of the hump for highlights = 1.
    public static let highlightReach = 0.08
    /// The encoded values a lookup table covers; anything further out is
    /// treated as the nearest end.
    public static let lookupDomain: ClosedRange<Double> = -1...3

    /// 0...1; negative highlights are rendered by the highlight recovery
    /// filter instead and are not part of the curve.
    public var highlights: Double
    /// −1...1
    public var whites: Double
    /// −1...1
    public var blacks: Double
    private var shoulder = 0.0
    private var toe = 0.0

    public init(highlights: Double, whites: Double, blacks: Double) {
        self.highlights = min(1, max(0, highlights.isFinite ? highlights : 0))
        self.whites = min(1, max(-1, whites.isFinite ? whites : 0))
        self.blacks = min(1, max(-1, blacks.isFinite ? blacks : 0))
    }

    public init(_ adjustments: FilmAdjustments) {
        // On older photos the legacy offsets are already in the image.
        let levels = adjustments.resolvedToneModel == .levelsV1
        self.init(highlights: levels ? adjustments.highlights : 0,
                  whites: levels ? adjustments.whites : 0, blacks: levels ? adjustments.blacks : 0)
        shoulder = 0.4 * min(1, max(0, adjustments.highlightRollOff ?? 0))
        toe = 0.4 * min(1, max(0, adjustments.shadowRollOff ?? 0))
    }

    /// True when the curve changes nothing and can be skipped.
    public var isIdentity: Bool {
        highlights == 0 && whites == 0 && blacks == 0 && shoulder == 0 && toe == 0
    }

    /// Maps an sRGB-encoded value. Not clipped; see the type's description.
    public func apply(_ encoded: Double) -> Double {
        guard encoded.isFinite else { return 0 }
        let value = min(1, max(0, encoded))
        let distance = 1 - value
        // 27/4 scales value²·(1 − value) to 1 at its peak, value = 2/3.
        let hump = 6.75 * value * value * distance
        let offset = whites * Self.whiteReach * value * value
            + blacks * Self.blackReach * distance * distance
            + highlights * Self.highlightReach * hump
        let x = encoded + offset
        // A reciprocal tail meets the line at distance w from the end
        // with value w and slope 1. Mirror it at white for the shoulder.
        if toe > 0, x < toe { return toe / (2 - x / toe) }
        if shoulder > 0, x > 1 - shoulder { return 1 - shoulder / (2 - (1 - x) / shoulder) }
        return x
    }

    /// The curve sampled at `count` evenly spaced inputs across
    /// `lookupDomain`, as interleaved RGB triples (the three channels share
    /// one curve).
    public func lookupTable(count: Int = 4_097) -> [Float] {
        let count = max(2, count)
        let domain = Self.lookupDomain
        var table: [Float] = []
        table.reserveCapacity(count * 3)
        for index in 0..<count {
            let input = domain.lowerBound
                + (domain.upperBound - domain.lowerBound) * Double(index) / Double(count - 1)
            let value = Float(apply(input))
            table.append(value)
            table.append(value)
            table.append(value)
        }
        return table
    }
}
