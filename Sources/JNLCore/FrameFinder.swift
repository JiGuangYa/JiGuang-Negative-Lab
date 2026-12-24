import Foundation

/// Finds the exposed frame on a scan of film: the rectangle where the picture
/// meets the clear film between the frames, or the mask of a film holder.
/// Works on the light of the scan like `LevelFinder`.
public enum FrameFinder {
    public struct Result: Hashable, Sendable {
        /// The turn of the scan that sets the frame upright.
        public let level: ScanLevel
        /// On the scan turned that way, origin at the bottom left.
        public let frame: NormalizedRect
        /// How many of its sides were seen; one can follow from the others.
        public let sides: Int
    }

    /// `keystone` stays as it is; only the angle is looked for.
    public static func find(in scan: ScanMap, keystone: ScanLevel? = nil) -> Result? {
        guard scan.width > 60, scan.height > 60 else { return nil }
        let density = scan.density
        let aspect = Double(scan.width) / Double(scan.height)
        func level(_ degrees: Double) -> ScanLevel {
            ScanLevel(aspect: aspect, degrees: degrees, vertical: keystone?.vertical ?? 0, horizontal: keystone?.horizontal ?? 0)
        }
        var best: (page: Page, frame: Frame, degrees: Double)?
        for degrees in angles(of: scan, keystone: level(0)) {
            let page = Page(density, scan.width, scan.height, level(degrees))
            guard let frame = page.frame(), frame.score > (best?.frame.score ?? 0) else { continue }
            best = (page, frame, degrees)
        }
        guard var found = best else { return nil }
        // Every side tells its own angle to a few hundredths of a degree.
        for _ in 0..<2 {
            guard let off = found.page.tilt(of: found.frame), abs(off) > 0.02 else { break }
            let page = Page(density, scan.width, scan.height, level(found.degrees - off))
            guard let frame = page.frame(), frame.score > 0.9 * found.frame.score else { break }
            found = (page, frame, found.degrees - off)
        }
        return Result(level: found.page.canvas.level, frame: found.page.normalized(found.page.settled(found.frame)), sides: found.frame.sides)
    }

    /// The angles worth a look: those of the longest straight edges.
    private static func angles(of scan: ScanMap, keystone: ScanLevel) -> [Double] {
        let mapper = PreviewCoordinateMapper(
            displayAspect: keystone.aspect, keystoneVertical: keystone.vertical, keystoneHorizontal: keystone.horizontal)
        let votes = Edges(scan).segments(minimumLength: 0.08 * Double(min(scan.width, scan.height)))
            .compactMap { LevelFinder.Vote($0, mapper) }
        var result = [0.0]
        var rest = votes
        while result.count < 7 {
            // Each angle with the edges that share it, the longest together first.
            let scored = rest.map { vote -> Double in
                var sum = 0.0
                for other in rest where abs(other.tilt - vote.tilt) < 0.5 { sum += other.length * other.length }
                return sum
            }
            guard let top = scored.indices.max(by: { scored[$0] < scored[$1] }) else { break }
            var weight = 0.0, moment = 0.0
            for friend in rest where abs(friend.tilt - rest[top].tilt) < 0.5 {
                weight += friend.length * friend.length
                moment += friend.length * friend.length * friend.tilt
            }
            let tilt = moment / weight
            if abs(tilt) <= LevelFinder.maximumDegrees, result.allSatisfy({ abs($0 + tilt) > 0.15 }) { result.append(-tilt) }
            rest.removeAll { abs($0.tilt - tilt) < 0.7 }
        }
        return result
    }

    // MARK: One angle

    struct Frame {
        /// Left, top, right, bottom, in pixels of the page.
        var edges: [Double]
        var score: Double
        var sides: Int
        /// Whether a dark mask surrounds it instead of clear film.
        var isMask: Bool
    }

    /// A side the frame may have.
    private struct Edge {
        let at: Double
        let score: Double
        /// The density just outside.
        let border: Float
    }

    /// The scan, turned upright. The top row comes first.
    struct Page {
        let canvas: ScanCanvas
        let width: Int
        let height: Int
        /// NaN beside the scan.
        private let density: [Float]
        /// Sums over the rows above and the columns to the left, to average
        /// across an edge.
        private let film: Film

