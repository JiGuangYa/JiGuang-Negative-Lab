import Foundation

/// The perforations of 35 mm film on a scan that shows them. They tell two
/// things no picture content can fake: the film around a hole was never
/// exposed, so it is clear base, and the picture lies between the two rows.
///
/// A camera scan of a strip shows the bare light through the holes. It clips,
/// and a RAW decoder may leave it slightly coloured, so its colour alone does
/// not set it apart from the base.
struct FilmPerforations: Hashable, Sendable {
    /// Clear film beside the holes, with how many pixels agree on it.
    var base: RGBValue
    var baseSampleCount: Int
    /// Where a picture can be, origin at the bottom left. The side of a row
    /// that was not seen is the edge of the scan.
    var pictureLimits: NormalizedRect
    /// Pixels that show the bare light, and those beside them.
    var openLight: [Bool]
    /// Perforations found; 0 when only an open gap beside the film was seen.
    var count: Int
    /// Measured hole outlines in source pixel coordinates, normalized from the
    /// bottom left. These come from the same luminance mask as `openLight`.
    var outlines: [FilmEdgeHole]
    /// Usually nil because a frame edge may be hidden by its picture. A nonnil
    /// value is only returned when the transition has enough contrast on all
    /// four sides to be trusted.
    var frameContour: [NormalizedPoint]?

    /// Kodak and Bell & Howell holes: 4.75 mm apart and 1.85 to 1.98 mm wide.
    private static let pitchToWidth = 1.9...3.1
    private static let minimumRow = 4
    /// Millimetres on 35 mm film: between the centres of the rows, a hole
    /// across the film, and from a hole to the picture.
    private static let rowDistance = 28.17, holeHeight = 2.79, pictureMargin = 0.55

    /// `rgba` is a linear raster of the whole scan, the top row first.
    static func find(rgba: [Float], width: Int, height: Int) -> FilmPerforations? {
        find(rgba: rgba, width: width, height: height, includeOutlines: false, aperture: nil)
    }

    static func find(
        rgba: [Float], width: Int, height: Int, includeOutlines: Bool,
        aperture: NormalizedRect?
    ) -> FilmPerforations? {
        guard width >= 64, height >= 48, rgba.count >= width * height * 4 else { return nil }
        let pixels = (0..<width * height).map { i in
            SIMD3<Double>(Double(rgba[i * 4]), Double(rgba[i * 4 + 1]), Double(rgba[i * 4 + 2]))
        }
        let least = pixels.map { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite ? $0.min() : 0 }
        // The bare light is the brightest thing on the scan in the channel
        // the film holds back most.
        let light = least.sorted()[min(least.count - 1, Int(Double(least.count) * 0.997))]
        guard light > 0.05 else { return nil }
        if let film = besideHoles(pixels, least: least, light: light, width, height, allowance: 0, includeOutlines: includeOutlines, aperture: aperture) { return film }
        // No holes in view, but a gap beside the film: accepted only for a
        // clipped neutral light next to an orange mask.
        let open = pixels.indices.map { least[$0] >= 0.95 && pixels[$0].max() <= least[$0] * 1.15 }
        let area = open.reduce(0) { $0 + ($1 ? 1 : 0) }
        if area >= width * height / 500, area <= width * height * 2 / 5,
           let ring = clearFilm(pixels, beside: open, light: open, width, height, isMasked: true, allowance: 0) {
            return FilmPerforations(base: ring.base, baseSampleCount: ring.count,
                                    pictureLimits: .wholeFrame, openLight: ring.blocked, count: 0, outlines: [], frameContour: nil)
        }
        // A dense mask leaves so little blue that noise and stray light alone
        // spread it by more than a share of its value. Last, so that every
        // scan measured without this keeps its base.
        return besideHoles(pixels, least: least, light: light, width, height, allowance: strayLight, includeOutlines: includeOutlines, aperture: aperture)
    }

    /// What noise and stray light may add to a channel of the clear film, as a
    /// share of the bare light: the blue beside the holes of a dense mask lies
    /// within 0.013 of its median on scans with the light at 0.85.
    private static let strayLight = 0.015

