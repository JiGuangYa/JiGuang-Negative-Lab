import Foundation

/// Log density of a shot, reduced by a whole number of pixels.
struct StitchPlane: Sendable {
    let width: Int
    let height: Int
    let step: Int
    let values: [Float]

    static let floor: Float = 1 / 8192

    init(_ shot: StitchShot, step: Int) throws {
        let pixels = try shot.reduced(by: step)
        width = shot.width / step
        height = shot.height / step
        self.step = step
        values = pixels.map { log2(max(Self.floor, ($0.x + $0.y + $0.z) / 3)) }
    }

    init(width: Int, height: Int, step: Int, values: [Float]) {
        self.width = width
        self.height = height
        self.step = step
        self.values = values
    }

    /// Without the slow changes of light and scene, and without the hard
    /// edges of a holder taking over.
    func detail(radius: Int) -> StitchPlane {
        func blurred(_ input: [Float], _ length: Int, _ lines: Int, _ along: Int, _ across: Int) -> [Float] {
            var out = input
            for line in 0..<lines {
                var sum: Float = 0
                let start = line * across
                func at(_ i: Int) -> Float { input[start + min(length - 1, max(0, i)) * along] }
                for i in -radius...radius { sum += at(i) }
                for i in 0..<length {
                    out[start + i * along] = sum / Float(2 * radius + 1)
                    sum += at(i + radius + 1) - at(i - radius)
                }
            }
            return out
        }
        let smooth = blurred(blurred(values, width, height, 1, width), height, width, width, 1)
        let sharp = zip(values, smooth).map { min(0.5, max(-0.5, $0 - $1)) }
        return StitchPlane(width: width, height: height, step: step, values: sharp)
    }
}

/// How the camera saw the film. The film lies in one plane and moves in it,
/// so tilt and lens distortion are the same for every shot; only the place,
/// the turn and a little scale are its own. Lengths are half long edges.
public struct StitchGeometry: Equatable, Sendable {
    public struct Placement: Equatable, Sendable {
        public var a = 1.0, b = 0.0, x = 0.0, y = 0.0

        public init(a: Double = 1, b: Double = 0, x: Double = 0, y: Double = 0) {
            self.a = a
            self.b = b
            self.x = x
            self.y = y
        }

        public init(degrees: Double, scale: Double = 1, x: Double, y: Double) {
            self.init(a: cos(degrees * .pi / 180) * scale, b: sin(degrees * .pi / 180) * scale, x: x, y: y)
        }

        func applied(_ v: SIMD2<Double>) -> SIMD2<Double> { SIMD2(a * v.x - b * v.y + x, b * v.x + a * v.y + y) }
        func undone(_ f: SIMD2<Double>) -> SIMD2<Double> {
            let d = f - SIMD2(x, y), n = a * a + b * b
            return SIMD2((a * d.x + b * d.y) / n, (a * d.y - b * d.x) / n)
        }
        /// First this one, then the other.
        func followed(by o: Self) -> Self {
            let t = o.applied(SIMD2(x, y))
            return Self(a: o.a * a - o.b * b, b: o.b * a + o.a * b, x: t.x, y: t.y)
        }
        var inverse: Self {
            let n = a * a + b * b, t = undone(.zero)
            return Self(a: a / n, b: -b / n, x: t.x, y: t.y)
        }
    }

    public var tilt = SIMD2<Double>.zero
    public var distortion = 0.0
    public var shots: [Placement]

    public init(tilt: SIMD2<Double> = .zero, distortion: Double = 0, shots: [Placement]) {
        self.tilt = tilt
        self.distortion = distortion
        self.shots = shots
    }

    /// From a point of a shot, measured from its centre, to the film.
    public func film(_ shot: Int, _ u: SIMD2<Double>) -> SIMD2<Double> {
        let straight = u * (1 + distortion * (u.x * u.x + u.y * u.y))
        return shots[shot].applied(straight / (1 + tilt.x * straight.x + tilt.y * straight.y))
    }

    public func shot(_ shot: Int, _ film: SIMD2<Double>) -> SIMD2<Double> {
        let v = shots[shot].undone(film)
        let straight = v / max(0.1, 1 - tilt.x * v.x - tilt.y * v.y)
        var u = straight
        if distortion != 0 {
            for _ in 0..<6 { u = straight / max(0.2, 1 + distortion * (u.x * u.x + u.y * u.y)) }
        }
        return u
    }

    var parameters: [Double] {
        get { [tilt.x, tilt.y, distortion] + shots.dropFirst().flatMap { [$0.a, $0.b, $0.x, $0.y] } }
        set {
            tilt = SIMD2(newValue[0], newValue[1])
            distortion = newValue[2]
            for i in 1..<shots.count {
                let p = 3 + (i - 1) * 4
                shots[i] = Placement(a: newValue[p], b: newValue[p + 1], x: newValue[p + 2], y: newValue[p + 3])
            }
        }
    }
}

