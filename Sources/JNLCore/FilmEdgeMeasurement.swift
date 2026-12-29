import Foundation

public extension FilmEdgeDetector {
    /// Native pixels, before any crop. At 1024 px even a 68 mm panorama
    /// has ~28 px across a perforation. Also require a resolved opening and
    /// room for the eight-pixel clear-film samples on each side.
    static let minimumScanLongEdge = 1024
    static let minimumScanShortEdge = 320
    static let minimumPictureSide = 256

    /// Top row first, linear sRGB. Both adapters pass the original decode.
    static func measureSource(
        rgba: [Float], width: Int, height: Int, aperture: NormalizedRect,
        assetID: UUID, fingerprint: String, isSlide: Bool = false,
        format: FilmEdgeFormat = .perforated35, isInsideRoll: Bool = true,
        minimumLongEdge: Int = minimumScanLongEdge
    ) throws -> SourceMeasurement {
        try rgba.withUnsafeBufferPointer {
            try measureSource(buffer: $0, width: width, height: height, aperture: aperture,
                              assetID: assetID, fingerprint: fingerprint, isSlide: isSlide,
                              format: format, isInsideRoll: isInsideRoll, minimumLongEdge: minimumLongEdge)
        }
    }

    /// The portable decoder already owns a contiguous buffer of float4.
    static func measureSource(
        buffer: UnsafeBufferPointer<Float>, width: Int, height: Int, aperture: NormalizedRect,
        assetID: UUID, fingerprint: String, isSlide: Bool, format: FilmEdgeFormat,
        isInsideRoll: Bool = true, minimumLongEdge: Int = minimumScanLongEdge
    ) throws -> SourceMeasurement {
        try Task.checkCancellation()
        guard !isSlide else { throw SourceFailure.slide }
        guard isInsideRoll else { throw SourceFailure.outsideRoll }
        guard max(width, height) >= max(minimumScanLongEdge, minimumLongEdge),
              min(width, height) >= minimumScanShortEdge, width <= buffer.count / 4 / height
        else { throw SourceFailure.insufficientResolution }
        let w = Double(width), h = Double(height)
        let dx = w * aperture.width, dy = h * aperture.height
        guard aperture.width >= 0.25, aperture.height >= 0.25,
              aperture.width <= 0.98, aperture.height <= 0.98,
              min(aperture.x, 1 - aperture.maxX) * w >= 7.99, min(aperture.y, 1 - aperture.maxY) * h >= 7.99,
              max(dx, dy) <= 3.25 * min(dx, dy) else { throw SourceFailure.noBelievableAperture }
        guard min(dx, dy).rounded() >= Double(minimumPictureSide) else { throw SourceFailure.insufficientResolution }
        let scan = EdgeReader(pixels: buffer, width: width, height: height, aperture: aperture)
        let size = FilmEdgePixelSize(width: width, height: height)
        let matte: FilmEdgeMatte?
        let legacy: Bool
        if format == .perforated35 {
            let holes = try FilmPerforations.measuredHoles(buffer, width: width, height: height)
            try Task.checkCancellation()
            let fullFrame = try scan.verifyRows(holes)
            legacy = fullFrame && max(width, height) >= 3000
            matte = .init(size: size, holes: holes)
        } else {
            matte = nil
            legacy = false
        }

        let boundary = try scan.readBoundary(unperforated: matte == nil)
        // Existing full-frame scans with a dark picture may have no visible
        // contour. Preserve the deliberate aperture fallback only there.
        guard boundary != nil || legacy else { throw SourceFailure.noClearFilm }
        let corners = boundary?.corners ?? scan.expectedCorners
        let error = boundary.map { _ in
            LinearDensityAnalyzer.median(zip(corners, scan.expectedCorners).map {
                max(abs($0.x - $1.x) * w, abs($0.y - $1.y) * h)
            })
        }
        let snapshot = FilmEdgeSourceSnapshot(
            assetID: assetID, fingerprint: fingerprint, corners: legacy ? scan.expectedCorners : corners,
            sourceSize: size, matte: matte, filmBounds: boundary?.bounds, frameContour: boundary?.corners,
            frameContourWasFallback: boundary == nil
        )
        guard snapshot.isValid else { throw SourceFailure.noBelievableAperture }
        guard snapshot.isWithinStorageBudget else { throw SourceFailure.tooComplex }
        return SourceMeasurement(snapshot: snapshot, reliable: boundary != nil, frameErrorPixels: error,
                                 searchBandPixels: Double(scan.band))
    }
}

private struct EdgeReader {
    typealias Failure = FilmEdgeDetector.SourceFailure
    typealias RGB = SIMD3<Double>
    let pixels: UnsafeBufferPointer<Float>
    let width, height: Int
    let aperture: NormalizedRect
    var band: Int { max(6, min(width, height) / 50) }