    private static func besideHoles(
        _ pixels: [SIMD3<Double>], least: [Double], light: Double, _ width: Int, _ height: Int, allowance: Double,
        includeOutlines: Bool, aperture: NormalizedRect?
    ) -> FilmPerforations? {
        // Halfway to a mask, and close to the light for a clear base.
        for share in [0.5, 0.7, 0.88] {
            // Keep the analysis mask byte-for-byte compatible with the old
            // detector. Contour work is opt-in because every negative analysis
            // calls this function and must not pay for edge tracing.
            let open = least.map { $0 >= light * share }
            let holes = blobs(open, width, height)
            for sideways in [false, true] {
                // A half frame may show only three whole holes on each
                // side. Only the edge reader checks for a matching pair.
                let rows = self.rows(sideways ? holes.map(\.turned) : holes, minimum: includeOutlines ? 3 : minimumRow)
                guard !rows.isEmpty else { continue }
                // Not beside a gap in the holder, which may shine on it.
                var found = open.map { _ in false }
                for hole in rows.joined() {
                    let hole = sideways ? hole.turned : hole
                    for y in hole.minY...hole.maxY { for x in hole.minX...hole.maxX { found[y * width + x] = true } }
                }
                guard let ring = clearFilm(pixels, beside: found, light: open, width, height, isMasked: false, allowance: allowance) else { continue }
                let picture = limits(rows, along: sideways ? height : width, across: sideways ? width : height, sideways: sideways)
                let frameContour = includeOutlines ? aperture.flatMap {
                    traceFrameContour($0, luminance: least, width: width, height: height)
                } : nil
                return FilmPerforations(
                    base: ring.base, baseSampleCount: ring.count,
                    pictureLimits: picture,
                    openLight: ring.blocked, count: rows.reduce(0) { $0 + $1.count },
                    outlines: includeOutlines ? outlines(
                        rows, width: width, height: height, sideways: sideways,
                        luminance: least
                    ) : [], frameContour: frameContour
                )
            }
        }
        return nil
    }

    // MARK: Holes

