import Foundation
import JNLCore

extension Scan {
    func sampleRect(at point: NormalizedPoint, radius: Double) -> RenderRect {
        let r = Double(min(width, height)) * min(0.08, max(0.002, radius.isFinite ? radius : 0.012))
        return RenderRect(
            x: point.x * Double(width) - r, y: point.y * Double(height) - r,
            width: 2 * r, height: 2 * r
        ).intersection(extent)
    }

    func trimmedMean(_ rect: RenderRect) throws -> RGBValue {
        guard rect.width >= 1, rect.height >= 1 else { throw RenderError.invalidSample }
        let box = rect.integral.intersection(extent)
        var channels = [[Float]](repeating: [], count: 3)
        for y in Int(box.y)..<Int(box.maxY) {
            try Task.checkCancellation()
            for x in Int(box.x)..<Int(box.maxX) {
                let p = read(x, y)
                guard p.x.isFinite, p.y.isFinite, p.z.isFinite, p.min() >= 0 else { continue }
                for i in 0..<3 { channels[i].append(p[i]) }
            }
        }
        let n = channels[0].count
        let trim = n / 10
        guard n >= 4 else { throw RenderError.invalidSample }
        func mean(_ values: [Float]) -> Double {
            values.sorted()[trim..<(n - trim)].reduce(0) { $0 + Double($1) } / Double(n - 2 * trim)
        }
        let result = RGBValue(red: mean(channels[0]), green: mean(channels[1]), blue: mean(channels[2]))
        guard min(result.red, result.green, result.blue) > DensityDevelopmentProfile.minimumSignal,
            max(result.red, result.green, result.blue) < 8
        else { throw RenderError.invalidSample }
        return result
    }

    func allowed(_ area: NormalizedRect) -> PixelRect {
        let safe = area.clamped()
        return PixelRect(
            minX: Int(ceil(safe.x * Double(width))), minY: Int(ceil(safe.y * Double(height))),
            maxX: Int(floor(safe.maxX * Double(width))), maxY: Int(floor(safe.maxY * Double(height))))
    }
}

extension Renderer {
    public static func sampleDensityReference(
        _ request: RenderRequest, at point: NormalizedPoint,
        sampleRadius: Double = 0.012
    ) throws -> DensityReference {
        let scan = try Scan(request)
        let p = point.clamped()
        let color = try scan.trimmedMean(scan.sampleRect(at: p, radius: sampleRadius))
        return DensityReference(
            linearRGB: color, point: p, sourceAssetID: request.sourceAssetID,
            sourceFlatFieldRevision: scan.field?.revision)
    }

    /// The caller retains the same immutable decoder buffer as the preview.
    /// Points and patches are relative to the virtual frame, bottom left.
    public static func sampleLinearPatches(
        _ request: RenderRequest, at centers: [NormalizedPoint],
        spacingFraction: Double = 0.22
    ) throws -> (samples: [RGBValue], flatFieldRevision: UUID?) {
        guard centers.count >= 2, spacingFraction.isFinite else { throw RenderError.invalidSample }
        let scan = try Scan(request)
        let points = centers.map { SIMD2($0.x * Double(scan.width), $0.y * Double(scan.height)) }
        let colors = try points.indices.map { i in
            let p = points[i]
            var spacing = Double.infinity
            for j in points.indices where j != i {
                let d = points[j] - p
                spacing = min(spacing, sqrt((d * d).sum()))
            }
            let h = max(1.5, spacing * spacingFraction)
            let r = RenderRect(x: p.x - h, y: p.y - h, width: 2 * h, height: 2 * h)
            guard r.x >= 0, r.y >= 0, r.maxX <= scan.extent.width, r.maxY <= scan.extent.height
            else { throw RenderError.invalidSample }
            return try scan.trimmedMean(r)
        }
        return (colors, scan.field?.revision)
    }

    /// The scan as the density analysis sees it, for reading single spots.
    public static func scanMap(_ request: RenderRequest, longEdge: Int) throws -> ScanMap {
        let scan = try Scan(request)
        let scale = min(1, Double(longEdge) / Double(max(scan.width, scan.height)))
        let width = max(1, Int((Double(scan.width) * scale).rounded()))
        let height = max(1, Int((Double(scan.height) * scale).rounded()))
        let pixels = try scan.resized(width: width, height: height)
        var values = [Float]()
        values.reserveCapacity(pixels.count * 4)
        for pixel in pixels { for channel in 0..<4 { values.append(pixel[channel]) } }
        var mask: [UInt8]?
        if let sourceMask = request.source.clippingMask {
            var resized = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height {
                let y0 = y * scan.height / height, y1 = max(y0 + 1, (y + 1) * scan.height / height)
                for x in 0..<width {
                    let x0 = x * scan.width / width, x1 = max(x0 + 1, (x + 1) * scan.width / width)
                    var bits: UInt8 = 0
                    for sy in y0..<min(scan.height, y1) {
                        for sx in x0..<min(scan.width, x1) { bits |= sourceMask[sy * scan.width + sx] }
                    }
                    resized[y * width + x] = bits
                }
            }
            mask = resized
        } else {
            mask = nil
        }
        guard let map = ScanMap(width: width, height: height, rgba: values,
                                clippingMode: request.source.clippingMode, clippingLimits: request.source.clippingLimits,
                                clippingMask: mask) else { throw RenderError.invalidSample }
        return map
    }