struct StitchMatch: Sendable {
    let first: Int
    let second: Int
    let u: SIMD2<Double>
    let v: SIMD2<Double>
    let weight: Double
}

struct StitchAlignment: Sendable {
    let geometry: StitchGeometry
    /// Pairs of shots that show the same film.
    let pairs: [(first: Int, second: Int)]
    /// Typical distance of a detail between two shots, in pixels.
    let residual: Double
    let matches: Int
}

/// Finds where every shot lies on the film.
struct StitchAligner {
    let width: Int
    let height: Int
    var half: Double { Double(max(width, height)) / 2 }

    private func point(_ plane: StitchPlane, _ x: Double, _ y: Double) -> SIMD2<Double> {
        SIMD2((x + 0.5) * Double(plane.step) - Double(width) / 2, (y + 0.5) * Double(plane.step) - Double(height) / 2) / half
    }
    private func pixel(_ plane: StitchPlane, _ u: SIMD2<Double>) -> SIMD2<Double> {
        (u * half + SIMD2(Double(width), Double(height)) / 2) / Double(plane.step) - 0.5
    }

    static func step(_ width: Int, _ height: Int, edge: Int) -> Int { max(1, (max(width, height) + edge - 1) / edge) }

    func align(_ shots: [StitchShot], progress: (Double) -> Void) throws -> StitchAlignment {
        let coarse = Self.step(width, height, edge: 320), medium = Self.step(width, height, edge: 1300)
        let fine = max(width, height) > 3000 ? 2 : 1
        var levels: [Int] = [coarse]
        for step in [medium, fine] where step < levels.last! { levels.append(step) }

        let small = try shots.map { try StitchPlane($0, step: coarse) }
        let sharp = small.map { $0.detail(radius: 6) }
        let closer = levels.count > 1 ? try shots.map { try StitchPlane($0, step: levels[1]) } : small
        let links = try links(sharp, small, closer) { progress(0.3 * $0) }
        var geometry = try chain(links, count: shots.count)
        if shots.count > 1, (1..<shots.count).allSatisfy({ sharesAll(geometry, 0, $0) }) { throw StitchProblem.samePart }

        var pairs: [(Int, Int)] = []
        var matches: [StitchMatch] = [], residual = 0.0
        for (index, step) in levels.enumerated() {
            let planes = index == 0 ? small : index == 1 ? closer : try shots.map { try StitchPlane($0, step: step) }
            for round in 0..<(index == 0 ? 5 : 2) {
                pairs = []
                for i in shots.indices { for j in shots.indices where j > i && overlap(geometry, i, j) > 0.03 { pairs.append((i, j)) } }
                matches = []
                for (i, j) in pairs {
                    matches += try measure(planes[i], planes[j], i, j, geometry, reach: index == 0 && round < 2 ? 5 : 3)
                }
                // The lens only shows once the shots nearly fit.
                (geometry, residual) = try solve(geometry, matches, rigid: index == 0 && round < 3)
            }
            progress(0.3 + 0.7 * Double(index + 1) / Double(levels.count))
        }

        try check(shots, geometry, pairs, matches, step: levels.last!)
        return StitchAlignment(geometry: geometry, pairs: pairs, residual: residual, matches: matches.count)
    }

    // MARK: Does it belong together?

    /// What the overlap of two shots says about the place that was found.
    struct Evidence: Equatable, Sendable {
        /// Places with detail in both directions, well above the noise.
        var places = 0
        /// Of these, the ones that look the same in both shots, and those
        /// that show something else.
        var same = 0, other = 0
        /// Parts of the overlap, of sixteen, with the same detail.
        var parts = 0
        /// Typical distance of a detail, in pixels.
        var distance = Double.infinity

        /// Fewer places prove nothing.
        static let enough = 24

        /// Dust, flare and flat sky cost a few places, another picture
        /// nearly all of them.
        var agrees: Bool {
            places >= Self.enough && parts >= 4 && same * 10 >= places * 7 && other * 100 <= places * 12
        }
    }

