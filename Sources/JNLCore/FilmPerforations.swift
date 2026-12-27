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

    /// Kodak and Bell & Howell holes: 4.75 mm apart and 1.85 to 1.98 mm wide.
    private static let pitchToWidth = 1.9...3.1
    private static let minimumRow = 4
    /// Millimetres on 35 mm film: between the centres of the rows, a hole
    /// across the film, and from a hole to the picture.
    private static let rowDistance = 28.17, holeHeight = 2.79, pictureMargin = 0.55

    /// `rgba` is a linear raster of the whole scan, the top row first.
    static func find(rgba: [Float], width: Int, height: Int) -> FilmPerforations? {
        guard width >= 64, height >= 48, rgba.count >= width * height * 4 else { return nil }
        let pixels = (0..<width * height).map { i in
            SIMD3<Double>(Double(rgba[i * 4]), Double(rgba[i * 4 + 1]), Double(rgba[i * 4 + 2]))
        }
        let least = pixels.map { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite ? $0.min() : 0 }
        // The bare light is the brightest thing on the scan in the channel
        // the film holds back most.
        let light = least.sorted()[min(least.count - 1, Int(Double(least.count) * 0.997))]
        guard light > 0.05 else { return nil }
        // Halfway to a mask, and close to the light for a clear base.
        for share in [0.5, 0.7, 0.88] {
            let open = least.map { $0 >= light * share }
            let holes = blobs(open, width, height)
            for sideways in [false, true] {
                let rows = self.rows(sideways ? holes.map(\.turned) : holes)
                guard !rows.isEmpty else { continue }
                // Not beside a gap in the holder, which may shine on it.
                var found = open.map { _ in false }
                for hole in rows.joined() {
                    let hole = sideways ? hole.turned : hole
                    for y in hole.minY...hole.maxY { for x in hole.minX...hole.maxX { found[y * width + x] = true } }
                }
                guard let ring = clearFilm(pixels, beside: found, light: open, width, height, isMasked: false) else { continue }
                return FilmPerforations(
                    base: ring.base, baseSampleCount: ring.count,
                    pictureLimits: limits(rows, along: sideways ? height : width, across: sideways ? width : height, sideways: sideways),
                    openLight: ring.blocked, count: rows.reduce(0) { $0 + $1.count },
                    outlines: outlines(rows, width: width, height: height, sideways: sideways)
                )
            }
        }
        // No holes in view, but a gap beside the film: accepted only for a
        // clipped neutral light next to an orange mask.
        let open = pixels.indices.map { least[$0] >= 0.95 && pixels[$0].max() <= least[$0] * 1.15 }
        let area = open.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard area >= width * height / 500, area <= width * height * 2 / 5,
              let ring = clearFilm(pixels, beside: open, light: open, width, height, isMasked: true) else { return nil }
        return FilmPerforations(base: ring.base, baseSampleCount: ring.count,
                                pictureLimits: .wholeFrame, openLight: ring.blocked, count: 0, outlines: [])
    }

    // MARK: Holes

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

    private static func outlines(_ rows: [[Blob]], width: Int, height: Int, sideways: Bool) -> [FilmEdgeHole] {
        rows.joined().map { blob in
            let hole = sideways ? blob.turned : blob
            let center = NormalizedPoint(
                x: hole.x / Double(width),
                y: 1 - hole.y / Double(height)
            )
            let area = Double(hole.area)
            let rectangle = hole.width * hole.height
            let radius = min(hole.width, hole.height) * 0.45
            let estimated = sqrt(max(0, rectangle - area) / max(1, 4 - Double.pi))
            return FilmEdgeHole(
                center: center,
                width: hole.width / Double(width),
                height: hole.height / Double(height),
                cornerRadiusPixels: min(radius, estimated),
                pixelSize: FilmEdgePixelSize(width: width, height: height)
            )
        }
    }

    /// Up to two rows of equal holes at equal distances, the one with the
    /// smaller y first.
    private static func rows(_ blobs: [Blob]) -> [[Blob]] {
        func isLike(_ a: Double, _ b: Double, _ share: Double) -> Bool { abs(a - b) <= share * max(a, b) }
        var found: [(holes: [Blob], pitch: Double)] = []
        for seed in blobs {
            let holes = blobs.filter {
                abs($0.y - seed.y) <= 0.4 * seed.height && isLike($0.width, seed.width, 0.35) && isLike($0.height, seed.height, 0.35)
            }.sorted { $0.x < $1.x }
            guard holes.count >= minimumRow else { continue }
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
        _ pixels: [SIMD3<Double>], beside holes: [Bool], light open: [Bool], _ width: Int, _ height: Int, isMasked: Bool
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
        let flat = ring.filter { LinearDensityAnalyzer.agrees(value($0), guess, tolerance: log(1.12)) }
        guard Double(flat.count) >= (isMasked ? 0.35 : 0.2) * Double(ring.count) else { return nil }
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
        manual: NormalizedRect? = nil, externalFilmBase: RGBValue? = nil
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
        densityStatistics = LinearDensityAnalyzer.analyze(
            rgba: rgba, width: width, height: height, aperture: manual ?? frame(on: canvas?.level), rowOrder: .topToBottom,
            searchesFilmBorder: manual != nil || hasDetectedAperture, externalFilmBase: externalFilmBase, film: film
        )
    }
}