    var expectedCorners: [NormalizedPoint] {
        [.init(x: aperture.x, y: aperture.y), .init(x: aperture.maxX, y: aperture.y),
         .init(x: aperture.maxX, y: aperture.maxY), .init(x: aperture.x, y: aperture.maxY)]
    }

    /// The short side of a half frame runs along the strip. Do not infer
    /// direction from picture aspect or from the orientation of the camera.
    func verifyRows(_ holes: [FilmEdgeHole]) throws -> Bool {
        let w = Double(width), h = Double(height)
        let below = holes.filter { $0.bounds.maxY <= aperture.y }
        let above = holes.filter { $0.bounds.y >= aperture.maxY }
        let horizontal = min(below.count, above.count) >= 3
        let low = horizontal ? below : holes.filter { $0.bounds.maxX <= aperture.x }
        let high = horizontal ? above : holes.filter { $0.bounds.x >= aperture.maxX }
        guard min(low.count, high.count) >= 3, low.count + high.count == holes.count else {
            throw Failure.noWholeHolesOnBothSides
        }
        func positions(_ row: [FilmEdgeHole]) -> [Double] {
            row.map { horizontal ? $0.center.x * w : $0.center.y * h }.sorted()
        }
        func across(_ row: [FilmEdgeHole]) -> Double {
            LinearDensityAnalyzer.median(row.map { horizontal ? $0.center.y * h : $0.center.x * w })
        }
        let a = positions(low), b = positions(high)
        let pitch = LinearDensityAnalyzer.median(zip(a.dropFirst(), a).map(-) + zip(b.dropFirst(), b).map(-))
        let length = horizontal ? aperture.width * w : aperture.height * h
        let span = horizontal ? aperture.height * h : aperture.width * w
        // 4.75 mm pitch, 28.17 mm between rows. Require corresponding
        // holes, not two arbitrary runs of edge lettering.
        let matches = a.count { x in b.contains { abs($0 - x) < 0.25 * pitch } }
        guard matches >= 3, (4.9...7.0).contains((across(high) - across(low)) / pitch),
              (3.2...15.5).contains(length / pitch), (2.3...5.6).contains(span / pitch),
              holes.allSatisfy({ hole in
                  let along = horizontal ? hole.width * w : hole.height * h
                  let across = horizontal ? hole.height * h : hole.width * w
                  return along >= 16 && (0.29...0.56).contains(along / pitch) && (0.42...0.76).contains(across / pitch)
              }) else { throw Failure.not35mmFullFrame }
        return (1.15...1.85).contains(length / span)
    }