    /// A wrong picture is worse than none, so the shots have to prove that
    /// they show the same film. Neighbouring frames, sprocket holes and sky
    /// agree here and there, but not nearly everywhere.
    private func check(_ shots: [StitchShot], _ geometry: StitchGeometry, _ pairs: [(Int, Int)], _ matches: [StitchMatch],
                       step: Int) throws {
        // Film is never quite flat, and a large sensor sees that sooner.
        let limit = max(0.3, Double(max(width, height)) / 8000)
        let planes = try shots.map { try StitchPlane($0, step: step) }
        var reached: Set<Int> = [0], fitting: [(Int, Int)] = []
        for (i, j) in pairs {
            try Task.checkCancellation()
            let evidence = evidence(planes[i], planes[j], i, j, geometry, matches)
            if evidence.agrees, evidence.distance <= limit {
                fitting.append((i, j))
            } else if evidence.places >= Evidence.enough {
                // It was the same film from afar.
                throw StitchProblem.moved
            }
        }
        while let next = fitting.firstIndex(where: { reached.contains($0.0) != reached.contains($0.1) }) {
            reached.formUnion([fitting[next].0, fitting[next].1])
        }
        guard reached.count == shots.count else { throw StitchProblem.moved }
    }

    private func evidence(_ a: StitchPlane, _ b: StitchPlane, _ i: Int, _ j: Int, _ g: StitchGeometry, _ matches: [StitchMatch]) -> Evidence {
        let radius = 12, side = 2 * radius + 1, count = side * side, border = Double(radius + 3)
        var low = SIMD2(Double.infinity, .infinity), high = -low
        func target(_ x: Double, _ y: Double) -> SIMD2<Double> { pixel(b, g.shot(j, g.film(i, point(a, x, y)))) }
        func isInside(_ x: Double, _ y: Double) -> Bool {
            let p = target(x, y)
            return p.x > border && p.y > border && p.x < Double(b.width) - border && p.y < Double(b.height) - border
        }
        let raster = 48.0
        for v in 0...Int(raster) {
            for u in 0...Int(raster) {
                let x = border + (Double(a.width) - 2 * border) * Double(u) / raster, y = border + (Double(a.height) - 2 * border) * Double(v) / raster
                guard isInside(x, y) else { continue }
                low = SIMD2(min(low.x, x), min(low.y, y))
                high = SIMD2(max(high.x, x), max(high.y, y))
            }
        }
        var result = Evidence()
        let span = high - low
        guard span.x > 0, span.y > 0 else { return result }
        let spacing = max(Double(radius), (span.x * span.y / 600).squareRoot())
        var parts: Set<Int> = []
        var first = [Float](repeating: 0, count: count), second = first
        var y = low.y
        while y <= high.y {
            var x = low.x
            while x <= high.x {
                defer { x += spacing }
                guard isInside(x, y) else { continue }
                let cx = Int(x), cy = Int(y), place = target(Double(cx), Double(cy))
                let along = target(Double(cx + 1), Double(cy)) - place, down = target(Double(cx), Double(cy + 1)) - place
                for n in 0..<count {
                    let u = n % side - radius, v = n / side - radius, q = place + along * Double(u) + down * Double(v)
                    first[n] = a.values[(cy + v) * a.width + cx + u]
                    second[n] = stitchBilinear(b, q.x, q.y)
                }
                guard let one = Self.detail(&first, side), let two = Self.detail(&second, side) else { continue }
                // Sensor noise is another one in every shot.
                guard one.hasDetail || two.hasDetail else { continue }
                result.places += 1
                var cross: Float = 0
                for n in 0..<count { cross += first[n] * second[n] }
                let score = cross / max(1e-12, (one.energy * two.energy).squareRoot())
                if score > 0.7 {
                    result.same += 1
                    let part = (SIMD2(x, y) - low) / span * 3.999
                    parts.insert(Int(part.y) * 4 + Int(part.x))
                } else if score < 0.4 {
                    result.other += 1
                }
            }
            y += spacing
        }
        result.parts = parts.count
        let distances = matches.filter { $0.first == i && $0.second == j }.map { distance(g, $0) }.sorted()
        if !distances.isEmpty { result.distance = distances[distances.count / 2] }
        return result
    }

    /// Takes level, slope and the finest noise out of a patch, and says
    /// whether something is left that a camera would see again.
    private static func detail(_ values: inout [Float], _ side: Int) -> (energy: Float, hasDetail: Bool)? {
        level(&values, side)
        let raw = values
        var noise: Float = 0, energy: Float = 0, inner: Float = 0, xx: Float = 0, xy: Float = 0, yy: Float = 0
        for y in 0..<side {
            for x in 0..<side {
                let at = y * side + x
                guard x > 0, y > 0, x < side - 1, y < side - 1 else {
                    values[at] = 0
                    continue
                }
                var sum: Float = 0
                for v in -1...1 { for u in -1...1 { sum += raw[at + v * side + u] } }
                values[at] = sum / 9
                noise += (raw[at] - sum / 9) * (raw[at] - sum / 9)
                energy += values[at] * values[at]
                inner += 1
            }
        }
        for y in 2..<(side - 2) {
            for x in 2..<(side - 2) {
                let at = y * side + x, dx = values[at + 1] - values[at - 1], dy = values[at + side] - values[at - side]
                xx += dx * dx
                xy += dx * dy
                yy += dy * dy
            }
        }
        guard energy > 0, inner > 0 else { return nil }
        // White noise keeps a ninth of its power in the mean of nine.
        let floor = noise / 8
        let weakest = (xx + yy) / 2 - ((xx - yy) * (xx - yy) / 4 + xy * xy).squareRoot()
        return (energy, energy > 4 * floor && energy / inner > 2e-5 && weakest > 1.5 * floor)
    }