    public static func sampleNeutralWhiteBalance(
        _ request: RenderRequest, at point: NormalizedPoint,
        sampleRadius: Double = 0.012
    ) throws -> NeutralWhiteBalance {
        guard request.isConverted || request.isSlide else { throw RenderError.requiresConversion }
        var request = request
        request.adjustments = request.adjustments.rendered
        let scan = try Scan(request)
        let analysis = request.isSlide ? nil : try analyze(request, scan: scan, refresh: false)
        let framing = scan.framing(request.adjustments, analysis)
        let p = framing.canvas?.point(forScanPoint: point.clamped()) ?? point.clamped()
        let aperture = framing.aperture.clamped()
        guard p.x >= aperture.x, p.x <= aperture.maxX, p.y >= aperture.y, p.y <= aperture.maxY
        else { throw RenderError.outsideAperture }
        let upright = UprightScan(
            try Repairs(scan, request, spots: request.adjustments.resolvedHealSpots), framing.canvas)
        let rect = RenderRect(x: aperture.x, y: aperture.y, width: aperture.width, height: aperture.height)
            .scaled(upright.extent.width, upright.extent.height)
        let radius = min(0.08, max(0.002, sampleRadius.isFinite ? sampleRadius : 0.012))
        let reach = Double(min(upright.width, upright.height)) * radius
        let patch = RenderRect(x: p.x * upright.extent.width - reach, y: p.y * upright.extent.height - reach,
                               width: 2 * reach, height: 2 * reach)
            .intersection(upright.extent).intersection(rect)
        // CIAreaAverage includes the whole pixels strictly within the
        // sampling rectangle. A subpixel sliver contributes no colour.
        let left = Int(ceil(patch.x))
        let right = Int(floor(patch.maxX))
        let bottom = Int(ceil(patch.y))
        let top = Int(floor(patch.maxY))
        guard right > left, top > bottom else { throw RenderError.invalidSample }
        let develop = analysis.map { Developer($0, request.adjustments, scan.field?.revision, request.rollReference) }
        var sum = SIMD3<Double>.zero
        for y in bottom..<top {
            try Task.checkCancellation()
            for x in left..<right {
                let raw = upright.read(x, y)
                sum += SIMD3<Double>(develop?.apply(raw) ?? raw)
            }
        }
        let average = truncateHalf(RGB(sum / Double((right - left) * (top - bottom))))
        let bytes = (Curve.encode(average).bounded * 255).rounded(.toNearestOrEven)
        let sampled = RGBValue(
            red: Double(bytes.x) / 255, green: Double(bytes.y) / 255, blue: Double(bytes.z) / 255)
        guard
            let result = NeutralWhiteBalanceSampler.correction(
                at: point.clamped(), sampledColor: sampled,
                sampleRadius: radius, sourceFlatFieldRevision: scan.field?.revision)
        else { throw RenderError.invalidSample }
        return result
    }