    /// Locate rows on a bounded grid, then trace each hole on the original
    /// samples. A large scan never needs another full-size RGB image, a
    /// sorted channel and several full-size masks just to find its rows.
    static func measuredHoles(
        _ rgba: UnsafeBufferPointer<Float>, width: Int, height: Int
    ) throws -> [FilmEdgeHole] {
        let step = max(1, max(width, height) / 480)
        let w = width / step, h = height / step
        var grid = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            try Task.checkCancellation()
            for x in 0..<w {
                let i = ((y * step + step / 2) * width + x * step + step / 2) * 4
                let j = (y * w + x) * 4
                grid[j] = rgba[i]
                grid[j + 1] = rgba[i + 1]
                grid[j + 2] = rgba[i + 2]
            }
        }
        guard let film = find(rgba: grid, width: w, height: h, includeOutlines: true, aperture: nil),
              film.outlines.count >= 6 else { return [] }
        let size = FilmEdgePixelSize(width: width, height: height)
        var result = [FilmEdgeHole]()
        for candidate in film.outlines {
            try Task.checkCancellation()
            let box = candidate.bounds
            // The locator may be out by one cell on either side. Keep
            // another eight native pixels for the local film reference.
            let left = Int((box.x * Double(w)).rounded()) * step - step
            let top = Int(((1 - box.maxY) * Double(h)).rounded()) * step - step
            let right = Int((box.maxX * Double(w)).rounded()) * step + step
            let bottom = Int(((1 - box.y) * Double(h)).rounded()) * step + step
            guard left > 0, top > 0, right < width, bottom < height else { continue }
            let x0 = max(0, left - 8), y0 = max(0, top - 8)
            let columns = min(width, right + 8) - x0, rows = min(height, bottom + 8) - y0
            let blob = Blob(minX: left - x0, maxX: right - x0 - 1, minY: top - y0, maxY: bottom - y0 - 1, area: 0)
            var light = [Double]()
            light.reserveCapacity(rows * columns)
            for y in y0..<y0 + rows {
                for x in x0..<x0 + columns {
                    let i = (y * width + x) * 4
                    light.append(Double(min(rgba[i], rgba[i + 1], rgba[i + 2])))
                }
            }
            let threshold = localThreshold(for: blob, luminance: light, width: columns, height: rows)
            let points = traceContour(blob, width: columns, height: rows, luminance: light,
                                      threshold: threshold, allowsBoxFallback: false)
            let contour = points.map {
                normalizedPoint(x: Double(x0) + $0.x * Double(columns), y: Double(y0) + (1 - $0.y) * Double(rows),
                                width: width, height: height)
            }
            let hole = FilmEdgeHole(contour: contour, pixelSize: size)
            if hole.isValid { result.append(hole) }
        }
        return result
    }

    private struct Blob {
        var minX: Int, maxX: Int, minY: Int, maxY: Int, area: Int
        var width: Double { Double(maxX - minX + 1) }
        var height: Double { Double(maxY - minY + 1) }
        var x: Double { Double(minX + maxX + 1) / 2 }
        var y: Double { Double(minY + maxY + 1) / 2 }
        var turned: Blob { Blob(minX: minY, maxX: maxY, minY: minX, maxY: maxX, area: area) }
    }

    private static func blobs(_ mask: [Bool], _ width: Int, _ height: Int) -> [Blob] {
        var seen = mask.map { !$0 }, result: [Blob] = [], stack: [Int] = []
        for start in mask.indices where !seen[start] {
            seen[start] = true
            stack.append(start)
            var blob = Blob(minX: width, maxX: 0, minY: height, maxY: 0, area: 0)
            while let i = stack.popLast() {
                let x = i % width, y = i / width
                blob.minX = min(blob.minX, x); blob.maxX = max(blob.maxX, x)
                blob.minY = min(blob.minY, y); blob.maxY = max(blob.maxY, y)
                blob.area += 1
                for (next, inside) in [(i - 1, x > 0), (i + 1, x + 1 < width), (i - width, y > 0), (i + width, y + 1 < height)]
                where inside && !seen[next] {
                    seen[next] = true
                    stack.append(next)
                }
            }
            if blob.area >= 12, blob.area <= width * height / 40, blob.width >= 3, blob.height >= 3,
               Double(blob.area) >= 0.6 * blob.width * blob.height { result.append(blob) }
        }
        return result
    }

    private static func outlines(
        _ rows: [[Blob]], width: Int, height: Int, sideways: Bool,
        luminance: [Double]
    ) -> [FilmEdgeHole] {
        rows.joined().map { blob in
            let hole = sideways ? blob.turned : blob
            let threshold = localThreshold(for: hole, luminance: luminance, width: width, height: height)
            let traced = traceContour(
                hole, width: width, height: height, luminance: luminance,
                threshold: threshold
            )
            return FilmEdgeHole(
                contour: traced,
                pixelSize: FilmEdgePixelSize(width: width, height: height)
            )
        }
    }

    /// Uneven illumination changes the film and clear-light levels across a
    /// scan. Estimate both from a small ring around each perforation instead
    /// of sharing one threshold for the whole source.
    private static func localThreshold(
        for blob: Blob, luminance: [Double], width: Int, height: Int
    ) -> Double {
        var light: [Double] = [], film: [Double] = []
        let outer = 8
        for y in max(0, blob.minY - outer)...min(height - 1, blob.maxY + outer) {
            for x in max(0, blob.minX - outer)...min(width - 1, blob.maxX + outer) {
                let value = luminance[y * width + x]
                if x >= blob.minX && x <= blob.maxX && y >= blob.minY && y <= blob.maxY {
                    light.append(value)
                } else {
                    film.append(value)
                }
            }
        }
        guard !light.isEmpty, !film.isEmpty else { return 0.5 }
        let bright = LinearDensityAnalyzer.median(Array(light.sorted().suffix(max(1, light.count / 2))))
        let base = LinearDensityAnalyzer.median(film)
        return base + (bright - base) * 0.5
    }

    /// Traces the half-way luminance line around a component. Intersections
    /// are sub-pixel linear interpolations, then a short-defect median smooth
    /// and Ramer–Douglas–Peucker simplification keep the stored outline small.
    private static func traceContour(
        _ blob: Blob, width: Int, height: Int, luminance: [Double], threshold: Double, allowsBoxFallback: Bool = true
    ) -> [NormalizedPoint] {
        func value(_ x: Int, _ y: Int) -> Double {
            return luminance[y * width + x]
        }
        var points: [NormalizedPoint] = []
        for y in max(0, blob.minY - 1)...min(height - 1, blob.maxY + 1) {
            for x in max(0, blob.minX - 1)..<min(width - 1, blob.maxX + 1) {
                let a = value(x, y), b = value(x + 1, y)
                if (a < threshold) != (b < threshold) {
                    let t = min(1, max(0, (threshold - a) / (abs(b - a) < 1e-12 ? 1e-12 : b - a)))
                    points.append(normalizedPoint(x: Double(x) + t + 0.5, y: Double(y) + 0.5, width: width, height: height))
                }
            }
        }
        for y in max(0, blob.minY - 1)..<min(height - 1, blob.maxY + 1) {
            for x in max(0, blob.minX - 1)...min(width - 1, blob.maxX + 1) {
                let a = value(x, y), b = value(x, y + 1)
                if (a < threshold) != (b < threshold) {
                    let t = min(1, max(0, (threshold - a) / (abs(b - a) < 1e-12 ? 1e-12 : b - a)))
                    points.append(normalizedPoint(x: Double(x) + 0.5, y: Double(y) + t + 0.5, width: width, height: height))
                }
            }
        }
        if points.count < 8 {
            guard allowsBoxFallback else { return [] }
            let minX = Double(blob.minX), maxX = Double(blob.maxX + 1)
            let minY = Double(blob.minY), maxY = Double(blob.maxY + 1)
            return [
                normalizedPoint(x: minX, y: minY, width: width, height: height),
                normalizedPoint(x: maxX, y: minY, width: width, height: height),
                normalizedPoint(x: maxX, y: maxY, width: width, height: height),
                normalizedPoint(x: minX, y: maxY, width: width, height: height)
            ]
        }
        let cx = points.map(\.x).reduce(0, +) / Double(points.count)
        let cy = points.map(\.y).reduce(0, +) / Double(points.count)
        points.sort {
            atan2($0.y - cy, $0.x - cx) < atan2($1.y - cy, $1.x - cx)
        }
        // Remove near-duplicates before simplifying. At 3000 pixels a 0.15
        // pixel tolerance is 5e-5 in normalized coordinates.
        var unique: [NormalizedPoint] = []
        for point in points where unique.last.map({ hypot($0.x - point.x, $0.y - point.y) > 1e-7 }) ?? true { unique.append(point) }
        let tolerance = 0.15 / Double(max(width, height))
        return simplifyClosed(convexHull(unique), tolerance: tolerance)
    }

    /// A perforation is convex. The convex hull removes inward dust and hair
    /// notches while retaining straight sides and Bell & Howell's curved ends.
    private static func convexHull(_ points: [NormalizedPoint]) -> [NormalizedPoint] {
        let sorted = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard sorted.count > 3 else { return sorted }
        func cross(_ a: NormalizedPoint, _ b: NormalizedPoint, _ c: NormalizedPoint) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        var lower: [NormalizedPoint] = []
        for point in sorted {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], point) <= 0 { lower.removeLast() }
            lower.append(point)
        }
        var upper: [NormalizedPoint] = []
        for point in sorted.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], point) <= 0 { upper.removeLast() }
            upper.append(point)
        }
        lower.removeLast(); upper.removeLast()
        return lower + upper
    }

    private static func normalizedPoint(
        x: Double, y: Double, width: Int, height: Int
    ) -> NormalizedPoint {
        NormalizedPoint(x: x / Double(width), y: 1 - y / Double(height))
    }

    private static func simplifyClosed(_ points: [NormalizedPoint], tolerance: Double) -> [NormalizedPoint] {
        guard points.count > 4 else { return points }
        var open = points + [points[0]]
        var changed = true
        while changed && open.count > 5 {
            changed = false
            var kept: [NormalizedPoint] = [open[0]]
            for i in 1..<(open.count - 1) {
                let a = kept.last!, b = open[i], c = open[i + 1]
                let area = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
                let length = max(1e-12, hypot(c.x - a.x, c.y - a.y))
                if area / length > tolerance { kept.append(b) } else { changed = true }
            }
            kept.append(open.last!)
            open = kept
        }
        return Array(open.dropLast())
    }

    /// Measures each side from a narrow band around the supplied aperture.
    /// Samples are taken every few pixels, then a robust median line decides
    /// whether that side is visible. A weak side rejects the whole contour so
    /// callers use the aperture's four corners.
    private static func traceFrameContour(
        _ frame: NormalizedRect, luminance: [Double], width: Int, height: Int
    ) -> [NormalizedPoint]? {
        guard frame.width > 0.2, frame.height > 0.2 else { return nil }
        let left = max(2, Int(frame.x * Double(width))), right = min(width - 3, Int(frame.maxX * Double(width)))
        let bottom = max(2, Int((1 - frame.maxY) * Double(height))), top = min(height - 3, Int((1 - frame.y) * Double(height)))
        guard left + 8 < right, bottom + 8 < top else { return nil }
        let band = max(6, min(width, height) / 180)
        let step = max(3, min(width, height) / 500)
        func sample(_ x: Int, _ y: Int) -> Double { luminance[y * width + x] }
        func median(_ values: [Double]) -> Double { LinearDensityAnalyzer.median(values) }
        func candidate(_ expected: Int, _ lower: Int, _ upper: Int, _ values: (Int) -> [Double]) -> (position: Int, gradient: Double, contrast: Double) {
            var best = (position: expected, gradient: 0.0, contrast: 0.0)
            for position in max(lower, expected - band)...min(upper, expected + band) {
                let gradients = values(position)
                let gradient = median(gradients)
                let contrast = gradients.map(abs).sorted().dropFirst(max(0, gradients.count / 4)).first ?? 0
                if gradient > best.gradient { best = (position, gradient, contrast) }
            }
            return best
        }
        func horizontal(_ x: Int, around expected: Int) -> (Int, Double, Double) {
            candidate(expected, 2, height - 3) { y in
                let tangent = max(left + 2, x - step)...min(right - 2, x + step)
                let differences = tangent.map { u in sample(u, min(height - 2, y + 2)) - sample(u, max(1, y - 2)) }
                return differences.map(abs)
            }
        }
        func vertical(_ y: Int, around expected: Int) -> (Int, Double, Double) {
            candidate(expected, 2, width - 3) { x in
                let tangent = max(bottom + 2, y - step)...min(top - 2, y + step)
                return tangent.map { v in abs(sample(min(width - 2, x + 2), v) - sample(max(1, x - 2), v)) }
            }
        }
        struct SideFit { let slope: Double; let intercept: Double }
        func fitSide(_ values: [(Int, Double, Double)], coordinates: [Int]) -> SideFit? {
            guard values.count >= 5 else { return nil }
            let margin = max(1, values.count / 10)
            let selected = Array(margin..<(values.count - margin))
            let meanX = median(selected.map { Double(coordinates[$0]) })
            let meanY = median(selected.map { Double(values[$0].0) })
            let slopes = selected.compactMap { index -> Double? in
                let dx = Double(coordinates[index]) - meanX
                return abs(dx) > 0.001 ? (Double(values[index].0) - meanY) / dx : nil
            }
            var slope = slopes.isEmpty ? 0 : median(slopes)
            var intercept = meanY - slope * meanX
            for _ in 0..<2 {
                let inliers = selected.filter {
                    abs(Double(values[$0].0) - (slope * Double(coordinates[$0]) + intercept)) <= 1.5
                }
                guard inliers.count >= 3 else { break }
                let xMean = inliers.reduce(0.0) { $0 + Double(coordinates[$1]) } / Double(inliers.count)
                let yMean = inliers.reduce(0.0) { $0 + Double(values[$1].0) } / Double(inliers.count)
                let denominator = inliers.reduce(0.0) { $0 + pow(Double(coordinates[$1]) - xMean, 2) }
                slope = denominator > 0
                    ? inliers.reduce(0.0) { $0 + (Double(coordinates[$1]) - xMean) * (Double(values[$1].0) - yMean) } / denominator
                    : 0
                intercept = yMean - slope * xMean
            }
            let share = Double(selected.filter {
                abs(Double(values[$0].0) - (slope * Double(coordinates[$0]) + intercept)) <= 1.5
            }.count) / Double(max(1, selected.count))
            let contrast = median(selected.map { values[$0].2 })
            guard share >= 0.65, contrast >= 0.008 else { return nil }
            return SideFit(slope: slope, intercept: intercept)
        }
        let expectedBottom = bottom, expectedTop = top
        let bottomValues = stride(from: left, through: right, by: step).map { x in horizontal(x, around: expectedBottom) }
        let topValues = stride(from: left, through: right, by: step).map { x in horizontal(x, around: expectedTop) }
        let leftValues = stride(from: bottom, through: top, by: step).map { y in vertical(y, around: left) }
        let rightValues = stride(from: bottom, through: top, by: step).map { y in vertical(y, around: right) }
        let horizontalCoordinates = Array(stride(from: left, through: right, by: step))
        let verticalCoordinates = Array(stride(from: bottom, through: top, by: step))
        guard let bottomFit = fitSide(bottomValues, coordinates: horizontalCoordinates),
              let topFit = fitSide(topValues, coordinates: horizontalCoordinates),
              let leftFit = fitSide(leftValues, coordinates: verticalCoordinates),
              let rightFit = fitSide(rightValues, coordinates: verticalCoordinates) else { return nil }
        func intersection(_ horizontal: SideFit, _ vertical: SideFit) -> (x: Double, y: Double) {
            let denominator = 1 - horizontal.slope * vertical.slope
            guard abs(denominator) > 1e-9 else { return (0, 0) }
            let x = (vertical.slope * horizontal.intercept + vertical.intercept) / denominator
            return (x, horizontal.slope * x + horizontal.intercept)
        }
        let cornerInset = max(step * 3, min(width, height) / 35)
        let bottomLeft = intersection(bottomFit, leftFit)
        let bottomRight = intersection(bottomFit, rightFit)
        let topRight = intersection(topFit, rightFit)
        let topLeft = intersection(topFit, leftFit)
        let bottomCoordinates = Array(stride(from: left + cornerInset, through: right - cornerInset, by: step))
        let outputVerticalCoordinates = Array(stride(from: bottom + cornerInset, through: top - cornerInset, by: step))
        func point(_ x: Double, _ y: Double) -> NormalizedPoint {
            .init(x: x / Double(width), y: 1 - y / Double(height))
        }
        var contour: [NormalizedPoint] = []
        contour.append(point(bottomLeft.x, bottomLeft.y))
        contour.append(contentsOf: bottomCoordinates.map { point(Double($0), bottomFit.slope * Double($0) + bottomFit.intercept) })
        contour.append(point(bottomRight.x, bottomRight.y))
        contour.append(contentsOf: outputVerticalCoordinates.map { point(rightFit.slope * Double($0) + rightFit.intercept, Double($0)) })
        contour.append(point(topRight.x, topRight.y))
        contour.append(contentsOf: bottomCoordinates.reversed().map { point(Double($0), topFit.slope * Double($0) + topFit.intercept) })
        contour.append(point(topLeft.x, topLeft.y))
        contour.append(contentsOf: outputVerticalCoordinates.reversed().map { point(leftFit.slope * Double($0) + leftFit.intercept, Double($0)) })
        return simplifyClosed(contour, tolerance: 1.5 / Double(max(width, height)))
    }

    /// Up to two rows of equal holes at equal distances, the one with the
    /// smaller y first.
    private static func rows(_ blobs: [Blob], minimum: Int) -> [[Blob]] {
        func isLike(_ a: Double, _ b: Double, _ share: Double) -> Bool { abs(a - b) <= share * max(a, b) }
        var found: [(holes: [Blob], pitch: Double)] = []
        for seed in blobs {
            let holes = blobs.filter {
                abs($0.y - seed.y) <= 0.4 * seed.height && isLike($0.width, seed.width, 0.35) && isLike($0.height, seed.height, 0.35)
            }.sorted { $0.x < $1.x }
            guard holes.count >= minimum else { continue }
            let steps = zip(holes.dropFirst(), holes).map { $0.x - $1.x }
            let pitch = LinearDensityAnalyzer.median(steps)
            let width = LinearDensityAnalyzer.median(holes.map(\.width))
            guard pitchToWidth.contains(pitch / width),
                  Double(steps.count { isLike($0, pitch, 0.15) }) >= 0.7 * Double(steps.count) else { continue }
            found.append((holes, pitch))
        }
        found.sort { $0.holes.count > $1.holes.count }
        guard let first = found.first else { return [] }
        let second = found.first {
            abs($0.holes[0].y - first.holes[0].y) > 4 * first.holes[0].height && isLike($0.pitch, first.pitch, 0.08)
        }
        return ([first.holes] + (second.map { [$0.holes] } ?? [])).sorted { $0[0].y < $1[0].y }
    }

    /// Between the rows, in fractions of the scan from its bottom left.
    private static func limits(_ rows: [[Blob]], along: Int, across: Int, sideways: Bool) -> NormalizedRect {
        func middle(_ holes: [Blob], _ value: (Blob) -> Double) -> Double { LinearDensityAnalyzer.median(holes.map(value)) }
        var low = 0.0, high = Double(across)
        if rows.count == 2 {
            let margin = (middle(rows[1], \.y) - middle(rows[0], \.y)) / rowDistance * pictureMargin
            low = middle(rows[0]) { Double($0.maxY + 1) } + margin
            high = middle(rows[1]) { Double($0.minY) } - margin
        } else if let row = rows.first {
            let scale = middle(row, \.height) / holeHeight
            // The picture is on the side with more room.
            if middle(row, \.y) < Double(across) / 2 {
                low = middle(row) { Double($0.maxY + 1) } + scale * pictureMargin
            } else {
                high = middle(row) { Double($0.minY) } - scale * pictureMargin
            }
        }
        let from = low / Double(across), size = max(0, high - low) / Double(across)
        // Memory runs from the top; the frame from the bottom.
        return sideways
            ? NormalizedRect(x: from, y: 0, width: size, height: 1)
            : NormalizedRect(x: 0, y: 1 - from - size, width: 1, height: size)
    }

    // MARK: Clear film

    /// The flat tone of the film three to five pixels from the bare light. Any
    /// closer, a small decode mixes the two.
    private static func clearFilm(
        _ pixels: [SIMD3<Double>], beside holes: [Bool], light open: [Bool], _ width: Int, _ height: Int, isMasked: Bool, allowance: Double
    ) -> (base: RGBValue, count: Int, blocked: [Bool])? {
        func grown(_ mask: [Bool]) -> [Bool] {
            var result = mask
            for y in 0..<height { for x in 0..<width where mask[y * width + x] {
                for v in max(0, y - 1)...min(height - 1, y + 1) { for u in max(0, x - 1)...min(width - 1, x + 1) { result[v * width + u] = true } }
            } }
            return result
        }
        let blocked = grown(grown(open)), outer = (0..<5).reduce(holes) { mask, _ in grown(mask) }
        var light = SIMD3<Double>.zero, area = 0.0
        for i in pixels.indices where open[i] { light += pixels[i]; area += 1 }
        light /= max(area, 1)
        var ring = pixels.indices.filter { outer[$0] && !blocked[$0] }.map { pixels[$0] }
        // A holder is dark in every channel, and its edge next to it.
        ring.removeAll { $0.min() <= 0 || $0.max() < 0.12 * light.max() }
        let bright = ring.map { $0.max() }.sorted()
        guard bright.count >= 48 else { return nil }
        ring.removeAll { $0.max() < 0.5 * bright[bright.count * 3 / 4] }
        // Edge print, dust and the picture are denser than most of the ring.
        func middle(_ values: [SIMD3<Double>]) -> SIMD3<Double> {
            SIMD3(LinearDensityAnalyzer.median(values.map(\.x)), LinearDensityAnalyzer.median(values.map(\.y)), LinearDensityAnalyzer.median(values.map(\.z)))
        }
        func value(_ v: SIMD3<Double>) -> RGBValue { RGBValue(red: v.x, green: v.y, blue: v.z) }
        let guess = value(middle(ring))
        let near = allowance * light.max(), centre = SIMD3(guess.red, guess.green, guess.blue)
        let flat = ring.filter { sample in
            if near == 0 { return LinearDensityAnalyzer.agrees(value(sample), guess, tolerance: log(1.12)) }
            return (0..<3).allSatisfy { abs(sample[$0] - centre[$0]) <= max(near, 0.12 * centre[$0]) }
        }
        guard Double(flat.count) >= (isMasked || near > 0 ? 0.35 : 0.2) * Double(ring.count) else { return nil }
        let estimate = middle(flat), base = value(estimate)
        // Film holds some light back, and a mask most of the blue. In a bright
        // scan the red of both is clipped.
        guard estimate.x < light.x * 1.1, estimate.y < light.y * 0.95, estimate.z < light.z * 0.95 else { return nil }
        if isMasked { guard estimate.z < 0.6 * estimate.x, estimate.y < 0.85 * estimate.x else { return nil } }
        return (base, flat.count, blocked)
    }

    // MARK: The frame

    /// A frame that reaches into a row of holes, or takes in the clear film
    /// beside the picture, brought back to the picture.
    func picture(in frame: NormalizedRect, rgba: [Float], width: Int, height: Int) -> NormalizedRect {
        let limits = pictureLimits
        var left = max(frame.x, limits.x), right = min(frame.maxX, limits.maxX)
        var bottom = max(frame.y, limits.y), top = min(frame.maxY, limits.maxY)
        guard right - left > 0.2, top - bottom > 0.2 else { return frame }
        /// Whether a line of the frame shows clear film, bare light or the
        /// holder nearly all along.
        func isBorder(_ x: ClosedRange<Double>, _ y: ClosedRange<Double>) -> Bool {
            let us = Int(x.lowerBound * Double(width))...max(Int(x.lowerBound * Double(width)), min(width - 1, Int(x.upperBound * Double(width))))
            let vs = Int((1 - y.upperBound) * Double(height))...max(Int((1 - y.upperBound) * Double(height)), min(height - 1, Int((1 - y.lowerBound) * Double(height))))
            var border = 0, all = 0
            for v in vs { for u in us {
                let i = v * width + u, p = RGBValue(red: Double(rgba[i * 4]), green: Double(rgba[i * 4 + 1]), blue: Double(rgba[i * 4 + 2]))
                all += 1
                if openLight[i] || p.red < 0.1 * base.red
                    || p.red > 0 && p.green > 0 && p.blue > 0 && LinearDensityAnalyzer.agrees(p, base, tolerance: log(1.1)) { border += 1 }
            } }
            return Double(border) >= 0.85 * Double(all)
        }
        let stepX = 1 / Double(width), stepY = 1 / Double(height)
        /// Moves a side inwards over a narrow border. A wide one may be a dark
        /// picture and stays.
        func moved(_ side: Double, by step: Double, _ line: (Double) -> Bool) -> Double {
            let most = Int(0.05 / abs(step))
            var lines = 0
            while lines <= most, line(side + step * (Double(lines) + 0.5)) { lines += 1 }
            return lines > most ? side : side + step * Double(lines)
        }
        let rows = (bottom + 0.1 * (top - bottom))...(top - 0.1 * (top - bottom))
        left = moved(left, by: stepX) { isBorder($0...$0, rows) }
        right = moved(right, by: -stepX) { isBorder($0...$0, rows) }
        let columns = (left + 0.1 * (right - left))...(right - 0.1 * (right - left))
        bottom = moved(bottom, by: stepY) { isBorder(columns, $0...$0) }
        top = moved(top, by: -stepY) { isBorder(columns, $0...$0) }
        return NormalizedRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }
}

