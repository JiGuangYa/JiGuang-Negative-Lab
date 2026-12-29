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
        struct Group: Hashable {
            var key: RollConsistencyReport.Setup
            var revision: RawDecodeRevision?
            var sessionID: UUID?
        }
        // Old rolls keep their original grouping and exact arithmetic. For
        // new measurements check the whole camera series, including borders
        // with incomplete metadata that cannot validate a gain.
        let current = scans.contains { $0.statistics?.rollBaseRevision == DensityStatistics.currentRollBaseRevision }
        var groups: [Group: [DensityStatistics]] = [:]
        for scan in scans {
            guard let stats = scan.statistics, stats.filmBaseSource != nil else { continue }
            var (key, _) = Self.setup(stats, scan.isBlackAndWhite)
            if current, let camera = stats.scanSession?.camera {
                key = RollConsistencyReport.Setup(camera: camera, isBlackAndWhite: scan.isBlackAndWhite)
            }
            let group = Group(key: key, revision: current ? stats.rawDecodeRevision ?? .legacy : nil,
                              sessionID: scan.exposureSessionID)
            groups[group, default: []].append(stats)
        }
        setups = groups.compactMap { group, frames in
            let borders = frames.filter { $0.filmBaseSource == .filmBorder }
            guard borders.count >= Self.minimumFrames, let first = borders.first else { return nil }
            let (key, _) = Self.setup(first, group.key.isBlackAndWhite)
            let bases = borders.map { $0.filmBaseLinear.scaled(by: 1 / RollConsistencyReport.Setup.make($0.scanSession).light) }
            let middle = RollExposure.median(bases)
            let agreeing = bases.filter { LinearDensityAnalyzer.agrees($0, middle, tolerance: Self.tolerance) }
            let stable = RollExposure.hasQuorum(agreeing.count, of: bases.count)
            var setup = SharedDensitySetup(key: key, base: RollExposure.median(agreeing), ratio: nil, level: 0, frames: 0,
                                           revision: group.revision, sessionID: group.sessionID)
            let oneSession = borders.allSatisfy { $0.scanSession == first.scanSession }
            if current, !stable || !oneSession, let fit = RollExposure(borders) {
                // Keep the old normalized anchor available for a border
                // outside the colour vote that the old setup accepted.
                if stable && borders.contains(where: { fit.measuredBase($0) == nil }) {
                    setup.legacyBase = setup.base
                }
                setup.exposure = fit
                setup.base = fit.perUnit ?? fit.colour
            } else {
                guard stable else { return nil }
                if current && oneSession { setup.fixedSession = first.scanSession }
            }
            let ranges = frames.compactMap { setup.anchors($0)?.range }.filter { $0.mean >= RollWhiteReference.minimumDensity }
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

    /// The anchors of one frame, nil if it was scanned in another way.
    /// `white` is the colour of white when it comes from another roll.
    public func anchors(for statistics: DensityStatistics, isBlackAndWhite: Bool, white: RGBValue? = nil,
                        exposureSessionID: UUID? = nil) -> (base: RGBValue, maximum: RGBValue)? {
        let (key, _) = Self.setup(statistics, isBlackAndWhite)
        guard let setup = setups.first(where: { setup in
            guard setup.sessionID == exposureSessionID,
                  setup.revision == nil || setup.revision == (statistics.rawDecodeRevision ?? .legacy) else { return false }
            if let exposure = setup.exposure {
                // A measured border with missing tags still has its own
                // scale. Only a prediction needs every exposure setting.
                return setup.key.isBlackAndWhite == isBlackAndWhite && exposure.camera == statistics.scanSession?.camera
            }
            return setup.key == key
        }), let (base, range) = setup.anchors(statistics) else { return nil }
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

    var revision: RawDecodeRevision?
    var sessionID: UUID?
    var fixedSession: DensityScanSession?
    var exposure: RollExposure?
    var legacyBase: RGBValue?

    func anchors(_ statistics: DensityStatistics) -> (base: RGBValue, range: RGBValue)? {
        let base: RGBValue
        if let exposure {
            if statistics.filmBaseSource == .filmBorder {
                if let measured = exposure.measuredBase(statistics) {
                    base = measured
                } else {
                    guard let legacyBase else { return nil }
                    let light = RollConsistencyReport.Setup.make(statistics.scanSession).light
                    base = legacyBase.scaled(by: light)
                    guard LinearDensityAnalyzer.agrees(statistics.filmBaseLinear, base, tolerance: SharedDensityRange.tolerance) else { return nil }
                }
            } else {
                guard statistics.filmBaseSource == .frameHighlight,
                      let predicted = exposure.predictedBase(statistics.scanSession),
                      RollDensityReference.acceptsPrediction(predicted, rule: statistics.rollBaseRevision,
                                                             highlight: statistics.apertureHighlightLinear, use: .sharedRange) else { return nil }
                base = predicted
            }
        } else {
            if revision != nil && statistics.filmBaseSource != .filmBorder && statistics.scanSession != fixedSession { return nil }
            let light = RollConsistencyReport.Setup.make(statistics.scanSession).light
            base = self.base.scaled(by: light)
            if statistics.filmBaseSource == .filmBorder {
                guard LinearDensityAnalyzer.agrees(statistics.filmBaseLinear, base, tolerance: SharedDensityRange.tolerance) else { return nil }
            } else {
                guard let highlight = statistics.apertureHighlightLinear,
                      LinearDensityAnalyzer.dominates(base, highlight, tolerance: RollDensityReference.frameDominanceTolerance) else { return nil }
            }
        }
        let range = DensityDevelopmentProfile.rawDensity(base: base, signal: statistics.maximumDensityLinear)
        guard min(range.red, range.green, range.blue) >= DensityDevelopmentProfile.minimumDensityRange else { return nil }
        return (base, range)
    }
}

extension RGBValue {
    /// The least density of white in `ratio` that covers this one.
    func level(_ ratio: RGBValue) -> Double { max(red / ratio.red, green / ratio.green, blue / ratio.blue) }
}
