import Foundation

/// The colour cast that the frames of a roll have in common, for example
/// tungsten film in daylight.
///
/// One frame alone cannot tell a cast from a coloured scene: the sea is blue.
/// Along a roll the scenes change and the cast stays, so a frame is corrected
/// only as far as its own middle tones and those of the roll agree. A roll of
/// a single subject says nothing and is left alone.
public struct RollCast: Hashable, Sendable {
    /// What the middle tones of a frame lean to, in densities relative to the
    /// range of the frame and to green. Positive is too much of the colour.
    public struct Lean: Hashable, Sendable {
        public var red: Double
        public var blue: Double

        /// `profile` without headroom. nil without a measured film base, which
        /// shifts every colour, or without middle tones.
        public init?(_ statistics: DensityStatistics, _ profile: DensityDevelopmentProfile) {
            guard let middle = statistics.middleLinear, profile.isValid, profile.filmBaseOrigin != .frameHighlight,
                  profile.densityRange.mean >= RollWhiteReference.minimumDensity else { return nil }
            let raw = DensityDevelopmentProfile.rawDensity(base: profile.baseLinear, signal: middle), range = profile.densityRange
            let green = raw.green / range.green
            red = raw.red / range.red - green
            blue = raw.blue / range.blue - green
        }

        init(red: Double, blue: Double) {
            self.red = red
            self.blue = blue
        }

        fileprivate func distance(to other: Lean) -> Double { max(abs(red - other.red), abs(blue - other.blue)) }
    }

    /// Scenes further apart than this count as different ones.
    static let sceneDistance = 0.03
    /// So many different scenes say nothing yet, and so many say everything.
    static let fewScenes = 2.0, manyScenes = 7.0
    /// A frame in stronger light of the same colour follows this much further.
    static let reach = 1.3
    /// Middle tones exaggerate a cast, red more than blue. Measured on a roll
    /// of 500T in daylight against two other developments of the same film.
    static let share = Lean(red: 0.5, blue: 0.75)
    /// A gain that clears the middle tones tints whites that were neutral.
    /// This much of it helps on the measured roll and harms no simulated film;
    /// the rest is there to be turned up.
    static let strength = 0.75
    /// Weaker corrections cannot be seen.
    static let minimum = 0.008

    public let lean: Lean
    /// 0...1
    public let confidence: Double

    /// One lean per negative. nil when they do not show a cast.
    public init?(_ leans: [Lean]) {
        var scenes: [Lean] = []
        for lean in leans where scenes.allSatisfy({ $0.distance(to: lean) > Self.sceneDistance }) { scenes.append(lean) }
        let confidence = min(1, (Double(scenes.count) - Self.fewScenes) / (Self.manyScenes - Self.fewScenes))
        guard confidence > 0 else { return nil }
        self.confidence = confidence
        lean = Lean(red: LinearDensityAnalyzer.median(leans.map(\.red)), blue: LinearDensityAnalyzer.median(leans.map(\.blue)))
    }

    /// How far a frame is corrected. nil when it has no cast to speak of.
    func correction(for own: Lean) -> Lean? {
        func shared(_ own: Double, _ roll: Double) -> Double {
            min(max(own, min(0, roll * Self.reach)), max(0, roll * Self.reach)) * confidence
        }
        let result = Lean(red: shared(own.red, lean.red) * Self.share.red, blue: shared(own.blue, lean.blue) * Self.share.blue)
        return max(abs(result.red), abs(result.blue)) >= Self.minimum ? result : nil
    }

    /// The white balance for a frame, as gains on its display values that
    /// move a middle grey by the correction.
    public func whiteBalance(for own: Lean, headroom: Double, grade: Double, flatFieldRevision: UUID?) -> NeutralWhiteBalance? {
        guard let correction = correction(for: own) else { return nil }
        func shown(_ density: Double) -> Double {
            ColorScience.encodeSRGB(DensityDevelopmentProfile.paperCurve(density, grade: grade))
        }
        let scale = max(1, headroom), grey = shown(0.5)
        // The colour that a grey has now.
        let cast = RGBValue(red: grey * grey / shown(0.5 - correction.red / scale), green: grey,
                            blue: grey * grey / shown(0.5 - correction.blue / scale))
        var balance = NeutralWhiteBalanceSampler.correction(at: .center, sampledColor: cast, strength: Self.strength,
                                                             sourceFlatFieldRevision: flatFieldRevision)
        balance?.isAutomatic = true
        return balance
    }
}

/// How far to stay away from white in a scene without dark tones.
///
/// Every frame is stretched until its densest part is white. Where even the
/// darkest tones are well above clear film, as in the open sea or mist, that
/// makes a quiet scene glaring; its place on the film says it was not.
public enum SceneHeadroom {
    static let slope = 1.5, limit = 1.6
    /// Flare lifts the darkest tones of any frame this far.
    static let flare = 0.05
    static let minimum = 1.05

    /// `profile` without headroom. nil when the scene needs none.
    public static func value(_ statistics: DensityStatistics, _ profile: DensityDevelopmentProfile) -> Double? {
        guard let shadow = statistics.shadowLinear, profile.isValid, profile.filmBaseOrigin != .frameHighlight else { return nil }
        let raw = DensityDevelopmentProfile.rawDensity(base: profile.baseLinear, signal: shadow), range = profile.densityRange
        let darkest = (raw.red / range.red + raw.green / range.green + raw.blue / range.blue) / 3
        let value = min(limit, 1 + slope * (darkest - flare))
        return value >= minimum ? (value * 100).rounded() / 100 : nil
    }

    /// The usual density range of a roll. nil for fewer than three frames.
    public static func rollRange(_ ranges: [Double]) -> Double? {
        ranges.count >= 3 ? LinearDensityAnalyzer.median(ranges) : nil
    }

    /// What makes a frame with a shorter density range as light as the same
    /// tones are elsewhere on the roll. 1 for a frame that uses all of it.
    public static func value(range: Double, rollRange: Double) -> Double {
        guard range > 0, rollRange.isFinite else { return 1 }
        return DensityCalibration.headroom((rollRange / range * 100).rounded() / 100) ?? 1
    }
}