    // MARK: Where the shots lie, roughly

    private struct Link {
        let first: Int, second: Int
        /// From the second shot to the first.
        let placement: StitchGeometry.Placement
        let score: Double
    }

    /// Compares every pair. Film repeats itself: a place only counts if the
    /// details prove it, and if they prove no other place as well.
    private func links(_ planes: [StitchPlane], _ small: [StitchPlane], _ closer: [StitchPlane],
                       progress: (Double) -> Void) throws -> [Link] {
        let long = max(planes[0].width, planes[0].height)
        var size = 64
        while Double(size) < Double(long) * 1.5 { size *= 2 }
        let count = planes.count, total = Double(count * (count - 1) / 2), scale = Double(planes[0].step) / half
        var spectra = planes.map { StitchSpectrum($0, size: size) }
        try stitchTransform(&spectra)
        var links: [Link] = [], done = 0.0
        for i in 0..<count {
            for j in (i + 1)..<count {
                var proven: [Link] = []
                // First as if nothing was turned.
                for degrees in [0, -1.5, 1.5, -3, 3, -4.5, 4.5] where proven.isEmpty {
                    try Task.checkCancellation()
                    var plane = planes[j], spectrum = spectra[j]
                    if degrees != 0 {
                        plane = turned(planes[j], degrees)
                        var other = [StitchSpectrum(plane, size: size)]
                        try stitchTransform(&other)
                        spectrum = other[0]
                    }
                    for place in places(planes[i], plane, spectra[i], spectrum) {
                        var pair = StitchGeometry(shots: [.init(), .init(degrees: degrees, x: place.x * scale, y: place.y * scale)])
                        for round in 0..<3 {
                            let matches = try measure(small[i], small[j], 0, 1, pair, reach: round < 2 ? 5 : 3)
                            (pair, _) = try solve(pair, matches, rigid: true)
                        }
                        let evidence = evidence(closer[i], closer[j], 0, 1, pair, [])
                        let found = pair.shots[1]
                        guard evidence.agrees, !proven.contains(where: { abs($0.placement.x - found.x) + abs($0.placement.y - found.y) < 0.03 }) else { continue }
                        proven.append(Link(first: i, second: j, placement: found, score: Double(evidence.same)))
                    }
                }
                proven.sort { $0.score > $1.score }
                // The same rows of holes fit again one hole further on.
                if let best = proven.first, proven.dropFirst().allSatisfy({ $0.score < best.score * 0.5 }) { links.append(best) }
                done += 1
                progress(done / total)
            }
        }
        return links
    }

    /// The plane as it would have been seen without its turn.
    private func turned(_ plane: StitchPlane, _ degrees: Double) -> StitchPlane {
        let c = cos(degrees * .pi / 180), s = sin(degrees * .pi / 180)
        let cx = Double(plane.width - 1) / 2, cy = Double(plane.height - 1) / 2
        var out = [Float](repeating: 0, count: plane.values.count)
        for y in 0..<plane.height {
            for x in 0..<plane.width {
                let dx = Double(x) - cx, dy = Double(y) - cy
                let px = c * dx + s * dy + cx, py = c * dy - s * dx + cy
                guard px >= 0, py >= 0, px < Double(plane.width - 1), py < Double(plane.height - 1) else { continue }
                out[y * plane.width + x] = stitchBilinear(plane, px, py)
            }
        }
        return StitchPlane(width: plane.width, height: plane.height, step: plane.step, values: out)
    }

