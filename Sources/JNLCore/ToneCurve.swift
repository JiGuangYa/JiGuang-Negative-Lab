import Foundation

/// A point of a tone curve. Both axes are display values from 0 to 1.
public struct CurvePoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
}

public enum CurveChannel: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case master, red, green, blue
    public var id: String { rawValue }
}

/// Starting points for the master curve.
public enum CurveStyle: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case linear, soft, strong, faded, bright
    public var id: String { rawValue }

    public var points: [CurvePoint] {
        switch self {
        case .linear: ToneCurve.line
        case .soft: [.init(0, 0), .init(0.25, 0.215), .init(0.75, 0.79), .init(1, 1)]
        case .strong: [.init(0, 0), .init(0.25, 0.17), .init(0.75, 0.835), .init(1, 1)]
        // Aged paper: black never gets deep and white never gets bare.
        case .faded: [.init(0, 0.075), .init(0.25, 0.25), .init(0.75, 0.77), .init(1, 0.965)]
        case .bright: [.init(0, 0), .init(0.4, 0.47), .init(1, 1)]
        }
    }
}

/// Tone curves of the finished picture: one for all channels and one each for
/// red, green and blue. The channel curves come first, as in other editors, so
/// the master curve sees colours that are already balanced.
public struct ToneCurve: Codable, Hashable, Sendable {
    public var master: [CurvePoint]
    public var red: [CurvePoint]
    public var green: [CurvePoint]
    public var blue: [CurvePoint]

    public static let line = [CurvePoint(0, 0), CurvePoint(1, 1)]
    public static let maximumPoints = 10
    /// Points closer than this would turn the curve into a step.
    public static let minimumGap = 0.02
    /// Steps of the table both renderers read, with straight lines between.
    public static let tableSteps = 1024

    public init(
        master: [CurvePoint] = line, red: [CurvePoint] = line, green: [CurvePoint] = line, blue: [CurvePoint] = line
    ) {
        self.master = master
        self.red = red
        self.green = green
        self.blue = blue
    }