        init(_ scan: [Float], _ scanWidth: Int, _ scanHeight: Int, _ level: ScanLevel) {
            canvas = ScanCanvas(level)
            width = max(1, Int((canvas.scaleX * Double(scanWidth)).rounded()))
            height = max(1, Int((canvas.scaleY * Double(scanHeight)).rounded()))
            var turned = [Float](repeating: .nan, count: width * height)
            let w = Double(scanWidth), h = Double(scanHeight)
            for y in 0..<height {
                let v = 1 - (Double(y) + 0.5) / Double(height)
                for x in 0..<width {
                    let p = canvas.scanPoint((Double(x) + 0.5) / Double(width), v)
                    let sx = p.x * w - 0.5, sy = (1 - p.y) * h - 0.5
                    guard sx >= 0, sy >= 0, sx <= w - 1, sy <= h - 1 else { continue }
                    let left = min(scanWidth - 2, Int(sx)), top = min(scanHeight - 2, Int(sy))
                    let fx = Float(sx - Double(left)), fy = Float(sy - Double(top)), i = top * scanWidth + left
                    let upper = scan[i] + (scan[i + 1] - scan[i]) * fx
                    let lower = scan[i + scanWidth] + (scan[i + scanWidth + 1] - scan[i + scanWidth]) * fx
                    turned[y * width + x] = upper + (lower - upper) * fy
                }
            }
            density = turned
            film = Film(turned)
        }

        func normalized(_ frame: Frame) -> NormalizedRect {
            let e = frame.edges, w = Double(width), h = Double(height)
            return NormalizedRect(x: e[0] / w, y: 1 - e[3] / h, width: (e[2] - e[0]) / w, height: (e[3] - e[1]) / h)
        }

        /// Along `u`, across `v`: upright sides are looked at sideways.
        private func value(_ u: Int, _ v: Int, isUpright: Bool) -> Float {
            isUpright ? density[u * width + v] : density[v * width + u]
        }

        // MARK: Sides

        /// Where the picture could begin, seen from outside. `sign` is 1 for a
        /// top or left side and −1 for a bottom or right one.
        private func edges(isUpright: Bool, sign: Int, along range: Range<Int>) -> [Edge] {
            let depth = isUpright ? width : height
            let step = max(1, range.count / 160)
            let places = Array(stride(from: range.lowerBound, to: range.upperBound, by: step))
            guard places.count > 12, depth > 20 else { return [] }
            var raw = [Edge?](repeating: nil, count: depth)
            var outside = [Float](), inside = [Float]()
            for at in 4..<depth - 4 {
                outside.removeAll(keepingCapacity: true)
                inside.removeAll(keepingCapacity: true)
                let before = sign > 0 ? at - 3 : at + 1, after = sign > 0 ? at + 1 : at - 3
                for u in places {
                    let o = (value(u, before, isUpright: isUpright) + value(u, before + 1, isUpright: isUpright)) / 2
                    let i = (value(u, after, isUpright: isUpright) + value(u, after + 1, isUpright: isUpright)) / 2
                    guard !o.isNaN, !i.isNaN else { continue }
                    outside.append(o)
                    inside.append(i)
                }
                guard outside.count > places.count / 2 else { continue }
                // Clear film is even along the whole side; holes, letters and
                // the picture are not.
                let sorted = outside.sorted()
                let border = sorted[sorted.count / 2]
                let spread = sorted[sorted.count * 9 / 10] - sorted[sorted.count / 10]
                guard spread < 0.16 else { continue }
                let evenness = 1 / (1 + pow(Double(spread) / 0.06, 2))
                var denser = 0, lighter = 0
                for i in inside {
                    if i > border + 0.05 { denser += 1 } else if i < border - 0.05 { lighter += 1 }
                }
                let share = Double(denser) / Double(inside.count)
                if share > 0.25, lighter * 20 < inside.count {
                    raw[at] = Edge(at: Double(at), score: share * evenness, border: border)
                } else if border > film.dark, Double(lighter) > 0.9 * Double(inside.count) {
                    // The mask of a holder that covers the clear film.
                    raw[at] = Edge(at: Double(at), score: 0.6 * Double(lighter) / Double(inside.count) * evenness, border: border)
                }
            }
            // The middle of each run of rows that see the same edge.
            var result = [Edge]()
            var at = 0
            while at < depth {
                guard let first = raw[at] else { at += 1; continue }
                var end = at, top = first.score
                while end + 1 < depth, let next = raw[end + 1], end - at < 8 { end += 1; top = max(top, next.score) }
                let run = (at...end).compactMap { raw[$0] }
                let strong = run.filter { $0.score > 0.8 * top }
                var weight = 0.0, moment = 0.0
                for edge in strong {
                    weight += edge.score
                    moment += edge.at * edge.score
                }
                let middle = moment / weight
                result.append(Edge(at: middle, score: top, border: strong[strong.count / 2].border))
                at = end + 1
            }
            return result.sorted { $0.score > $1.score }.prefix(10).map(\.self)
        }