    /// The places where two shots may fit, the likeliest first.
    private func places(_ a: StitchPlane, _ b: StitchPlane, _ first: StitchSpectrum, _ second: StitchSpectrum)
        -> [(x: Double, y: Double, score: Double)] {
        let size = first.size
        var peaks: [(x: Int, y: Int)] = []
        // The phase alone is sharp but shows one place only. Rows of holes
        // give themselves away in the plain correlation.
        for isPlain in [false, true] {
            let surface = first.correlation(with: second, isPlain: isPlain)
            var highest: [(value: Float, x: Int, y: Int)] = []
            for y in 0..<size {
                for x in 0..<size {
                    let value = surface[y * size + x]
                    if highest.count == 14, value <= highest.last!.value { continue }
                    var isPeak = true
                    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let other = surface[((y + dy + size) % size) * size + (x + dx + size) % size]
                        if other > value { isPeak = false }
                    }
                    guard isPeak else { continue }
                    highest.append((value, x, y))
                    highest.sort { $0.value > $1.value }
                    if highest.count > 14 { highest.removeLast() }
                }
            }
            peaks += highest.map { ($0.x, $0.y) }
        }
        var found: [(x: Double, y: Double, score: Double)] = []
        for peak in peaks {
            for x in [peak.x, peak.x - size] where abs(x) < a.width {
                for y in [peak.y, peak.y - size] where abs(y) < a.height {
                    let w = a.width - abs(x), h = a.height - abs(y)
                    guard min(w, h) >= 12, w * h * 20 >= a.width * a.height else { continue }
                    let score = agreement(a, b, x, y)
                    if score > 0.28 { found.append((Double(x), Double(y), score)) }
                }
            }
        }
        found.sort { $0.score > $1.score }
        // Neighbouring peaks are one place.
        var apart: [(x: Double, y: Double, score: Double)] = []
        for one in found where !apart.contains(where: { abs($0.x - one.x) + abs($0.y - one.y) < 5 }) { apart.append(one) }
        return Array(apart.prefix(10))
    }

    /// Normalised correlation when `b` lies `x`, `y` further on `a`.
    private func agreement(_ a: StitchPlane, _ b: StitchPlane, _ x: Int, _ y: Int) -> Double {
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        a.values.withUnsafeBufferPointer { p in
            b.values.withUnsafeBufferPointer { q in
                for row in max(0, y)..<min(a.height, a.height + y) {
                    for column in max(0, x)..<min(a.width, a.width + x) {
                        let s = p[row * a.width + column], t = q[(row - y) * a.width + column - x]
                        ab += s * t
                        aa += s * s
                        bb += t * t
                    }
                }
            }
        }
        return Double(ab / max(1e-9, (aa * bb).squareRoot()))
    }

    /// Follows the surest links from the first shot to every other one.
    private func chain(_ links: [Link], count: Int) throws -> StitchGeometry {
        var placed: [Int: StitchGeometry.Placement] = [0: .init()]
        while placed.count < count {
            let open = links.filter { (placed[$0.first] == nil) != (placed[$0.second] == nil) }
            guard let link = open.max(by: { $0.score < $1.score }) else {
                // Fewer than half reached: the first shot is the odd one out.
                let missing = (0..<count).filter { placed[$0] == nil }
                throw StitchProblem.noOverlap(placed.count == 1 && count > 2 && !links.isEmpty ? [0] : missing)
            }
            if let base = placed[link.first] {
                placed[link.second] = link.placement.followed(by: base)
            } else {
                placed[link.first] = link.placement.inverse.followed(by: placed[link.second]!)
            }
        }
        return StitchGeometry(shots: (0..<count).map { placed[$0]! })
    }

    // MARK: Exactly

    /// The part of a shot that another one shows as well.
    func overlap(_ g: StitchGeometry, _ i: Int, _ j: Int) -> Double {
        var inside = 0
        for y in 0..<24 {
            for x in 0..<24 {
                let u = SIMD2((Double(x) + 0.5) / 24 * Double(width), (Double(y) + 0.5) / 24 * Double(height))
                let v = g.shot(j, g.film(i, (u - SIMD2(Double(width), Double(height)) / 2) / half))
                if abs(v.x) * half < Double(width) / 2, abs(v.y) * half < Double(height) / 2 { inside += 1 }
            }
        }
        return Double(inside) / 576
    }

    private func sharesAll(_ g: StitchGeometry, _ i: Int, _ j: Int) -> Bool { overlap(g, i, j) > 0.97 }

    private func distance(_ g: StitchGeometry, _ m: StitchMatch) -> Double {
        let d = (g.film(m.first, m.u) - g.film(m.second, m.v)) * half
        return (d.x * d.x + d.y * d.y).squareRoot()
    }

    /// Small patches with detail in both directions, moved until they agree.
    private func measure(_ a: StitchPlane, _ b: StitchPlane, _ i: Int, _ j: Int, _ g: StitchGeometry, reach: Double) throws -> [StitchMatch] {
        let radius = max(a.width, a.height) <= 400 ? 8 : 13
        let shared = max(0.01, overlap(g, i, j)) * Double(a.width * a.height)
        let spacing = max(6, (shared / 260).squareRoot())
        var places: [(x: Int, y: Int)] = []
        let border = Double(radius + 2)
        var y = border
        while y < Double(a.height) - border {
            var x = border
            while x < Double(a.width) - border {
                let target = pixel(b, g.shot(j, g.film(i, point(a, x, y))))
                if target.x > border, target.y > border, target.x < Double(b.width) - border, target.y < Double(b.height) - border {
                    places.append((Int(x), Int(y)))
                }
                x += spacing
            }
            y += spacing
        }
        let spots = places
        var found = [StitchMatch?](repeating: nil, count: spots.count)
        try found.withUnsafeMutableBufferPointer { buffer in
            let out = UnsafeSendable(value: buffer.baseAddress!)
            guard !spots.isEmpty else { return }
            try stitchParallel(spots.count) { n in
                out.value[n] = patch(a, b, i, j, g, spots[n].x, spots[n].y, radius, reach)
            }
        }
        return found.compactMap { $0 }
    }

    /// Takes the mean and an even slope out of a square patch.
    private static func level(_ values: inout [Float], _ side: Int) {
        let radius = side / 2, count = side * side
        var mean: Float = 0, sx: Float = 0, sy: Float = 0, size: Float = 0
        for n in 0..<count {
            let x = Float(n % side - radius), y = Float(n / side - radius)
            mean += values[n]
            sx += values[n] * x
            sy += values[n] * y
            size += x * x
        }
        mean /= Float(count)
        sx /= size
        sy /= size
        for n in 0..<count { values[n] -= mean + sx * Float(n % side - radius) + sy * Float(n / side - radius) }
    }

    private func patch(_ a: StitchPlane, _ b: StitchPlane, _ i: Int, _ j: Int, _ g: StitchGeometry,
                       _ cx: Int, _ cy: Int, _ radius: Int, _ reach: Double) -> StitchMatch? {
        let side = 2 * radius + 1, count = side * side
        func target(_ x: Double, _ y: Double) -> SIMD2<Double> { pixel(b, g.shot(j, g.film(i, point(a, x, y)))) }
        let x0 = Double(cx), y0 = Double(cy), centre = target(x0, y0)
        let along = target(x0 + 1, y0) - centre, down = target(x0, y0 + 1) - centre
        var template = [Float](repeating: 0, count: count), gx = template, gy = template
        var xx: Float = 0, xy: Float = 0, yy: Float = 0
        a.values.withUnsafeBufferPointer { p in
            for n in 0..<count {
                let at = (cy + n / side - radius) * a.width + cx + n % side - radius
                template[n] = p[at]
                gx[n] = (p[at + 1] - p[at - 1]) / 2
                gy[n] = (p[at + a.width] - p[at - a.width]) / 2
            }
        }
        // Falloff runs the other way on the other shot, and would push the
        // patch aside.
        Self.level(&template, side)
        Self.level(&gx, side)
        Self.level(&gy, side)
        var energy: Float = 0
        for n in 0..<count {
            energy += template[n] * template[n]
            xx += gx[n] * gx[n]
            xy += gx[n] * gy[n]
            yy += gy[n] * gy[n]
        }
        let determinant = xx * yy - xy * xy
        let weakest = (xx + yy) / 2 - ((xx - yy) * (xx - yy) / 4 + xy * xy).squareRoot()
        guard weakest > Float(count) * 2e-6, determinant > 0 else { return nil }
        var shift = SIMD2<Double>.zero, score: Float = 0
        var sample = [Float](repeating: 0, count: count)
        for _ in 0..<14 {
            let place = centre + along * shift.x + down * shift.y
            let edge = Double(radius) * 1.2 + 2
            guard place.x > edge, place.y > edge, place.x < Double(b.width) - edge - 1, place.y < Double(b.height) - edge - 1 else { return nil }
            for n in 0..<count {
                let q = place + along * Double(n % side - radius) + down * Double(n / side - radius)
                sample[n] = stitchCubic(b, q.x, q.y)
            }
            Self.level(&sample, side)
            var cross: Float = 0, own: Float = 0
            for n in 0..<count {
                cross += sample[n] * template[n]
                own += sample[n] * sample[n]
            }
            guard own > 0 else { return nil }
            score = cross / (own * energy).squareRoot()
            let gain = cross / own
            var ex: Float = 0, ey: Float = 0
            for n in 0..<count {
                let error = template[n] - sample[n] * gain
                ex += gx[n] * error
                ey += gy[n] * error
            }
            let move = SIMD2(Double((yy * ex - xy * ey) / determinant), Double((xx * ey - xy * ex) / determinant))
            shift += move
            guard abs(shift.x) <= reach, abs(shift.y) <= reach else { return nil }
            if abs(move.x) < 0.004, abs(move.y) < 0.004 { break }
        }
        guard score > 0.5 else { return nil }
        let place = centre + along * shift.x + down * shift.y
        return StitchMatch(first: i, second: j, u: point(a, x0, y0), v: point(b, place.x, place.y), weight: Double(score * score))
    }

    /// Least squares over all shots at once. Details that do not fit lose
    /// their say.
    private func solve(_ start: StitchGeometry, _ matches: [StitchMatch], rigid: Bool) throws -> (StitchGeometry, Double) {
        var g = start
        let count = g.shots.count, n = g.parameters.count
        var spread = 0.0
        for round in 0..<12 {
            try Task.checkCancellation()
            let distances = matches.map { distance(g, $0) }.sorted()
            spread = distances.isEmpty ? .infinity : 1.2 * distances[distances.count / 2]
            guard matches.count >= 8 else { return (g, spread) }
            let scale = max(0.1, spread) * 3
            var normal = [Double](repeating: 0, count: n * n), right = [Double](repeating: 0, count: n)
            func add(_ row: [(Int, Double)], _ residual: Double, _ weight: Double) {
                for (p, dp) in row {
                    right[p] -= weight * dp * residual
                    for (q, dq) in row { normal[p * n + q] += weight * dp * dq }
                }
            }
            let now = g.parameters
            let delta = 1e-6
            let nudged = (0..<n).map { p -> StitchGeometry in
                var values = now
                values[p] += delta
                var other = g
                other.parameters = values
                return other
            }
            for m in matches {
                let r = (g.film(m.first, m.u) - g.film(m.second, m.v)) * half
                let far = (r.x * r.x + r.y * r.y) / (scale * scale)
                guard far < 1 else { continue }
                let weight = m.weight * (1 - far) * (1 - far)
                var own = [0, 1, 2]
                for shot in [m.first, m.second] where shot > 0 { own += (0..<4).map { 3 + (shot - 1) * 4 + $0 } }
                var rowX: [(Int, Double)] = [], rowY = rowX
                for p in own {
                    let other = (nudged[p].film(m.first, m.u) - nudged[p].film(m.second, m.v)) * half
                    rowX.append((p, (other.x - r.x) / delta))
                    rowY.append((p, (other.y - r.y) / delta))
                }
                add(rowX, r.x, weight)
                add(rowY, r.y, weight)
            }
            // A copy stand keeps its distance, and is nearly square to the film.
            let trust = 0.04
            for (p, sigma) in [(0, 0.01), (1, 0.01), (2, 0.005)] {
                let strength = rigid ? 1e12 : trust / (sigma * sigma)
                add([(p, 1)], now[p], strength)
            }
            for shot in 1..<count {
                let p = 3 + (shot - 1) * 4, a = now[p], b = now[p + 1]
                add([(p, a), (p + 1, b)], (a * a + b * b - 1) / 2, rigid ? 1e6 : trust / (0.002 * 0.002))
            }
            guard let step = stitchSolve(normal, right) else { return (g, spread) }
            g.parameters = zip(now, step).map(+)
            if round > 2, step.allSatisfy({ abs($0) < 1e-8 }) { break }
        }
        let distances = matches.map { distance(g, $0) }.sorted()
        return (g, 1.2 * distances[distances.count / 2])
    }
}

