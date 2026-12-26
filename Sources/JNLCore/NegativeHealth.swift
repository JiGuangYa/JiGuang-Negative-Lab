import Foundation

/// How a negative was exposed, in the words of someone holding it to the
/// light. Thinner comes before denser.
public enum NegativeVerdict: String, CaseIterable, Codable, Hashable, Sendable {
    case thin
    /// Much of the scene was black, and the rest is well exposed.
    case darkScene
    case normal
    case dense
    case veryDense
}

/// What a whole roll has in common. Exposure is judged first: thin negatives
/// have little contrast however long they were developed.
public enum NegativeRollNote: String, CaseIterable, Codable, Hashable, Sendable {
    case thin, dense, softContrast, hardContrast, even
}

/// Kinds of film whose negatives are not judged alike.
public enum NegativeKind: Sendable {
    case blackAndWhite, color
    /// ECN-2 stock is developed to about five sixths of the contrast of C-41.
    case cinema
    /// Colour film without a name. It may be either.
    case unknown

    /// Half the picture is at least this dense in a well-exposed frame.
    var leastMiddle: Double {
        switch self {
        case .blackAndWhite, .color: 0.35
        case .unknown: 0.30
        case .cinema: 0.24
        }
    }

    /// The light tones of a well-exposed frame reach this.
    var leastLight: Double {
        switch self {
        case .blackAndWhite, .color: 0.9
        case .unknown: 0.8
        case .cinema: 0.75
        }
    }
}

/// Densities of a negative above its clear base, as this camera measured
/// them. A lens with flare reads dense parts too low, and the filters of a
/// sensor are not those of a densitometer.
public struct NegativeHealth: Hashable, Sendable {
    /// Shares of the picture, thinnest part first, whose densities are kept.
    /// The outer hundredths are dust, scratches and holes.
    public static let shares = [0.01] + (1...19).map { Double($0) / 20 } + [0.99]
    /// Closer to the base than this nothing was recorded.
    public static let bareDensity = 0.04
    public static let framesForRoll = 6

    public let thinnest: Double
    public let densest: Double
    /// Share of the picture that is almost clear base.
    public let bareShare: Double
    public let verdict: NegativeVerdict
    public var range: Double { densest - thinnest }

    /// `base` is the green light through the clear film. Nil for statistics
    /// that were measured before 0.32.
    public init?(_ statistics: DensityStatistics, base: Double, kind: NegativeKind) {
        guard let stored = statistics.greenDensities, stored.count == Self.shares.count,
              zip(stored, stored.dropFirst()).allSatisfy({ $0 <= $1 }), base.isFinite, base > 0 else { return nil }
        let clear = -log10(base)
        let densities = stored.map { max(0, Double($0) / 1000 - clear) }
        let middle = densities[10], light = densities[18]
        thinnest = densities[0]
        densest = densities[20]
        var bare = densities[0] < Self.bareDensity ? 1.0 : 0
        if bare > 0, let i = densities.firstIndex(where: { $0 >= Self.bareDensity }) {
            let step = (Self.bareDensity - densities[i - 1]) / (densities[i] - densities[i - 1])
            bare = Self.shares[i - 1] + step * (Self.shares[i] - Self.shares[i - 1])
        }
        bareShare = bare
        verdict = if densest >= 2.2 { .veryDense }
            else if middle >= 1.3, thinnest >= 0.5 { .dense }
            else if middle < kind.leastMiddle || bare >= 0.25 { light >= kind.leastLight ? .darkScene : .thin }
            else { .normal }
    }

    /// The densities kept with an analysis, in thousandths, for any base that
    /// is found or sampled later. `green` is linear light.
    static func summary(green: [Double]) -> [Int]? {
        guard !green.isEmpty else { return nil }
        let sorted = green.sorted(by: >)
        return shares.map { share in
            let light = sorted[min(sorted.count - 1, Int(share * Double(sorted.count)))]
            return Int((-log10(max(light, DensityDevelopmentProfile.minimumSignal)) * 1000).rounded())
        }
    }

    /// Nil with too few frames to tell the development from the scenes.
    public static func rollNote(_ frames: [NegativeHealth]) -> NegativeRollNote? {
        guard frames.count >= framesForRoll else { return nil }
        let half = frames.count / 2
        if frames.count(where: { $0.verdict == .thin }) > half { return .thin }
        if frames.count(where: { $0.verdict == .dense || $0.verdict == .veryDense }) > half { return .dense }
        let range = LinearDensityAnalyzer.median(frames.map(\.range))
        return range < 0.75 ? .softContrast : range > 1.65 ? .hardContrast : .even
    }
}
