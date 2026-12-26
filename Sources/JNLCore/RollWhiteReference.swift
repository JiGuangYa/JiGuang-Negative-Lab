import Foundation

/// The colour that white has on the film of one roll, as a ratio of densities.
///
/// A frame takes the densest part of its picture for white. Without anything
/// white in it, say a sunset or autumn leaves, that part is coloured and the
/// whole frame gets the opposite cast. Film stock and development are the same
/// along a roll, so the ratio on which most of its frames agree is a better
/// guess for such a frame than its own. Frames whose own white is close to it,
/// also under somewhat different light, are left alone.
public struct RollWhiteReference: Hashable, Sendable {
    /// Whites of one roll lie this close together.
    static let agreement = 0.025
    /// From here on the densest part of a frame is taken for a coloured one.
    static let limit = 0.045
    public static let minimumFrames = 3
    static let minimumShare = 0.2
    /// A frame thinner than this says nothing about colour.
    static let minimumDensity = 0.15

    /// Density per channel divided by the average of the three.
    public let ratio: RGBValue
    public let contributingFrames: Int

    /// `profiles` holds the automatic anchors of every frame, one per negative.
    /// nil when too few of them agree.
    public init?(_ profiles: [DensityDevelopmentProfile]) {
        self.init(ratios: profiles.compactMap(Self.ratio))
    }

    /// The white of another roll.
    public init(_ borrowed: BorrowedWhite) {
        ratio = borrowed.ratio
        contributingFrames = borrowed.frames
    }

    init?(ranges: [RGBValue]) {
        self.init(ratios: ranges.map { $0.scaled(by: 1 / $0.mean) })
    }

    private init?(ratios: [RGBValue]) {
        let groups = ratios.map { ratio in ratios.filter { Self.distance($0, ratio) <= Self.agreement } }
        guard let largest = groups.max(by: { $0.count < $1.count }),
              largest.count >= Self.minimumFrames,
              Double(largest.count) >= Double(ratios.count) * Self.minimumShare else { return nil }
        let middle = RGBValue(
            red: LinearDensityAnalyzer.median(largest.map(\.red)),
            green: LinearDensityAnalyzer.median(largest.map(\.green)),
            blue: LinearDensityAnalyzer.median(largest.map(\.blue))
        )
        ratio = middle.scaled(by: 1 / middle.mean)
        contributingFrames = largest.count
    }

    /// The Dmax a frame gets from its roll. nil when its own is just as good.
    /// The densest channel keeps its white point, so nothing new is clipped.
    /// A white that was asked for by hand is taken `always`.
    public func maximumDensity(for profile: DensityDevelopmentProfile, always: Bool = false) -> RGBValue? {
        guard let own = Self.ratio(profile), always || Self.distance(own, ratio) > Self.limit else { return nil }
        let range = profile.densityRange, base = profile.baseLinear
        let level = range.level(ratio)
        func signal(_ base: Double, _ ratio: Double) -> Double { base * pow(10, -level * ratio) }
        return RGBValue(red: signal(base.red, ratio.red), green: signal(base.green, ratio.green), blue: signal(base.blue, ratio.blue))
    }

    /// nil without a measured film base: a guessed one shifts every ratio.
    private static func ratio(_ profile: DensityDevelopmentProfile) -> RGBValue? {
        let range = profile.densityRange
        guard profile.isValid, profile.filmBaseOrigin != .frameHighlight, range.mean >= minimumDensity else { return nil }
        return range.scaled(by: 1 / range.mean)
    }

    private static func distance(_ a: RGBValue, _ b: RGBValue) -> Double {
        max(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue))
    }
}

/// The white a roll takes from another one, for rolls that show nothing white
/// themselves. A copy: what happens to the other roll changes nothing here.
/// Only the ratio is taken, so every frame keeps its own brightness, and
/// another exposure of the scans does not matter.
public struct BorrowedWhite: Codable, Hashable, Sendable {
    /// Density per channel divided by the average of the three.
    public var ratio: RGBValue
    public var rollID: UUID
    public var name: String
    public var frames: Int

    public init(_ reference: RollWhiteReference, rollID: UUID, name: String) {
        ratio = reference.ratio
        frames = reference.contributingFrames
        self.rollID = rollID
        self.name = name
    }
}