/// Gauss elimination with pivots.
func stitchSolve(_ matrix: [Double], _ right: [Double]) -> [Double]? {
    let n = right.count
    var m = matrix, r = right
    for c in 0..<n {
        guard let pivot = (c..<n).max(by: { abs(m[$0 * n + c]) < abs(m[$1 * n + c]) }), abs(m[pivot * n + c]) > 1e-12 else { return nil }
        if pivot != c {
            for k in 0..<n { m.swapAt(pivot * n + k, c * n + k) }
            r.swapAt(pivot, c)
        }
        for row in (c + 1)..<max(n, c + 1) {
            let f = m[row * n + c] / m[c * n + c]
            if f == 0 { continue }
            for k in c..<n { m[row * n + k] -= f * m[c * n + k] }
            r[row] -= f * r[c]
        }
    }
    for c in stride(from: n - 1, through: 0, by: -1) {
        for k in (c + 1)..<max(n, c + 1) { r[c] -= m[c * n + k] * r[k] }
        r[c] /= m[c * n + c]
    }
    return r.allSatisfy(\.isFinite) ? r : nil
}

func stitchBilinear(_ plane: StitchPlane, _ x: Double, _ y: Double) -> Float {
    let i = min(plane.width - 2, max(0, Int(x))), j = min(plane.height - 2, max(0, Int(y)))
    let a = Float(x - Double(i)), b = Float(y - Double(j)), at = j * plane.width + i
    return plane.values.withUnsafeBufferPointer { p in
        let top = p[at] + (p[at + 1] - p[at]) * a
        let bottom = p[at + plane.width] + (p[at + plane.width + 1] - p[at + plane.width]) * a
        return top + (bottom - top) * b
    }
}

