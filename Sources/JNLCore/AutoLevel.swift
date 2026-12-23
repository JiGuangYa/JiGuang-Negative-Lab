import Foundation

/// What a frame is levelled by.
public enum LevelReference: String, CaseIterable, Codable, Hashable, Sendable {
    /// The horizon and the walls in the picture; without them the frame.
    case automatic
    case picture
    /// The edges of the exposed frame on the film.
    case frame
}

/// A straight edge found on the scan. Points are normalized to the scan and
/// have a top-left origin.
public struct LevelLine: Hashable, Sendable {
    public let start: NormalizedPoint
    public let end: NormalizedPoint

    public init(start: NormalizedPoint, end: NormalizedPoint) {
        self.start = start
        self.end = end
    }

    var middle: NormalizedPoint { NormalizedPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2) }
}

/// How far a frame has to be turned, and the edges that say so.
public struct LevelReading: Hashable, Sendable {
    /// Clockwise on screen, for `FilmAdjustments.straightenDegrees`.
    public let degrees: Double
    /// `.picture` or `.frame`.
    public let reference: LevelReference
    public let lines: [LevelLine]

    public init(degrees: Double, reference: LevelReference, lines: [LevelLine]) {
        self.degrees = degrees
        self.reference = reference
        self.lines = lines
    }
}

public struct LevelReadings: Hashable, Sendable {
    public let picture: LevelReading?
    public let frame: LevelReading?

    public init(picture: LevelReading?, frame: LevelReading?) {
        self.picture = picture
        self.frame = frame
    }

    public subscript(reference: LevelReference) -> LevelReading? {
        switch reference {
        case .automatic: picture ?? frame
        case .picture: picture
        case .frame: frame
        }
    }
}

/// Finds the turn that makes a frame level. Works on the light of the scan, so
/// neither the development of a photo nor the renderer has a say in it.
///
/// Long straight edges vote for an angle: level ones for the horizon, upright
/// ones for walls and trees. A camera that looked up makes uprights lean
/// towards each other; their lean may therefore change evenly across the
/// picture, and the middle counts.
public enum LevelFinder {
    /// A picture that is tilted further than this was meant to be.
    public static let maximumDegrees = 10.0
    /// A smaller turn costs more at the edges than anyone can see.
    public static let minimumDegrees = 0.15

    /// - Parameters:
    ///   - aperture: The exposed frame on the scan.
    ///   - mapper: How the photo is displayed now, but not straightened.
    public static func readings(
        of scan: ScanMap, aperture: NormalizedRect, mapper: PreviewCoordinateMapper
    ) -> LevelReadings {
        let edges = Edges(scan)
        let segments = edges.segments(minimumLength: 24)
        return LevelReadings(picture: picture(segments, edges, aperture, mapper), frame: frame(segments, edges, aperture, mapper))
    }

    // MARK: Picture

    private static func picture(
        _ segments: [Edges.Segment], _ edges: Edges, _ aperture: NormalizedRect, _ mapper: PreviewCoordinateMapper
    ) -> LevelReading? {
        // The edge of the frame itself is not part of the picture.
        let margin = 0.03
        let area = NormalizedRect(
            x: aperture.x + aperture.width * margin, y: aperture.y + aperture.height * margin,
            width: aperture.width * (1 - 2 * margin), height: aperture.height * (1 - 2 * margin)
        )
        let votes = segments
            .filter { area.holds($0.line.middle) }
            .compactMap { Vote($0, mapper) }
        guard let result = election(votes) else { return nil }
        let width = aperture.width * Double(edges.width), height = aperture.height * Double(edges.height)
        guard result.isConvincing(across: min(width, height)) else { return nil }
        return LevelReading(degrees: -result.tilt, reference: .picture, lines: result.lines)
    }

    struct Vote {
        let line: LevelLine
        /// Clockwise lean on screen, in degrees.
        let tilt: Double
        let isUpright: Bool
        /// −1 at the left or top edge of the picture, 1 at the other.
        let place: Double
        let length: Double
        let weight: Double
        /// How well a line of this length tells its own angle.
        let spread: Double

