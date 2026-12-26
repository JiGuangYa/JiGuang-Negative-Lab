import Foundation

/// What sets one frame apart from the rest of its roll.
public enum RollConsistencyIssue: String, CaseIterable, Codable, Hashable, Sendable {
    /// Clear film let less or more light through than on the other frames.
    /// The film did not change, so the light or the exposure of the scan did.
    case dimBase, brightBase
    case underexposed, overexposed
    case warm, cool, green, magenta
}

/// One frame of a roll with the measurements of its scan, if there are any.
public struct RollScan: Sendable {
    public var id: UUID
    public var number: Int
    public var statistics: DensityStatistics?
    /// Black-and-white film: its brightness is compared, its colour is not.
    public var isBlackAndWhite: Bool

    public init(id: UUID, number: Int, statistics: DensityStatistics?, isBlackAndWhite: Bool = false) {
        self.id = id
        self.number = number
        self.statistics = statistics
        self.isBlackAndWhite = isBlackAndWhite
    }
}

/// How far a frame is from the middle of its roll. A value is nil if the scan
/// does not show it, or if too few frames can be compared with it.
public struct RollConsistencyFrame: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var number: Int
    /// Density of the clear film. Positive is darker than on the other frames.
    public var baseDensity: Double?
    /// Exposure of the picture on the film, in stops.
    public var exposure: Double?
    /// Colour of the light, in mired. Positive is warmer.
    public var warmth: Double?
    /// Colour of the light, in CC filter units. Positive is greener.
    public var tint: Double?
    /// A grey card in the light of this frame, as an sRGB colour.
    public var cast: RGBValue?
    public var issues: [RollConsistencyIssue]
}

/// Beyond these a frame is out of line with its roll.
public struct RollConsistencyLimits: Codable, Hashable, Sendable {
    public var baseDensity: Double
    public var exposure: Double
    public var warmth: Double
    public var tint: Double
}

/// Compares the frames of one roll with each other. Everything is relative to
/// the median of the roll, so a film, a light source or a camera shared by all
/// frames leaves no trace and only what changes along the roll shows.
public struct RollConsistencyReport: Codable, Hashable, Sendable {
    /// Fewer frames than this have no middle to be compared with.
    public static let minimumFrames = 3
    /// Average slope of a colour negative film, density per decade of light.
    static let filmGamma = 0.6
    /// The same for the difference between two layers. Overlapping sensitivities
    /// and dyes, on the film and in the camera, leave about half of it.
    static let castGamma = 0.33
    /// Mired per stop between the red and the blue exposure of a black body.
    static let miredPerStop = 86.7
    /// Warmer light also has a little more green than the mean of its red and
    /// blue. Only what is left beyond that is a green or magenta cast.
    static let greenPerMired = 0.055
    /// Density per stop. A CC filter unit is a hundredth of a density.
    static let densityPerStop = 0.30103
    /// A thinner picture has no colour that could be told from the base.
    static let minimumCastDensity = 0.15
    static let minimumDrift = 0.03

    public var frames: [RollConsistencyFrame]
    public var limits: RollConsistencyLimits
    /// Change of the clear film's density from the start of the roll to its
    /// end, if there is one: a light source that slowly fades or warms up.
    public var drift: Double?

    public var measuredCount: Int { frames.reduce(0) { $0 + ($1.exposure == nil ? 0 : 1) } }
    public var outliers: [RollConsistencyFrame] { frames.filter { !$0.issues.isEmpty } }

    public func frames(with issue: RollConsistencyIssue) -> [RollConsistencyFrame] {
        frames.filter { $0.issues.contains(issue) }
    }

    public init(_ scans: [RollScan]) {
        frames = scans.map { RollConsistencyFrame(id: $0.id, number: $0.number, issues: []) }
        var groups: [Setup: [Int]] = [:]
        var lights: [Int: Double] = [:]
        for (index, scan) in scans.enumerated() {
            guard let statistics = scan.statistics, statistics.apertureHighlightLinear != nil else { continue }
            var (setup, light) = Setup.make(statistics.scanSession)
            setup.isBlackAndWhite = scan.isBlackAndWhite
            groups[setup, default: []].append(index)
            lights[index] = light
        }
        for (setup, members) in groups where members.count >= Self.minimumFrames {
            Self.compare(members.map { ($0, scans[$0].statistics!, lights[$0]!) }, colour: !setup.isBlackAndWhite, into: &frames)
        }
        limits = RollConsistencyLimits(
            baseDensity: Self.limit(frames.compactMap(\.baseDensity), floor: 0.04, ceiling: 0.12),
            exposure: Self.limit(frames.compactMap(\.exposure), floor: 1, ceiling: 2),
            warmth: Self.limit(frames.compactMap(\.warmth), floor: 60, ceiling: 120),
            tint: Self.limit(frames.compactMap(\.tint), floor: 15, ceiling: 30)
        )
        for index in frames.indices {
            let frame = frames[index]
            var issues = [RollConsistencyIssue]()
            func judge(_ value: Double?, _ limit: Double, _ above: RollConsistencyIssue, _ below: RollConsistencyIssue) {
                guard let value, abs(value) > limit else { return }
                issues.append(value > 0 ? above : below)
            }
            judge(frame.baseDensity, limits.baseDensity, .dimBase, .brightBase)
            judge(frame.exposure, limits.exposure, .overexposed, .underexposed)
            judge(frame.warmth, limits.warmth, .warm, .cool)
            judge(frame.tint, limits.tint, .green, .magenta)
            frames[index].issues = issues
        }
        let bases = frames.compactMap(\.baseDensity)
        if bases.count >= Self.minimumFrames * 2 {
            let third = bases.count / 3
            let change = LinearDensityAnalyzer.median(Array(bases.suffix(third)))
                - LinearDensityAnalyzer.median(Array(bases.prefix(third)))
            if abs(change) >= Self.minimumDrift { drift = change }
        }
    }