/// Catmull-Rom. The caller stays two pixels inside.
private func stitchCubic(_ plane: StitchPlane, _ x: Double, _ y: Double) -> Float {
    let i = Int(x), j = Int(y), a = Float(x - Double(i)), b = Float(y - Double(j))
    @inline(__always) func curve(_ t: Float) -> SIMD4<Float> {
        let t2 = t * t, t3 = t2 * t
        let first = -0.5 * t + t2 - 0.5 * t3
        let second = 1 - 2.5 * t2 + 1.5 * t3
        let third = 0.5 * t + 2 * t2 - 1.5 * t3
        return SIMD4(first, second, third, 0.5 * t3 - 0.5 * t2)
    }
    let wx = curve(a), wy = curve(b)
    return plane.values.withUnsafeBufferPointer { p in
        var sum: Float = 0
        for k in 0..<4 {
            let at = (j + k - 1) * plane.width + i - 1
            sum += wy[k] * (SIMD4(p[at], p[at + 1], p[at + 2], p[at + 3]) * wx).sum()
        }
        return sum
    }
}

/// The spectrum of a plane on a square that is large enough for any shift.
struct StitchSpectrum: Sendable {
    let size: Int
    fileprivate(set) var real: [Float]
    fileprivate(set) var imaginary: [Float]