        init?(_ segment: Edges.Segment, _ mapper: PreviewCoordinateMapper) {
            let a = mapper.screenPoint(segment.line.start), b = mapper.screenPoint(segment.line.end)
            let dx = (b.x - a.x) * mapper.displayAspect, dy = b.y - a.y
            guard hypot(dx, dy) > 0 else { return nil }
            isUpright = abs(dy) > abs(dx)
            tilt = (isUpright ? -atan(dx / dy) : atan(dy / dx)) * 180 / .pi
            guard abs(tilt) <= LevelFinder.maximumDegrees + 4 else { return nil }
            line = segment.line
            place = isUpright ? a.x + b.x - 1 : a.y + b.y - 1
            length = segment.length
            // Level edges run towards the horizon from both sides in a street,
            // walls stay upright.
            weight = length * length / (1 + 2 * segment.roughness * segment.roughness) * (isUpright ? 2 : 1)
            spread = hypot(0.25, 24 / length)
        }
    }

    struct Result {
        var tilt = 0.0
        /// Change of the lean from the middle to the edge of the picture.
        var lean = 0.0
        var score = 0.0
        /// The best score of a clearly different angle.
        var rival = 0.0
        /// Length of the edges that agree, in pixels.
        var support = 0.0
        var lines = [LevelLine]()

        /// Many or long edges have to agree, the more so if others object.
        func isConvincing(across side: Double) -> Bool {
            let doubt = rival / score
            return abs(tilt) <= LevelFinder.maximumDegrees && doubt < 0.85
                && score.squareRoot() >= (0.15 + 0.25 * doubt) * side
        }
    }

    static func election(_ votes: [Vote]) -> Result? {
        guard !votes.isEmpty else { return nil }
        func score(_ tilt: Double, _ lean: Double) -> Double {
            var sum = 0.0
            for vote in votes {
                let off = (vote.tilt - tilt - (vote.isUpright ? lean * vote.place : 0)) / vote.spread
                if abs(off) < 3 { sum += vote.weight * exp(-off * off / 2) }
            }
            // Uprights that agree without leaning are the simpler story, and
            // hands are steadier than a large tilt.
            return sum * (1 - 0.06 * abs(lean)) * exp(-tilt * tilt / 45)
        }
        let leans = votes.contains(where: \.isUpright) ? Array(stride(from: -8.0, through: 8, by: 1)) : [0]
        let limit = maximumDegrees + 2
        var best = Result()
        var profile = [(tilt: Double, score: Double)]()
        for tilt in stride(from: -limit, through: limit, by: 0.1) {
            var top = (lean: 0.0, score: 0.0)
            for lean in leans {
                let value = score(tilt, lean)
                if value > top.score { top = (lean, value) }
            }
            profile.append((tilt, top.score))
            if top.score > best.score { best = Result(tilt: tilt, lean: top.lean, score: top.score) }
        }
        guard best.score > 0 else { return nil }
        best.rival = profile.filter { abs($0.tilt - best.tilt) > 1.2 }.map(\.score).max() ?? 0

        // The edges that agree settle the last tenth.
        let friends = votes.filter {
            abs($0.tilt - best.tilt - ($0.isUpright ? best.lean * $0.place : 0)) < min(1.2, 2 * $0.spread)
        }
        let total = friends.reduce(0) { $0 + $1.weight / $1.spread }
        guard total > 0 else { return nil }
        best.tilt = friends.reduce(0) {
            $0 + $1.weight / $1.spread * ($1.tilt - ($1.isUpright ? best.lean * $1.place : 0))
        } / total
        best.support = friends.reduce(0) { $0 + $1.length }
        best.lines = friends.sorted { $0.weight > $1.weight }.prefix(8).map(\.line)
        return best
    }

    // MARK: Frame