    /// Scans that can be compared: the same camera, and either the same
    /// settings or settings whose effect on the brightness is known.
    struct Setup: Codable, Hashable, Sendable {
        var camera: String?
        var session: DensityScanSession?
        var knowsAperture = false
        var knowsISO = false
        var isBlackAndWhite = false

        static func make(_ session: DensityScanSession?) -> (Setup, light: Double) {
            guard let session, let time = session.exposureTimeSeconds else { return (Setup(session: session), 1) }
            let light = time * (session.isoSpeed ?? 1) / pow(session.apertureFNumber ?? 1, 2)
            return (Setup(camera: session.camera, knowsAperture: session.apertureFNumber != nil,
                          knowsISO: session.isoSpeed != nil), light)
        }
    }

    private static func compare(
        _ scans: [(index: Int, statistics: DensityStatistics, light: Double)], colour: Bool,
        into frames: inout [RollConsistencyFrame]
    ) {
        let borders = scans.compactMap { scan in
            scan.statistics.filmBaseSource == .filmBorder
                ? (scan.index, scan.statistics.filmBaseLinear.scaled(1 / scan.light)) : nil
        }
        // Without a border anywhere the brightest shadow stands in for clear
        // film. It is the same for every frame, so differences still hold.
        let shared = borders.isEmpty
            ? scans.map { $0.statistics.apertureHighlightLinear!.scaled(1 / $0.light) }.brightest
            : borders.map(\.1).median
        if borders.count >= minimumFrames {
            for (index, base) in borders { frames[index].baseDensity = base.density(under: shared).average }
        }

        var densities: [(index: Int, middle: Double, densest: RGBValue)] = []
        for scan in scans {
            let statistics = scan.statistics
            let highlight = statistics.apertureHighlightLinear!
            let own = statistics.filmBaseSource == .filmBorder ? statistics.filmBaseLinear : shared.scaled(scan.light)
            let base = [own, highlight].brightest
            let densest = statistics.maximumDensityLinear.density(under: base)
            // Halfway between the deepest shadow and the brightest highlight.
            let middle = (max(0, highlight.density(under: base).average) + max(0, densest.average)) / 2
            densities.append((scan.index, middle, densest))
        }
        let middle = LinearDensityAnalyzer.median(densities.map(\.middle))
        for frame in densities {
            frames[frame.index].exposure = (frame.middle - middle) / filmGamma / densityPerStop
        }

        guard colour else { return }
        // The layers of a film do not gain density equally. Comparing their
        // shares keeps a thin or dense frame from looking tinted.
        let coloured = densities.filter { $0.densest.average >= minimumCastDensity }
        guard coloured.count >= minimumFrames else { return }
        let share = coloured.map { $0.densest.scaled(1 / $0.densest.average) }.median
        let scale = 1 / max(share.average, 0.000_001)
        for frame in coloured {
            let level = frame.densest.average * scale
            let red = (frame.densest.red - level * share.red) / castGamma / densityPerStop
            let green = (frame.densest.green - level * share.green) / castGamma / densityPerStop
            let blue = (frame.densest.blue - level * share.blue) / castGamma / densityPerStop
            let warmth = (red - blue) * miredPerStop
            frames[frame.index].warmth = warmth
            frames[frame.index].tint = (green - (red + blue) / 2) * densityPerStop * 100 - warmth * greenPerMired
            frames[frame.index].cast = greyCard(red: red, green: green, blue: blue)
        }
    }

    private static func greyCard(red: Double, green: Double, blue: Double) -> RGBValue {
        func encoded(_ stops: Double) -> Double {
            let linear = min(1, 0.34 * pow(2, min(2, max(-2, stops))))
            return linear <= 0.003_130_8 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
        }
        return RGBValue(red: encoded(red), green: encoded(green), blue: encoded(blue))
    }

    /// Three robust standard deviations, within what is always and what is
    /// never worth pointing out.
    private static func limit(_ deviations: [Double], floor: Double, ceiling: Double) -> Double {
        guard !deviations.isEmpty else { return floor }
        let spread = LinearDensityAnalyzer.median(deviations.map(abs)) * 1.482_6
        return min(ceiling, max(floor, spread * 3))
    }
}

private extension RGBValue {
    func scaled(_ factor: Double) -> RGBValue {
        RGBValue(red: red * factor, green: green * factor, blue: blue * factor)
    }

    func density(under base: RGBValue) -> RGBValue {
        let floor = 1e-9
        return RGBValue(red: log10(max(base.red, floor) / max(red, floor)),
                        green: log10(max(base.green, floor) / max(green, floor)),
                        blue: log10(max(base.blue, floor) / max(blue, floor)))
    }
}

private extension [RGBValue] {
    var median: RGBValue {
        RGBValue(red: LinearDensityAnalyzer.median(map(\.red)), green: LinearDensityAnalyzer.median(map(\.green)),
                 blue: LinearDensityAnalyzer.median(map(\.blue)))
    }

    var brightest: RGBValue {
        RGBValue(red: map(\.red).max() ?? 0, green: map(\.green).max() ?? 0, blue: map(\.blue).max() ?? 0)
    }
}