    public static func suggestHealSource(
        _ request: RenderRequest, spot: HealSpot, otherSpots: [HealSpot] = [],
        allowedArea: NormalizedRect? = nil
    ) throws -> NormalizedPoint? {
        let scan = try Scan(request)
        let repaired = try Repairs(scan, request, spots: otherSpots)
        let pixel = spot.pixelSpot(imageWidth: scan.width, imageHeight: scan.height)
        let region = HealSourceFinder.searchBounds(for: pixel).intersection(scan.bounds)
        guard !region.isEmpty else { return nil }
        let values = try parallelRows(region.width, region.height) { x, y in
            Pixel(repaired.read(x + region.minX, y + region.minY), 1)
        }
        let raster = HealRaster(
            width: region.width, height: region.height, originX: region.minX, originY: region.minY,
            pixels: values.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
        guard
            let offset = HealSourceFinder.bestOffset(
                for: pixel, in: raster, allowed: allowedArea.map(scan.allowed))
        else { return nil }
        return NormalizedPoint(
            x: spot.anchor.x + offset.dx / Double(scan.width),
            y: spot.anchor.y + offset.dy / Double(scan.height)
        ).clamped()
    }

    /// Resample IR in lockstep with the visible raster without healing or
    /// applying a gain to it. Both detector planes start at the bottom left.
    public static func detectDust(
        _ request: RenderRequest, sensitivity: Double = 0.5, searchArea: NormalizedRect? = nil,
        existing: [HealSpot] = [], maxDimension: Int = 3000
    ) throws -> DustDetectionResult {
        let scan = try Scan(request)
        guard maxDimension > 0 else { throw RenderError.invalidRegion }
        let repaired = try Repairs(scan, request, spots: existing)
        let scale = min(1, Double(maxDimension) / Double(max(scan.width, scan.height)))
        let width = max(8, Int((Double(scan.width) * scale).rounded()))
        let height = max(8, Int((Double(scan.height) * scale).rounded()))
        let ir = request.raw ? nil : scan.image.infrared
        @Sendable func read(_ x: Int, _ y: Int) -> Pixel {
            Pixel(repaired.read(x, y), ir?[scan.index(x, y)] ?? 1)
        }
        let values: [Pixel]
        if width == scan.width && height == scan.height {
            values = try parallelRows(width, height, read)
        } else {
            let horizontal = Lanczos(input: scan.width, output: width, scale: Double(width) / Double(scan.width))
            let vertical = Lanczos(input: scan.height, output: height, scale: Double(height) / Double(scan.height))
            values = try Lanczos.strip(horizontal, vertical, first: 0, count: height, read: read)
        }
        let raster = HealRaster(
            width: width, height: height, pixels: values.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
        var luminance = [Float](repeating: 0, count: width * height)
        for index in luminance.indices {
            let offset = index * 4
            luminance[index] = (raster.pixels[offset] + raster.pixels[offset + 1] + raster.pixels[offset + 2]) / 3
        }
        var channel = DustDetectionChannel.visible
        var plane = luminance
        let polarity: DustDetectionPolarity = request.isSlide ? .light : .dark
        var infraredShowsPicture = false
        if let infrared = ir.map({ _ in values.map(\.w) }),
            DustDetector.isInfraredChannel(infrared, width: width, height: height)
        {
            if DustDetector.infraredShowsPicture(
                infrared: infrared, luminance: luminance, width: width, height: height)
            {
                infraredShowsPicture = true
            } else {
                channel = .infrared
                plane = infrared
            }
        }
        try Task.checkCancellation()

        let allowed = searchArea.map { $0.clamped() }.map { area in
            PixelRect(
                minX: Int(ceil(area.x * Double(width))), minY: Int(ceil(area.y * Double(height))),
                maxX: Int(floor(area.maxX * Double(width))), maxY: Int(floor(area.maxY * Double(height))))
        }
        // Stay a little inside the aperture: its edge is a strong feature.
        let inset = max(2, min(width, height) / 100)
        let searchBounds = allowed.map {
            PixelRect(minX: $0.minX + inset, minY: $0.minY + inset, maxX: $0.maxX - inset, maxY: $0.maxY - inset)
        }
        let capacity = max(0, min(400, HealSpot.maximumCount - existing.count))
        let defects = DustDetector.detect(
            plane: plane,
            width: width,
            height: height,
            options: DustDetectionOptions(
                channel: channel,
                polarity: polarity,
                sensitivity: sensitivity,
                maximumDefects: capacity,
                searchBounds: searchBounds
            ),
            rgb: channel == .visible ? raster : nil
        )
        let origin: HealSpotOrigin = channel == .infrared ? .infrared : .automatic
        // The infrared plane is never healed, so drop finds that existing
        // repairs already cover.
        let covered = existing.map { $0.pixelSpot(imageWidth: width, imageHeight: height) }
        let fresh = defects.filter { defect in
            !covered.contains { spot in
                defect.path.allSatisfy { spot.distance(to: $0) <= spot.radius }
            }
        }
        let candidates = DustDetector.healSpots(for: fresh, imageWidth: width, imageHeight: height, origin: origin)
        let pixelSpots = candidates.map { $0.pixelSpot(imageWidth: width, imageHeight: height) }
        var spots: [HealSpot] = []
        spots.reserveCapacity(candidates.count)
        for (index, candidate) in candidates.enumerated() {
            if index % 16 == 0 { try Task.checkCancellation() }
            var others = pixelSpots
            others.remove(at: index)
            guard
                let offset = HealSourceFinder.bestOffset(
                    for: pixelSpots[index],
                    in: raster,
                    allowed: allowed,
                    avoiding: others
                )
            else { continue }
            var spot = candidate
            spot.source = NormalizedPoint(
                x: candidate.anchor.x + offset.dx / Double(width),
                y: candidate.anchor.y + offset.dy / Double(height)
            ).clamped()
            // Without trustworthy infrared, finds are only proposals.
            spot.isEnabled = channel == .infrared
            if channel == .visible { spot.isPendingReview = true }
            spots.append(spot)
        }
        return DustDetectionResult(spots: spots, channel: channel, infraredShowsPicture: infraredShowsPicture)
    }

}