    init(_ plane: StitchPlane, size: Int) {
        self.size = size
        real = [Float](repeating: 0, count: size * size)
        imaginary = real
        // Soft edges, or the frame of the picture would match itself.
        func fade(_ i: Int, _ n: Int) -> Float { min(1, Float(min(i, n - 1 - i)) / Float(max(1, n / 24))) }
        for y in 0..<plane.height {
            for x in 0..<plane.width {
                real[y * size + x] = plane.values[y * plane.width + x] * fade(x, plane.width) * fade(y, plane.height)
            }
        }
    }

    /// How far `other` lies further on this one, by the phase or by all of it.
    func correlation(with other: StitchSpectrum, isPlain: Bool) -> [Float] {
        var product = self
        for n in real.indices {
            let re = real[n] * other.real[n] + imaginary[n] * other.imaginary[n]
            let im = imaginary[n] * other.real[n] - real[n] * other.imaginary[n]
            // The inverse is a transform with exchanged parts.
            let size = isPlain ? 1 : max(1e-9, (re * re + im * im).squareRoot())
            product.real[n] = im / size
            product.imaginary[n] = re / size
        }
        product.transform()
        return product.imaginary
    }

    fileprivate mutating func transform() {
        let n = size
        let wave = (0..<(n / 2)).map { k -> SIMD2<Float> in
            let angle = -2 * Double.pi * Double(k) / Double(n)
            return SIMD2(Float(cos(angle)), Float(sin(angle)))
        }
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                let r = UnsafeSendable(value: re.baseAddress!), i = UnsafeSendable(value: im.baseAddress!)
                for columns in [false, true] {
                    DispatchQueue.concurrentPerform(iterations: n) { line in
                        let start = columns ? line : line * n, stride = columns ? n : 1
                        Self.line(r.value + start, i.value + start, stride, n, wave)
                    }
                }
            }
        }
    }

    private static func line(_ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>, _ stride: Int, _ n: Int, _ wave: [SIMD2<Float>]) {
        withUnsafeTemporaryAllocation(of: SIMD2<Float>.self, capacity: n) { v in
            var j = 0
            for i in 0..<n {
                v[j] = SIMD2(re[i * stride], im[i * stride])
                var bit = n >> 1
                while j & bit != 0 {
                    j ^= bit
                    bit >>= 1
                }
                j |= bit
            }
            var length = 2
            while length <= n {
                let middle = length / 2, jump = n / length
                var start = 0
                while start < n {
                    for k in 0..<middle {
                        let w = wave[k * jump], b = v[start + k + middle], a = v[start + k]
                        let t = SIMD2(b.x * w.x - b.y * w.y, b.x * w.y + b.y * w.x)
                        v[start + k] = a + t
                        v[start + k + middle] = a - t
                    }
                    start += length
                }
                length *= 2
            }
            for i in 0..<n {
                re[i * stride] = v[i].x
                im[i * stride] = v[i].y
            }
        }
    }
}

private func stitchTransform(_ spectra: inout [StitchSpectrum]) throws {
    for i in spectra.indices {
        try Task.checkCancellation()
        spectra[i].transform()
    }
}
