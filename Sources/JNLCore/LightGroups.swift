import Foundation

/// Frames of a roll that were probably taken in similar light.
public struct LightGroup: Codable, Hashable, Sendable {
    public var ids: [UUID]
    /// Where on the roll they are: "5–11", "14".
    public var spans: [String]
    /// How the light differs from the middle of the roll, if it does.
    public var tendencies: [RollConsistencyIssue]
    /// A grey card in this light.
    public var cast: RGBValue
}

/// Sorts the frames of a roll by the colour of their light. It only compares
/// what the scans show: a red wall looks like warm light, so this is a help
/// for selecting photos and never changes one.
public struct LightGroups: Codable, Hashable, Sendable {
    public static let minimumFrames = 6
    /// The widest difference inside a group, in mired and in CC units.
    static let warmthWidth = 44.0
    static let tintWidth = 15.0
    /// Neighbours on the film were often taken in the same place.
    static let neighbourDistance = 0.92
    /// Below these a group is as warm and as green as the roll.
    static let warmthTendency = 20.0
    static let tintTendency = 7.0

    /// In the order of the roll. Nothing if too few frames can be compared.
    public private(set) var groups: [LightGroup] = []
    /// Frames that are alone with their light or show no colour to measure.
    public private(set) var ungrouped = 0
    public private(set) var measured = 0

    public init(_ frames: [RollConsistencyFrame]) {
        let known = frames.filter { $0.warmth != nil && $0.tint != nil && $0.cast != nil }
        measured = known.count
        ungrouped = frames.count
        guard known.count >= Self.minimumFrames else { return }
        let sets = Self.cluster(known).filter { $0.count > 1 }.map { $0.map { known[$0] }.sorted { $0.number < $1.number } }
        groups = sets.sorted { $0[0].number < $1[0].number }.map(Self.group)
        ungrouped = frames.count - groups.reduce(0) { $0 + $1.ids.count }
    }

    /// Complete linkage: any two frames of a group are close to each other,
    /// so a slow change of the light never chains different ones together.
    private static func cluster(_ frames: [RollConsistencyFrame]) -> [[Int]] {
        let count = frames.count
        var members = (0..<count).map { [$0] }
        var active = Array(0..<count)
        var distance = [Double](repeating: 0, count: count * count)
        var touches = [Bool](repeating: false, count: count * count)
        for a in 0..<count {
            for b in 0..<count where a != b {
                let warmth = (frames[a].warmth! - frames[b].warmth!) / warmthWidth
                let tint = (frames[a].tint! - frames[b].tint!) / tintWidth
                distance[a * count + b] = (warmth * warmth + tint * tint).squareRoot()
                touches[a * count + b] = abs(frames[a].number - frames[b].number) == 1
            }
        }
        while active.count > 1 {
            var best = Double.infinity, pair = (0, 0)
            for (index, a) in active.enumerated() {
                for b in active[(index + 1)...] {
                    let value = distance[a * count + b] * (touches[a * count + b] ? neighbourDistance : 1)
                    if value < best { best = value; pair = (a, b) }
                }
            }
            guard best <= 1 else { break }
            let (a, b) = pair
            members[a] += members[b]
            active.removeAll { $0 == b }
            for other in active where other != a {
                let far = max(distance[a * count + other], distance[b * count + other])
                let near = touches[a * count + other] || touches[b * count + other]
                distance[a * count + other] = far
                distance[other * count + a] = far
                touches[a * count + other] = near
                touches[other * count + a] = near
            }
        }
        return active.map { members[$0] }
    }

    private static func group(_ frames: [RollConsistencyFrame]) -> LightGroup {
        let warmth = LinearDensityAnalyzer.median(frames.map { $0.warmth! }), tint = LinearDensityAnalyzer.median(frames.map { $0.tint! })
        var tendencies: [RollConsistencyIssue] = []
        if abs(warmth) >= warmthTendency { tendencies.append(warmth > 0 ? .warm : .cool) }
        if abs(tint) >= tintTendency { tendencies.append(tint > 0 ? .green : .magenta) }
        func mean(_ channel: (RGBValue) -> Double) -> Double {
            frames.reduce(0) { $0 + channel($1.cast!) } / Double(frames.count)
        }
        return LightGroup(ids: frames.map(\.id), spans: spans(frames.map(\.number)), tendencies: tendencies,
                          cast: RGBValue(red: mean { $0.red }, green: mean { $0.green }, blue: mean { $0.blue }))
    }

    public static func spans(_ numbers: [Int]) -> [String] {
        var ranges: [ClosedRange<Int>] = []
        for number in numbers {
            if let last = ranges.last, last.upperBound == number - 1 {
                ranges[ranges.count - 1] = last.lowerBound...number
            } else {
                ranges.append(number...number)
            }
        }
        return ranges.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }
    }
}