extension FilmAnalysis {
    /// Measures the densities on a linear raster of the scan as it lies on
    /// `canvas`, the top row first. Where the scan shows perforations, the
    /// frame is first brought back to the picture between them. `manual` is
    /// the frame the user has drawn, on the same canvas.
    public mutating func measureDensities(
        rgba: [Float], width: Int, height: Int, on canvas: ScanCanvas?,
        manual: NormalizedRect? = nil, externalFilmBase: RGBValue? = nil,
        rollReference: RollDensityReference? = nil, session: DensityScanSession? = nil,
        decoder: RawDecodeEngine = .platform
    ) {
        let film = FilmPerforations.find(rgba: rgba, width: width, height: height)
        if let film, manual == nil, hasDetectedAperture || film.count > 0 {
            let old = frame(on: canvas?.level)
            let picture = film.picture(in: old, rgba: rgba, width: width, height: height)
            if picture != old {
                aperture = picture
                apertureLevel = canvas?.level
                confidence = max(confidence, FilmFrameAnalyzer.minimumApertureConfidence)
                settle(on: canvas)
            }
        }
        let flat = sourceFlatFieldRevision, revision = effectiveRawDecodeRevision
        densityStatistics = LinearDensityAnalyzer.analyze(
            rgba: rgba, width: width, height: height, aperture: manual ?? frame(on: canvas?.level), rowOrder: .topToBottom,
            searchesFilmBorder: manual != nil || hasDetectedAperture, externalFilmBase: externalFilmBase, film: film
        ) { highlight in
            rollReference?.base(session: session?.identifying, flatFieldRevision: flat, revision: revision,
                                decoder: decoder, rule: DensityStatistics.currentRollBaseRevision, highlight: highlight)
        }
        densityStatistics?.scanSession = session?.identifying
        densityStatistics?.rawDecodeRevision = rawDecodeRevision
    }
}
