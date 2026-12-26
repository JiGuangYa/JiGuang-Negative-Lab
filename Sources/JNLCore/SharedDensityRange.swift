import Foundation

/// One film base and one density range for all frames of a roll.
///
/// On its own a frame takes its clearest film for black and its densest part
/// for white, so a quiet scene comes out as contrasty as a bright one. With
/// shared numbers the frames keep the differences they have on the film.
/// Frames whose picture is denser than the shared range keep their own white
/// point, so nothing new is clipped.
public struct SharedDensityRange: Codable, Hashable, Sendable {
    public static let minimumFrames = 3
    /// Most frames may reach white, a few bright ones do not set it alone.
    static let levelFraction = 0.75
    /// Bases further than this from the shared one (0.03 D) belong to another
    /// light or exposure.
    static let tolerance = log(1.08)

    public var setups: [SharedDensitySetup]
    public var flatFieldRevision: UUID?
    /// Photos that were taken out by hand.
    public var leftOut: [UUID]?

    /// `scans` holds every developed negative once. nil unless three frames
    /// scanned alike show clear film.
    public init?(_ scans: [RollScan], flatFieldRevision: UUID?) {
        var groups: [RollConsistencyReport.Setup: [(statistics: DensityStatistics, light: Double)]] = [:]
        for scan in scans {
            guard let statistics = scan.statistics, statistics.filmBaseSource != nil else { continue }
            let (setup, light) = Self.setup(statistics, scan.isBlackAndWhite)
            groups[setup, default: []].append((statistics, light))
        }
        setups = groups.compactMap { key, frames in
            let bases = frames.filter { $0.statistics.filmBaseSource == .filmBorder }.map { $0.statistics.filmBaseLinear.scaled(by: 1 / $0.light) }
            guard bases.count >= Self.minimumFrames else { return nil }
            let middle = Self.median(bases)
            let agreeing = bases.filter { LinearDensityAnalyzer.agrees($0, middle, tolerance: Self.tolerance) }
            guard agreeing.count >= Self.minimumFrames, Double(agreeing.count) >= Double(bases.count) * 0.6 else { return nil }
            var setup = SharedDensitySetup(key: key, base: Self.median(agreeing), ratio: nil, level: 0, frames: 0)
            let ranges = frames.compactMap { setup.range($0.statistics, light: $0.light) }.filter { $0.mean >= RollWhiteReference.minimumDensity }
            guard ranges.count >= Self.minimumFrames else { return nil }
            setup.ratio = key.isBlackAndWhite ? nil : RollWhiteReference(ranges: ranges)?.ratio
            let levels = ranges.map { setup.ratio.map($0.level) ?? $0.mean }.sorted()
            let position = Self.levelFraction * Double(levels.count - 1), lower = Int(position)
            setup.level = levels[lower] + (levels[min(lower + 1, levels.count - 1)] - levels[lower]) * (position - Double(lower))
            setup.frames = ranges.count
            return setup
        }.sorted { ($0.frames, $0.key.camera ?? "") > ($1.frames, $1.key.camera ?? "") }
        guard !setups.isEmpty else { return nil }
        self.flatFieldRevision = flatFieldRevision
    }

    private static func setup(_ statistics: DensityStatistics, _ isBlackAndWhite: Bool) -> (RollConsistencyReport.Setup, Double) {
        var (setup, light) = RollConsistencyReport.Setup.make(statistics.scanSession)
        setup.isBlackAndWhite = isBlackAndWhite
        return (setup, light)
    }

    private static func median(_ values: [RGBValue]) -> RGBValue {
        RGBValue(red: LinearDensityAnalyzer.median(values.map(\.red)), green: LinearDensityAnalyzer.median(values.map(\.green)),
                 blue: LinearDensityAnalyzer.median(values.map(\.blue)))
    }

    /// The anchors of one frame, nil if it was scanned in another way.
    /// `white` is the colour of white when it comes from another roll.
    public func anchors(for statistics: DensityStatistics, isBlackAndWhite: Bool, white: RGBValue? = nil) -> (base: RGBValue, maximum: RGBValue)? {
        let (key, light) = Self.setup(statistics, isBlackAndWhite)
        guard let setup = setups.first(where: { $0.key == key }), let range = setup.range(statistics, light: light) else { return nil }
        let base = setup.base.scaled(by: light)
        // Black-and-white film has no colour, and a thin frame does not show it.
        let own = range.mean >= RollWhiteReference.minimumDensity ? range.scaled(by: 1 / range.mean) : RGBValue(red: 1, green: 1, blue: 1)
        let ratio = isBlackAndWhite ? own : white ?? setup.ratio ?? own
        let level = max(setup.level, range.level(ratio))
        return (base, RGBValue(red: base.red * pow(10, -level * ratio.red), green: base.green * pow(10, -level * ratio.green),
                               blue: base.blue * pow(10, -level * ratio.blue)))
    }
}

/// What frames scanned alike share.
public struct SharedDensitySetup: Codable, Hashable, Sendable {
    var key: RollConsistencyReport.Setup
    /// Clear film, for one unit of exposure.
    public var base: RGBValue
    /// The colour of white, as in `RollWhiteReference`. nil keeps each frame's.
    public var ratio: RGBValue?
    /// Density of white over the base.
    public var level: Double
    public var frames: Int

    /// The density of the densest part, or nil if the frame does not lie on
    /// this base.
    func range(_ statistics: DensityStatistics, light: Double) -> RGBValue? {
        let base = base.scaled(by: light)
        if statistics.filmBaseSource == .filmBorder {
            guard LinearDensityAnalyzer.agrees(statistics.filmBaseLinear, base, tolerance: SharedDensityRange.tolerance) else { return nil }
        } else {
            guard let highlight = statistics.apertureHighlightLinear,
                  LinearDensityAnalyzer.dominates(base, highlight, tolerance: RollDensityReference.frameDominanceTolerance) else { return nil }
        }
        let range = DensityDevelopmentProfile.rawDensity(base: base, signal: statistics.maximumDensityLinear)
        guard min(range.red, range.green, range.blue) >= DensityDevelopmentProfile.minimumDensityRange else { return nil }
        return range
    }
}

extension RGBValue {
    /// The least density of white in `ratio` that covers this one.
    func level(_ ratio: RGBValue) -> Double { max(red / ratio.red, green / ratio.green, blue / ratio.blue) }
}