    /// Two or more edges of the exposed frame, if they are square.
    private static func frame(
        _ segments: [Edges.Segment], _ edges: Edges, _ aperture: NormalizedRect, _ mapper: PreviewCoordinateMapper
    ) -> LevelReading? {
        let top = 1 - aperture.y - aperture.height
        let sides: [(isUpright: Bool, place: Double)] = [
            (false, top), (false, top + aperture.height), (true, aperture.x), (true, aperture.x + aperture.width)
        ]
        var tilts = [(tilt: Double, length: Double)]()
        var lines = [LevelLine]()
        for side in sides where side.place > 0.004 && side.place < 0.996 {
            let along = side.isUpright ? aperture.height * Double(edges.height) : aperture.width * Double(edges.width)
            let found = segments.filter { segment in
                let middle = segment.line.middle
                return segment.isUpright == side.isUpright && segment.length > 0.12 * along
                    && abs((side.isUpright ? middle.x : middle.y) - side.place) < 0.03
            }.compactMap { Vote($0, mapper) }
            guard let longest = found.max(by: { $0.length < $1.length }) else { continue }
            let friends = found.filter { abs($0.tilt - longest.tilt) < 0.7 }
            let length = friends.reduce(0) { $0 + $1.length }
            guard length > 0.3 * along else { continue }
            tilts.append((friends.reduce(0) { $0 + $1.tilt * $1.length } / length, length))
            lines.append(longest.line)
        }
        guard tilts.count > 1, let least = tilts.map(\.tilt).min(), let most = tilts.map(\.tilt).max(),
              most - least < 1 else { return nil }
        let total = tilts.reduce(0) { $0 + $1.length }
        let tilt = tilts.reduce(0) { $0 + $1.tilt * $1.length } / total
        guard abs(tilt) <= maximumDegrees else { return nil }
        return LevelReading(degrees: -tilt, reference: .frame, lines: lines)
    }
}

private extension NormalizedRect {
    /// For a point with a top-left origin.
    func holds(_ point: NormalizedPoint) -> Bool {
        point.x >= x && point.x <= x + width && 1 - point.y >= y && 1 - point.y <= y + height
    }
}

public extension PreviewCoordinateMapper {
    /// Where a point of the scan (top-left origin) is on screen, also when it
    /// lies outside the picture.
    func screenPoint(_ point: NormalizedPoint) -> NormalizedPoint {
        let v = sourceViewport
        let x = (point.x - v.x) / v.width, y = (point.y - (1 - v.y - v.height)) / v.height
        // `oriented` stays within the picture; its corners give the turn.
        func corner(_ x: Double, _ y: Double) -> NormalizedPoint {
            NormalizedPoint(x: x, y: y).oriented(quarterTurns: quarterTurns, horizontallyFlipped: horizontallyFlipped)
        }
        let origin = corner(0, 0), right = corner(1, 0), down = corner(0, 1)
        return displayPoint(forOrientedPoint: NormalizedPoint(
            x: origin.x + x * (right.x - origin.x) + y * (down.x - origin.x),
            y: origin.y + x * (right.y - origin.y) + y * (down.y - origin.y)
        ))
    }
}

/// Nearly level and nearly upright straight edges of a scan.
struct Edges {
    struct Segment {
        let line: LevelLine
        let isUpright: Bool
        /// In pixels of the scan map.
        let length: Double
        /// How far the edge strays from a straight line, in pixels.
        let roughness: Double
    }

    let width: Int
    let height: Int
    /// Across the edge, in density per pixel. Zero where there is no edge.
    private var strength: [Float]
    /// Sideways per step along the edge.
    private var slope: [Float]
    /// 1, −1: level edges, darker above or below. 2, −2: upright ones.
    private var family: [Int8]

    /// Edges further than about 16° from level or upright are left out.
    private static let steepest: Float = 0.29
    /// How much the direction may change along an edge.
    private static let tolerance: Float = 0.13

    init(_ scan: ScanMap) {
        let width = scan.width, height = scan.height
        self.width = width
        self.height = height
        let count = width * height
        strength = [Float](repeating: 0, count: count)
        slope = strength
        family = [Int8](repeating: 0, count: count)
        guard width > 8, height > 8 else { return }

        let density = Self.smoothed(scan.density, width, height)
        var magnitudes = [Float]()
        magnitudes.reserveCapacity(count / 4)
        for y in 1..<height - 1 {
            for x in 1..<width - 1 {
                let i = y * width + x
                let nw = density[i - width - 1], n = density[i - width], ne = density[i - width + 1]
                let w = density[i - 1], e = density[i + 1]
                let sw = density[i + width - 1], s = density[i + width], se = density[i + width + 1]
                let gx = (3 * (ne + se - nw - sw) + 10 * (e - w)) / 32
                let gy = (3 * (sw + se - nw - ne) + 10 * (s - n)) / 32
                let size = (gx * gx + gy * gy).squareRoot()
                if (x + y) & 3 == 0 { magnitudes.append(size) }
                if abs(gx) <= Self.steepest * abs(gy) {
                    slope[i] = -gx / gy
                    family[i] = gy > 0 ? 1 : -1
                } else if abs(gy) <= Self.steepest * abs(gx) {
                    slope[i] = -gy / gx
                    family[i] = gx > 0 ? 2 : -2
                }
                strength[i] = size
            }
        }
        // Grain and gentle gradients are not edges.
        magnitudes.sort()
        let floor = max(0.008, 1.5 * magnitudes[magnitudes.count / 2])
        for i in 0..<count where !(strength[i] > floor) || family[i] == 0 {
            strength[i] = 0
            family[i] = 0
        }
    }