    private func pixel(_ x: Int, _ y: Int) -> RGB {
        let i = (y * width + x) * 4
        return RGB(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
    }

    private func median(_ values: [RGB]) -> RGB {
        RGB(LinearDensityAnalyzer.median(values.map(\.x)), LinearDensityAnalyzer.median(values.map(\.y)),
            LinearDensityAnalyzer.median(values.map(\.z)))
    }

    private func agrees(_ sample: RGB, _ base: RGB) -> Bool {
        let ratio = sample / base
        return ratio.min() >= 0.80 && ratio.max() <= 1.20
    }

    private struct Side {
        let position: Double
        let base: RGB
        let margin: Double
        let bareLight: Bool
    }

    /// Take 49 independent cuts across a side. A real negative gets
    /// denser going into the picture. The reversed transition from holder
    /// to base, and a few isolated letters, cannot establish a side.
    private func side(xAxis: Bool, far: Bool, unperforated: Bool) throws -> Side? {
        let across = xAxis ? width : height, along = xAxis ? height : width
        let rect = aperture.verticallyFlipped()
        let start = xAxis ? rect.y : rect.x, length = xAxis ? rect.height : rect.width
        let origin = xAxis ? rect.x : rect.y, end = xAxis ? rect.maxX : rect.maxY
        let expected = Int(((far ? end : origin) * Double(across)).rounded())
        let lo = max(8, expected - band), hi = min(across - 8, expected + band)
        guard lo <= hi else { return nil }
        var cuts = [(position: Int, base: RGB, margin: Int, bare: Bool)]()
        for i in 0..<49 {
            try Task.checkCancellation()
            let t = Int((start + length * (0.06 + 0.88 * Double(i) / 48)) * Double(along))
            func sample(_ index: Int) -> RGB { xAxis ? pixel(index, t) : pixel(t, index) }
            var best = 0.0, position = expected
            for j in lo...hi {
                let sign = far ? -1.0 : 1.0
                let sharp = (sample(j - 1) - sample(j)).sum()
                let broad = (sample(j - 3) - sample(j + 2)).sum()
                let score = sign * (sharp + broad)
                if score > best { best = score; position = j }
            }
            guard best > 0 else { continue }
            func outside(_ d: Int) -> RGB { sample(far ? position + d - 1 : position - d) }
            let base = median((3...8).map(outside))
            let inside = sample(far ? position - 4 : position + 3)
            guard base.min() > 0, base.max() > 0.045, inside.sum() < base.sum() * 0.91,
                  (3...8).count(where: { agrees(outside($0), base) }) >= 5 else { continue }
            let limit = far ? across - position : position
            var margin = 8, bare = false
            if unperforated {
                // Stop at the first sustained change to holder or backlight.
                // A single speck in clear film is not the edge of the strip.
                var run = 0
                for d in 8...limit {
                    run = agrees(outside(d), base) ? 0 : run + 1
                    if run == 3 {
                        margin = d - 3
                        bare = (outside(d) / base).min() > 1.25
                        break
                    }
                    margin = d
                }
            }
            cuts.append((position, base, margin, bare))
        }
        let minimum = unperforated ? 35 : 25
        guard cuts.count >= minimum else { return nil }
        let position = LinearDensityAnalyzer.median(cuts.map { Double($0.position) })
        let base = median(cuts.map(\.base))
        let good = cuts.filter { abs(Double($0.position) - position) <= 1.5 && agrees($0.base, base) && $0.margin >= 8 }
        guard good.count >= minimum else { return nil }
        return Side(position: position, base: base, margin: LinearDensityAnalyzer.median(good.map { Double($0.margin) }),
                    bareLight: good.count(where: \.bare) >= minimum)
    }

    func readBoundary(unperforated: Bool) throws -> (corners: [NormalizedPoint], bounds: NormalizedRect?)? {
        guard let left = try side(xAxis: true, far: false, unperforated: unperforated),
              let right = try side(xAxis: true, far: true, unperforated: unperforated),
              let top = try side(xAxis: false, far: false, unperforated: unperforated),
              let bottom = try side(xAxis: false, far: true, unperforated: unperforated) else { return nil }
        let w = Double(width), h = Double(height)
        func rounded(_ value: Double) -> Double { (value * 1_000_000).rounded() / 1_000_000 }
        func point(_ x: Double, _ y: Double) -> NormalizedPoint { .init(x: rounded(x / w), y: rounded(1 - y / h)) }
        let corners = [point(left.position, bottom.position), point(right.position, bottom.position),
                       point(right.position, top.position), point(left.position, top.position)]
        // The saved aperture is an estimate. Apply the floor to the
        // measured opening as well, even if the estimate was generous.
        let dx = right.position - left.position, dy = bottom.position - top.position
        guard min(dx, dy) >= Double(FilmEdgeDetector.minimumPictureSide) else { throw Failure.insufficientResolution }
        let sides = [left, right, top, bottom]
        let base = median(sides.map(\.base))
        guard sides.allSatisfy({ agrees($0.base, base) }) else { return nil }
        guard unperforated else { return (corners, nil) }
        let masked = base.x > 1.10 * base.y && base.y > 1.10 * base.z
        let lightAcrossX = left.bareLight && right.bareLight, lightAcrossY = top.bareLight && bottom.bareLight
        guard masked || lightAcrossX || lightAcrossY else { return nil }
        let aspect = max(dx, dy) / min(dx, dy)
        let gates: [CropAspectPreset] = [.square, .film645, .film67, .film69, .film612, .film617]
        // On 645 the 56 mm gate dimension is the longer one. In square
        // frames either pair of sides may run across the strip.
        let plausible = gates.contains { gate in
            guard let ratio = gate.longToShort, abs(aspect / ratio - 1) <= 0.065 else { return false }
            func fits(_ span: Double, _ a: Double, _ b: Double) -> Bool {
                (0.065...0.16).contains((a + b) / span) && min(a, b) >= 0.015 * span
            }
            let acrossX = (dx > dy) == (gate == .film645)
            return ((gate == .square || acrossX) && (masked || lightAcrossX) && fits(dx, left.margin, right.margin))
                || ((gate == .square || !acrossX) && (masked || lightAcrossY) && fits(dy, top.margin, bottom.margin))
        }
        guard plausible, sides.allSatisfy({ $0.margin <= 0.18 * min(dx, dy) }) else { throw Failure.wrongFormat }
        // A uniform card or a dark mask inside a coloured box is not an
        // exposed picture. Require density variation well inside the gate.
        // As with FilmHole, the clear base is the transmission ceiling in
        // each channel. Allow occasional dust, flare and noisy samples.
        var samples = [Double]()
        var aboveBase = 0
        for i in 1...11 { for j in 1...11 {
            let p = pixel(Int(left.position + dx * Double(i) / 12), Int(top.position + dy * Double(j) / 12))
            if (p / base).max() > FilmHole.minimumExcess { aboveBase += 1 }
            samples.append(p.sum() / base.sum())
        } }
        samples.sort()
        guard aboveBase <= 12, samples[108] - samples[12] > 0.04, samples[60] < 0.94 else { return nil }
        let a = point(left.position - left.margin, bottom.position + bottom.margin)
        let b = point(right.position + right.margin, top.position - top.margin)
        return (corners, .init(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
    }
}