    public subscript(channel: CurveChannel) -> [CurvePoint] {
        get {
            switch channel {
            case .master: master
            case .red: red
            case .green: green
            case .blue: blue
            }
        }
        set {
            switch channel {
            case .master: master = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    public var isNeutral: Bool { CurveChannel.allCases.allSatisfy { Self.isLine(self[$0]) } }

    public static func isLine(_ points: [CurvePoint]) -> Bool {
        normalized(points).allSatisfy { abs($0.x - $0.y) < 1e-6 }
            && normalized(points).first?.x == 0 && normalized(points).last?.x == 1
    }

    /// Curves from other files: in order, in range and never empty.
    public var normalized: ToneCurve {
        var result = self
        for channel in CurveChannel.allCases { result[channel] = Self.normalized(self[channel]) }
        return result
    }

    public static func normalized(_ points: [CurvePoint]) -> [CurvePoint] {
        let sorted = points.filter { $0.x.isFinite && $0.y.isFinite }
            .map { CurvePoint(min(1, max(0, $0.x)), min(1, max(0, $0.y))) }
            .sorted { $0.x < $1.x }
        var kept = [CurvePoint]()
        for point in sorted where kept.last.map({ point.x - $0.x >= minimumGap - 1e-9 }) ?? true { kept.append(point) }
        if kept.count > maximumPoints { kept = Array(kept.prefix(maximumPoints - 1)) + [kept[kept.count - 1]] }
        return kept.count < 2 ? line : kept
    }

    // MARK: Shape

    /// A monotone cubic through the points: it never overshoots between two
    /// of them, so a gentle curve cannot turn tones around.
    public static func values(_ points: [CurvePoint], at inputs: [Double]) -> [Double] {
        let p = normalized(points)
        let last = p.count - 1
        let width = (0..<last).map { p[$0 + 1].x - p[$0].x }
        let slope = (0..<last).map { (p[$0 + 1].y - p[$0].y) / width[$0] }
        var tangent = [Double](repeating: 0, count: p.count)
        if last > 1 {
            for i in 1..<last where slope[i - 1] * slope[i] > 0 {
                let a = 2 * width[i] + width[i - 1]
                let b = width[i] + 2 * width[i - 1]
                tangent[i] = (a + b) / (a / slope[i - 1] + b / slope[i])
            }
        }
        func end(_ slope: Double, _ next: Double) -> Double {
            let value = (3 * slope - next) / 2
            return value * slope <= 0 ? 0 : abs(value) > 3 * abs(slope) ? 3 * slope : value
        }
        tangent[0] = last > 1 ? end(slope[0], tangent[1]) : slope[0]
        tangent[last] = last > 1 ? end(slope[last - 1], tangent[last - 1]) : slope[0]
        return inputs.map { x in
            if x <= p[0].x { return p[0].y }
            if x >= p[last].x { return p[last].y }
            let i = (p.firstIndex { $0.x > x } ?? last) - 1
            let h = width[i]
            let t = (x - p[i].x) / h
            let s = 1 - t
            let start = p[i].y * (1 + 2 * t) + h * tangent[i] * t
            let finish = p[i + 1].y * (1 + 2 * s) - h * tangent[i + 1] * s
            return min(1, max(0, start * s * s + finish * t * t))
        }
    }

    /// Red, green and blue output for evenly spaced input, `tableSteps + 1`
    /// entries. Black-and-white pictures only use the master curve.
    public func table(masterOnly: Bool = false) -> [RGBValue] {
        let inputs = (0...Self.tableSteps).map { Double($0) / Double(Self.tableSteps) }
        func output(_ points: [CurvePoint]) -> [Double] {
            Self.values(master, at: masterOnly || Self.isLine(points) ? inputs : Self.values(points, at: inputs))
        }
        let r = output(red), g = output(green), b = output(blue)
        return inputs.indices.map { RGBValue(red: r[$0], green: g[$0], blue: b[$0]) }
    }

    /// Light outside black and white, as found in wide-gamut colours, keeps
    /// its distance where the curve ends at that corner. A curve that ends
    /// lower or higher sets the black or white of the paper instead.
    public static func keepsLight(outside table: [RGBValue]) -> (below: RGBValue, above: RGBValue) {
        let first = table[0], last = table[table.count - 1]
        func below(_ value: Double) -> Double { value <= 0 ? 1 : 0 }
        func above(_ value: Double) -> Double { value >= 1 ? 1 : 0 }
        return (
            RGBValue(red: below(first.red), green: below(first.green), blue: below(first.blue)),
            RGBValue(red: above(last.red), green: above(last.green), blue: above(last.blue))
        )
    }

    // MARK: Editing

    /// A new point on the curve, without changing its shape noticeably.
    /// Nil when there is no room left.
    public static func inserting(at x: Double, in points: [CurvePoint]) -> (points: [CurvePoint], index: Int)? {
        var result = normalized(points)
        guard result.count < maximumPoints, x.isFinite,
              result.allSatisfy({ abs($0.x - x) >= minimumGap }), x > 0, x < 1 else { return nil }
        let index = result.firstIndex { $0.x > x } ?? result.count
        result.insert(CurvePoint(x, values(points, at: [x])[0]), at: index)
        return (result, index)
    }

    /// Neighbours keep their distance; a point cannot be dragged past them.
    public static func moving(_ index: Int, to point: CurvePoint, in points: [CurvePoint]) -> [CurvePoint] {
        var result = points
        guard result.indices.contains(index), point.x.isFinite, point.y.isFinite else { return points }
        let low = index == 0 ? 0 : result[index - 1].x + minimumGap
        let high = index == result.count - 1 ? 1 : result[index + 1].x - minimumGap
        result[index] = CurvePoint(min(high, max(low, point.x)), min(1, max(0, point.y)))
        return result
    }

    /// The two ends cannot be removed; they go back to their corner.
    public static func removing(_ index: Int, from points: [CurvePoint]) -> [CurvePoint] {
        var result = points
        guard result.indices.contains(index) else { return points }
        if index == 0 { result[0] = line[0] }
        else if index == result.count - 1 { result[index] = line[1] }
        else { result.remove(at: index) }
        return result
    }
}

/// One press on the curve until the button is released. A press takes the
/// point under the pointer, or puts a new one on the curve above it, and keeps
/// the distance between pointer and point, so nothing jumps.
public struct CurveDrag: Hashable, Sendable {
    public let index: Int
    private let start: [CurvePoint]
    private let dx, dy: Double
    /// How far outside the diagram a point has to be pulled to drop it.
    public static let dropDistance = 0.15

    /// `reach` is how close to a point the press has to be, in the same units.
    public init?(at press: CurvePoint, in points: [CurvePoint], reach: Double) {
        let points = ToneCurve.normalized(points)
        func distance(_ point: CurvePoint) -> Double { hypot(point.x - press.x, point.y - press.y) }
        let nearest = points.indices.min { distance(points[$0]) < distance(points[$1]) }
        if let nearest, distance(points[nearest]) <= reach {
            index = nearest
            start = points
        } else if let new = ToneCurve.inserting(at: press.x, in: points) {
            index = new.index
            start = new.points
        } else if let above = points.firstIndex(where: { abs($0.x - press.x) < ToneCurve.minimumGap }) {
            // No room beside this point: the press means the point itself.
            index = above
            start = points
        } else {
            return nil
        }
        dx = start[index].x - press.x
        dy = start[index].y - press.y
    }

    /// The curve with the pointer at `location`. The two ends cannot be
    /// dropped; any other point is gone while the pointer is far outside.
    public func points(at location: CurvePoint) -> (points: [CurvePoint], index: Int?) {
        let outside = max(-location.x, location.x - 1, -location.y, location.y - 1)
        if outside > Self.dropDistance, index > 0, index < start.count - 1 {
            return (ToneCurve.removing(index, from: start), nil)
        }
        return (ToneCurve.moving(index, to: CurvePoint(location.x + dx, location.y + dy), in: start), index)
    }
}
