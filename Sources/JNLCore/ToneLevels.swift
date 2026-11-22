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

/// The `ToneModel.levelsV1` curve on sRGB-encoded values in 0...1.
///
/// Each slider adds a weighted offset: whites grow with the square of the
/// value (nothing at black, the full reach at white), blacks with the square
/// of the distance from white (the full reach at black, nothing at white) and
/// positive highlights with a hump at two thirds that vanishes at both ends.
/// The result is clipped to 0...1, so raising whites or lowering blacks moves
/// the clipping point inward like a levels control. The sum stays strictly
/// increasing before clipping for every slider position.
public struct ToneLevels: Hashable, Sendable {
    /// Offset at white for whites = 1.
    public static let whiteReach = 0.20
    /// Offset at black for blacks = 1.
    public static let blackReach = 0.12
    /// Offset at the top of the hump for highlights = 1.
    public static let highlightReach = 0.08

    /// 0...1; negative highlights are rendered by the highlight recovery
    /// filter instead and are not part of the curve.
    public var highlights: Double
    /// −1...1
    public var whites: Double
    /// −1...1
    public var blacks: Double

    public init(highlights: Double, whites: Double, blacks: Double) {
        self.highlights = min(1, max(0, highlights.isFinite ? highlights : 0))
        self.whites = min(1, max(-1, whites.isFinite ? whites : 0))
        self.blacks = min(1, max(-1, blacks.isFinite ? blacks : 0))
    }

    public init(_ adjustments: FilmAdjustments) {
        self.init(
            highlights: adjustments.highlights,
            whites: adjustments.whites,
            blacks: adjustments.blacks
        )
    }

    /// True when the curve changes nothing and can be skipped.
    public var isIdentity: Bool {
        highlights == 0 && whites == 0 && blacks == 0
    }

    /// Maps an sRGB-encoded value; input and output are clipped to 0...1.
    public func apply(_ encoded: Double) -> Double {
        guard encoded.isFinite else { return 0 }
        let value = min(1, max(0, encoded))
        let distance = 1 - value
        // 27/4 scales value²·(1 − value) to 1 at its peak, value = 2/3.
        let hump = 6.75 * value * value * distance
        let shifted = value
            + whites * Self.whiteReach * value * value
            + blacks * Self.blackReach * distance * distance
            + highlights * Self.highlightReach * hump
        return min(1, max(0, shifted))
    }

    /// The curve sampled at `count` evenly spaced inputs from 0 to 1, as
    /// interleaved RGB triples (the three channels share one curve).
    public func lookupTable(count: Int = 1_024) -> [Float] {
        let count = max(2, count)
        var table: [Float] = []
        table.reserveCapacity(count * 3)
        for index in 0..<count {
            let value = Float(apply(Double(index) / Double(count - 1)))
            table.append(value)
            table.append(value)
            table.append(value)
        }
        return table
    }
}