        // MARK: The frame

        func frame() -> Frame? {
            let first = rectangle(rows: height * 3 / 10..<height * 7 / 10, columns: width * 3 / 10..<width * 7 / 10)
            guard let first else { return nil }
            // Once more along the sides that were found, without the corners.
            let e = first.edges.map { Int($0) }
            let dx = (e[2] - e[0]) / 12, dy = (e[3] - e[1]) / 12
            guard dx > 1, dy > 1 else { return nil }
            return rectangle(rows: e[1] + dy..<e[3] - dy, columns: e[0] + dx..<e[2] - dx)
        }

        /// 135 and half frame, 6 × 6, 645, 6 × 7, XPan and large format.
        private static let shapes: [Double] = [1.5, 1.333, 1, 1.35, 1.232, 2.708, 1.263]

        private func rectangle(rows: Range<Int>, columns: Range<Int>) -> Frame? {
            let left = edges(isUpright: true, sign: 1, along: rows), right = edges(isUpright: true, sign: -1, along: rows)
            let top = edges(isUpright: false, sign: 1, along: columns), bottom = edges(isUpright: false, sign: -1, along: columns)
            var best: Frame?
            let w = Double(width), h = Double(height)
            func shape(_ x: Double, _ y: Double) -> Double {
                let ratio = max(x / y, y / x)
                var off = Double.infinity
                for shape in Self.shapes { off = min(off, abs(log(ratio / shape)) / 0.03) }
                return 0.9 * exp(-off * off)
            }
            func offer(_ l: Edge?, _ t: Edge?, _ r: Edge?, _ b: Edge?) {
                let seen = [l, t, r, b].compactMap(\.self)
                let borders = seen.map(\.border)
                guard let low = borders.min(), let high = borders.max(), high - low < 0.14 else { return }
                var e = [l?.at, t?.at, r?.at, b?.at]
                if let missing = e.firstIndex(where: { $0 == nil }) {
                    // One side can lie beyond the scan or in deep shadow. The
                    // shape of the frame tells where it must be.
                    let isAcross = missing % 2 == 0
                    guard let near = e[(missing + 1) % 4], let far = e[(missing + 3) % 4], let other = e[(missing + 2) % 4] else { return }
                    let side = abs(near - far), sign = missing < 2 ? -1.0 : 1.0, limit = isAcross ? w : h
                    let ratio = isAcross ? (w > h ? 1.5 : 1 / 1.5) : (w > h ? 1 / 1.5 : 1.5)
                    let place = other + sign * side * ratio
                    guard place > -0.02 * limit, place < 1.02 * limit else { return }
                    e[missing] = min(limit, max(0, place))
                }
                let x0 = e[0]!, y0 = e[1]!, x1 = e[2]!, y1 = e[3]!
                let across = x1 - x0, down = y1 - y0
                guard across > 0.3 * w || down > 0.3 * h, across > 0.12 * w, down > 0.12 * h,
                      across * down > 0.12 * w * h else { return }
                // The frame lies in the middle, or the scan is of something else.
                guard x0 < 0.5 * w, x1 > 0.5 * w, y0 < 0.5 * h, y1 > 0.5 * h else { return }
                var score = seen.count == 4 ? shape(across, down) : 0
                for edge in seen { score += edge.score }
                guard score > 1.6 else { return }
                if let best, score <= best.score { return }
                score -= 1.2 * gap(e.map { $0! }, border: (low + high) / 2)
                if score > max(1.6, best?.score ?? 0) { best = Frame(edges: e.map { $0! }, score: score, sides: seen.count, isMask: low > film.dark) }
            }
            for t in top { for b in bottom where b.at > t.at + 0.12 * h {
                for l in left { for r in right where r.at > l.at + 0.12 * w { offer(l, t, r, b) } }
                for l in left { offer(l, t, nil, b) }
                for r in right { offer(nil, t, r, b) }
            } }
            for l in left { for r in right where r.at > l.at + 0.12 * w {
                for t in top { offer(l, t, r, nil) }
                for b in bottom { offer(l, nil, r, b) }
            } }
            return best
        }