    /// Binomial, five pixels wide.
    private static func smoothed(_ values: [Float], _ width: Int, _ height: Int) -> [Float] {
        var rows = values, result = values
        for y in 0..<height {
            let r = y * width
            for x in 2..<width - 2 {
                let i = r + x
                rows[i] = (values[i - 2] + values[i + 2] + 4 * (values[i - 1] + values[i + 1]) + 6 * values[i]) / 16
            }
        }
        for y in 2..<height - 2 {
            for x in 0..<width {
                let i = y * width + x
                result[i] = (rows[i - 2 * width] + rows[i + 2 * width]
                    + 4 * (rows[i - width] + rows[i + width]) + 6 * rows[i]) / 16
            }
        }
        return result
    }

    /// Grows edges from their strongest pixels and fits a line to each.
    func segments(minimumLength: Double) -> [Segment] {
        var open = family
        var seeds = [Int32]()
        for i in 0..<family.count where family[i] != 0 { seeds.append(Int32(i)) }
        seeds.sort { (strength[Int($0)], $1) > (strength[Int($1)], $0) }
        var result = [Segment]()
        var region = [Int]()
        for seed in seeds {
            let first = Int(seed)
            let kind = open[first]
            guard kind != 0 else { continue }
            open[first] = 0
            region.removeAll(keepingCapacity: true)
            region.append(first)
            var weight = strength[first]
            var sum = weight * slope[first]
            var next = 0
            while next < region.count {
                let i = region[next]
                next += 1
                let mean = sum / weight
                // The border pixels have no gradient, so neighbours exist.
                for neighbour in [i - width - 1, i - width, i - width + 1, i - 1, i + 1, i + width - 1, i + width, i + width + 1]
                where open[neighbour] == kind && abs(slope[neighbour] - mean) < Self.tolerance {
                    open[neighbour] = 0
                    region.append(neighbour)
                    weight += strength[neighbour]
                    sum += strength[neighbour] * slope[neighbour]
                }
            }
            if Double(region.count) >= minimumLength, let segment = fit(region, isUpright: abs(kind) == 2),
               segment.length >= minimumLength {
                result.append(segment)
            }
        }
        return result
    }

    private func fit(_ region: [Int], isUpright: Bool) -> Segment? {
        // `u` runs along the edge, `v` across it.
        var n = 0.0, su = 0.0, sv = 0.0
        var least = Double.infinity, most = -Double.infinity
        func place(_ i: Int) -> (u: Double, v: Double) {
            let x = Double(i % width) + 0.5, y = Double(i / width) + 0.5
            return isUpright ? (y, x) : (x, y)
        }
        for i in region {
            let p = place(i), w = Double(strength[i])
            n += w
            su += w * p.u
            sv += w * p.v
            least = min(least, p.u)
            most = max(most, p.u)
        }
        let mu = su / n, mv = sv / n
        var uu = 0.0, uv = 0.0, vv = 0.0
        for i in region {
            let p = place(i), w = Double(strength[i])
            uu += w * (p.u - mu) * (p.u - mu)
            uv += w * (p.u - mu) * (p.v - mv)
            vv += w * (p.v - mv) * (p.v - mv)
        }
        guard uu > 0 else { return nil }
        let slant = uv / uu
        let roughness = max(0, (vv - slant * uv) / n).squareRoot()
        let span = most - least + 1
        // An edge is a few pixels wide and has few gaps.
        guard roughness < 1.2 + 0.012 * span, Double(region.count) > 1.2 * span else { return nil }
        func point(_ u: Double) -> NormalizedPoint {
            let v = mv + slant * (u - mu)
            return NormalizedPoint(x: (isUpright ? v : u) / Double(width), y: (isUpright ? u : v) / Double(height))
        }
        return Segment(line: LevelLine(start: point(least), end: point(most)), isUpright: isUpright,
                       length: span * (1 + slant * slant).squareRoot(), roughness: roughness)
    }
}