        /// 1 if clear film crosses the rectangle: then it holds two frames.
        private func gap(_ e: [Double], border: Float) -> Double {
            let x0 = Int(e[0]), y0 = Int(e[1]), x1 = Int(e[2]), y1 = Int(e[3])
            func crossed(_ across: Range<Int>, _ along: Range<Int>, isUpright: Bool) -> Bool {
                guard across.count > 8, along.count > 8 else { return false }
                let margin = across.count / 12
                var run = 0
                for v in across.lowerBound + margin..<across.upperBound - margin {
                    var clear = 0, count = 0
                    for u in stride(from: along.lowerBound + 2, to: along.upperBound - 2, by: max(1, along.count / 80)) {
                        let d = value(u, v, isUpright: isUpright)
                        guard !d.isNaN else { continue }
                        count += 1
                        if abs(d - border) < 0.04 { clear += 1 }
                    }
                    run = count > 0 && clear * 100 >= count * 98 ? run + 1 : 0
                    if run >= 3 { return true }
                }
                return false
            }
            return crossed(x0..<x1, max(0, y0)..<min(height, y1), isUpright: true)
                || crossed(y0..<y1, max(0, x0)..<min(width, x1), isUpright: false) ? 1 : 0
        }

        // MARK: Exactly

        /// Follows a side from one end to the other. The place is that of its
        /// middle, the slope is sideways per pixel along it.
        private func traced(_ frame: Frame, side: Int) -> (at: Double, slope: Double, length: Double)? {
            let e = frame.edges, isUpright = side % 2 == 0, at = Int(e[side].rounded())
            let from = isUpright ? e[1] : e[0], to = isUpright ? e[3] : e[2]
            let inset = (to - from) / 12, reach = 6, depth = isUpright ? width : height, length = isUpright ? height : width
            guard at > reach + 1, at < depth - reach - 2 else { return nil }
            var points = [(u: Double, v: Double)]()
            for u in stride(from: Int(from + inset), to: Int(to - inset), by: 2) where u >= 0 && u < length {
                // The middle of the step, where it is a clear one.
                var total: Float = 0, moment: Float = 0
                for v in at - reach..<at + reach {
                    let step = value(u, v + 1, isUpright: isUpright) - value(u, v, isUpright: isUpright)
                    guard !step.isNaN else { total = .nan; break }
                    let signed = (side < 2) == (frame.isMask != true) ? step : -step
                    if signed > 0.01 {
                        total += signed
                        moment += signed * Float(v + 1)
                    }
                }
                if total > 0.12 { points.append((Double(u), Double(moment / total))) }
            }
            guard points.count > 20 else { return nil }
            // Halves against each other: a picture that is clear at the edge
            // for a while hardly moves the middle of the slopes.
            let half = points.count / 2
            var slopes = [Double]()
            for i in 0..<half {
                let a = points[i], b = points[i + half]
                slopes.append((b.v - a.v) / (b.u - a.u))
            }
            slopes.sort()
            let slope = slopes[half / 2], middle = (from + to) / 2
            var places = points.map { $0.v - slope * ($0.u - middle) }
            places.sort()
            return (places[places.count / 2], slope, Double(points.count))
        }

        /// How far the sides lean clockwise, in degrees.
        func tilt(of frame: Frame) -> Double? {
            var sum = 0.0, weight = 0.0
            for side in 0..<4 {
                guard let line = traced(frame, side: side) else { continue }
                sum += (side % 2 == 0 ? -1 : 1) * atan(line.slope) * 180 / .pi * line.length
                weight += line.length
            }
            return weight > 0 ? sum / weight : nil
        }

        func settled(_ frame: Frame) -> Frame {
            var settled = frame
            for side in 0..<4 {
                if let line = traced(frame, side: side), abs(line.at - frame.edges[side]) < 5 { settled.edges[side] = line.at }
            }
            return settled
        }
    }

    /// The light a scan holds, for the whole of it.
    private struct Film {
        /// Denser than this is the holder, not the film.
        let dark: Float

        init(_ density: [Float]) {
            var values = [Float]()
            for i in stride(from: 0, to: density.count, by: 7) where !density[i].isNaN { values.append(density[i]) }
            values.sort()
            let clear = values.isEmpty ? 0 : values[values.count / 20]
            dark = clear + 1.6
        }
    }
}
