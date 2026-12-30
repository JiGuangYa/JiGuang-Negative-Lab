import JNLStudio
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import JNLCore
import Metal
import OSLog
import UniformTypeIdentifiers

typealias RenderedFrame = StudioFrame<CGImage>
typealias RenderedDetailRegion = StudioDetailRegion<CGImage>
typealias RenderedThumbnail = StudioThumbnail<CGImage>
typealias FilmStripAnalysisPreview = StudioStripPreview<CGImage>

private struct NegativeProfile: Sendable {
    var low: SIMD3<Double>
    var high: SIMD3<Double>
    var channelGamma: SIMD3<Double>
    var filmBase: FilmBaseColor

    init(analysis: FilmAnalysis) {
        low = SIMD3(analysis.low.red, analysis.low.green, analysis.low.blue)
        high = SIMD3(analysis.high.red, analysis.high.green, analysis.high.blue)
        channelGamma = SIMD3(
            analysis.channelGamma.red,
            analysis.channelGamma.green,
            analysis.channelGamma.blue
        )
        filmBase = analysis.filmBase
    }
}

/// A preview may use a fallback. Keep the first failure with this graph only.
final class RenderStatus {
    private(set) var missingStep: String?

    init(missingStep: String? = nil) {
        self.missingStep = missingStep
    }

    func fallback(_ step: String, to image: CIImage) -> CIImage {
        if missingStep == nil { missingStep = step }
        return image
    }
}

private struct PreparedSource {
    var image: CIImage
    var rawDecodeRevision: RawDecodeRevision = .extendedHighlights
    var flatFieldRevision: UUID?
    var healKey: HealPreviewKey?
    var healInput: HealInput = .scan
    var flatFieldFailure: String?
    var request: SourceRequest?
}

/// What `preparedSource` decoded, so a measurement can decode it again.
private struct SourceRequest {
    let asset: FilmAsset
    let flatFieldProfile: FlatFieldProfile?
    let maxDimension: CGFloat?
    let forPreview: Bool
    let previewSource: PreviewSourceIdentity?
}

/// Only upstream changes invalidate linear repairs.
private struct HealPreviewKey: Equatable {
    let source: PreviewSourceIdentity
    let dimension: CGFloat
    let spots: [HealSpot]
    var flatFieldRevision: UUID?
    var hasLensCorrection = false
    var extent = CGRect.zero

    init?(asset: FilmAsset, dimension: CGFloat?, source: PreviewSourceIdentity?) {
        let adjustments = asset.adjustments.rendered
        guard let dimension, let repairs = adjustments.healSpots, !repairs.isEmpty else { return nil }
        spots = adjustments.resolvedHealSpots.filter(\.isEnabled)
        guard !spots.isEmpty, let identity = source ?? PreviewSourceIdentity(asset) else { return nil }
        self.source = identity
        self.dimension = dimension
    }
}

private struct DecodedSource {
    var image: CIImage
    var decodeClass: FlatFieldDecodeClass
    var rawSourceOrientation: RAWSourceOrientation?
    var rawOrientationFlag: Int?
    /// Full-resolution dimensions after the decoder's EXIF orientation.
    var nativePixelWidth: Int
    var nativePixelHeight: Int
    var hasLensCorrection = false
}

actor ImagePipeline: StudioSourceReader {
    static let supportedExtensions = StudioGeometry.supportedExtensions
    static func detailPixelSize(metadata: ImageMetadata, asset: FilmAsset) -> CGSize {
        StudioGeometry.detailPixelSize(metadata: metadata, asset: asset)
    }

    private let context: CIContext
    private let displayColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    private let analysisColorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!
    private let samplingColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let negativeKernel: CIColorKernel?
    private let gradingKernel: CIColorKernel?
    private let monochromeKernel: CIColorKernel?
    private let toningKernel: CIColorKernel?
    private let whiteBalanceKernel: CIColorKernel?
    private let localToneKernel: CIColorKernel?
    private let skinProtectionKernel: CIColorKernel?
    private let filmEdgeKernel: CIColorKernel?
    #if JNL_STORE_DIAGNOSTICS
    @TaskLocal static var forceBitmapPatches = false
    @TaskLocal static var failedHealRead: Int?
    @TaskLocal static var beforeHealSpot: (@Sendable () -> Void)?
    var hasPreviewRepairs: Bool { previewRepairs != nil }
    #endif
    #if JNL_PERF_BENCHMARK
    enum RegionEvent { case started, finished(cancelled: Bool) }
    @TaskLocal static var regionEvents: AsyncStream<RegionEvent>.Continuation?
    #endif
    private let text: (any TextRasterizer)?
    private let observeHealBuffers: (@Sendable (HealBufferUsage) -> Void)?
    private typealias PreviewRepairs = (key: HealPreviewKey, patches: [HealPatch])
    private var previewRepairs: PreviewRepairs?

    /// The scan of the photo that several developments are being looked at,
    /// already decoded and as large as the preview needs it.
    private struct VariantKey: Equatable {
        let source: PreviewSourceIdentity
        let crop: NormalizedRect?
        let flatFieldRevision: UUID?
        let hasFlatField: Bool
        let scale: CGFloat
        let dimension: CGFloat
    }
    private var variantSource: (key: VariantKey, prepared: PreparedSource)?

    private struct ProcessedFrame {
        let image: CIImage
        let analysis: FilmAnalysis?
        let crop: NormalizedRect?
        let missingStep: String?
        let repairs: PreviewRepairs?
    }

    // Publish only after all deferred drawing succeeded and the caller still wants the frame.
    private func finishPreview(_ frame: ProcessedFrame) throws {
        try Task.checkCancellation()
        if let repairs = frame.repairs, frame.missingStep == nil { previewRepairs = repairs }
    }

    init(text: (any TextRasterizer)? = nil, observeHealBuffers: (@Sendable (HealBufferUsage) -> Void)? = nil) {
        self.text = text
        self.observeHealBuffers = observeHealBuffers
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(
                mtlDevice: device,
                options: [
                    .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB) as Any,
                    .outputColorSpace: CGColorSpace(name: CGColorSpace.displayP3) as Any,
                    // Interactive RAW edits rebuild the graph frequently. Do
                    // not retain every intermediate Metal texture between
                    // frames; this keeps long editing sessions bounded.
                    .cacheIntermediates: false
                ]
            )
        } else {
            context = CIContext(options: [
                .useSoftwareRenderer: false,
                .cacheIntermediates: false
            ])
        }

        let kernels = PipelineKernels.shared
        negativeKernel = kernels.negative
        gradingKernel = kernels.grading
        monochromeKernel = kernels.monochrome
        toningKernel = kernels.toning
        whiteBalanceKernel = kernels.whiteBalance
        localToneKernel = kernels.localTone
        skinProtectionKernel = kernels.skinProtection
        filmEdgeKernel = kernels.filmEdge
    }

    func thumbnail(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat = 240
    ) throws -> CGImage {
        try thumbnailFrame(
            for: asset,
            colorLook: colorLook,
            flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference,
            maxDimension: maxDimension
        ).image
    }

    func thumbnailFrame(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat = 240
    ) throws -> RenderedThumbnail {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension,
            forPreview: true
        )
        try Task.checkCancellation()
        let rendered = try process(
            source,
            asset: asset,
            maxDimension: maxDimension,
            colorLook: colorLook,
            rollDensityReference: rollDensityReference
        )
        let image = try finishedCGImage(rendered.image, asset: asset, maxDimension: maxDimension)
        try finishPreview(rendered)
        return RenderedThumbnail(
            image: image,
            analysis: rendered.analysis,
            missingStep: rendered.missingStep
        )
    }

    /// Another development of a photo that is already open. Only the first one
    /// decodes the file.
    func variant(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        sourceDimension: CGFloat,
        maxDimension: CGFloat
    ) throws -> CGImage {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try variantSource(for: asset, flatFieldProfile: flatFieldProfile, dimension: sourceDimension)
        try Task.checkCancellation()
        let rendered = try process(
            source, asset: asset, maxDimension: maxDimension, colorLook: colorLook,
            rollDensityReference: rollDensityReference
        )
        return try finishedCGImage(rendered.image, asset: asset, maxDimension: maxDimension)
    }

    func releaseVariants() { variantSource = nil }

    private func variantSource(
        for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, dimension: CGFloat
    ) throws -> PreparedSource {
        guard let identity = PreviewSourceIdentity(asset) else { throw ImagePipelineError.unsupportedImage(asset.url) }
        // A tight crop needs more of the scan, like the preview does.
        let tags = metadata(for: asset.url).oriented(for: asset)
        let shown = StudioGeometry.detailPixelSize(metadata: tags, asset: asset)
        // The decoder has already made a RAW as small as it is needed.
        let needed = StudioGeometry.isRAW(asset.url) ? 1 : min(1, dimension / max(1, shown.width, shown.height))
        let key = VariantKey(
            source: identity, crop: asset.sourceCrop, flatFieldRevision: flatFieldProfile?.effectiveRenderRevision,
            hasFlatField: flatFieldProfile?.isEnabled == true, scale: needed, dimension: dimension
        )
        if let variantSource, variantSource.key == key { return variantSource.prepared }
        variantSource = nil
        var prepared = try preparedSource(
            for: asset, flatFieldProfile: flatFieldProfile, maxDimension: dimension, forPreview: true, previewSource: identity
        )
        let extent = prepared.image.extent
        let scale = min(needed, 4_096 / max(1, extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded())), height = max(1, Int((extent.height * scale).rounded()))
        guard let raster = context.createCGImage(
            Self.resampled(prepared.image, width: width, height: height),
            from: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAh,
            colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, deferred: false
        ) else { throw ImagePipelineError.renderFailed }
        prepared.image = CIImage(cgImage: raster)
        // Everything is measured and repaired on these pixels.
        prepared.request = nil
        prepared.healKey = nil
        try Task.checkCancellation()
        variantSource = (key, prepared)
        return prepared
    }

    func preview(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat = 1_800,
        forceAnalysis: Bool = false
    ) throws -> RenderedFrame {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let sourceIdentity = PreviewSourceIdentity(asset)
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension,
            forPreview: true,
            previewSource: sourceIdentity,
            rawDecodeRevision: forceAnalysis ? .extendedHighlights : nil
        )
        try Task.checkCancellation()
        let rendered = try process(
            source,
            asset: asset,
            maxDimension: maxDimension,
            colorLook: colorLook,
            forceAnalysis: forceAnalysis,
            rollDensityReference: rollDensityReference
        )
        let image = try makeCGImage(rendered.image, maxDimension: maxDimension)
        try Task.checkCancellation()
        // Build follow-up products from the materialized preview instead of
        // evaluating the full RAW + local-adjustment graph a second time.
        let materialized = CIImage(cgImage: image)
        let thumbnail = try makeCGImage(materialized, maxDimension: 240)
        var histogram = histogram(from: materialized)
        histogram.clipping = image.clippingSummary()
        try finishPreview(rendered)
        return RenderedFrame(
            image: image,
            thumbnail: thumbnail,
            histogram: histogram,
            filmBase: rendered.analysis?.filmBase ?? .fallback,
            analysis: rendered.analysis,
            sourceIdentity: sourceIdentity,
            missingStep: rendered.missingStep,
            crop: rendered.crop
        )
    }

    /// A higher-resolution render of the current preview for zoomed
    /// inspection. It reuses the stored film analysis (never re-analyses)
    /// and skips the thumbnail and histogram the regular preview produces.
    func detailPreview(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat,
        allowFallback: Bool = true
    ) throws -> CGImage {
        try detailRegion(
            for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, maxDimension: maxDimension,
            rect: nil, allowFallback: allowFallback
        ).image
    }

    /// Keep the entire development graph in frame coordinates. Only the final
    /// draw is regional, so masks, geometry and repair sources can cross its edges.
    func detailRegion(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat,
        rect: CGRect?,
        allowFallback: Bool = false
    ) throws -> RenderedDetailRegion {
        defer { context.clearCaches() }
        #if JNL_PERF_BENCHMARK
        let events = rect == nil ? nil : Self.regionEvents
        defer {
            events?.yield(.finished(cancelled: Task.isCancelled))
            events?.finish()
        }
        #endif
        // Drop the decoder graph before clearing the context, even on cancellation.
        return try autoreleasepool {
            try renderDetailRegion(
                for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                rollDensityReference: rollDensityReference, maxDimension: maxDimension,
                rect: rect, allowFallback: allowFallback
            )
        }
    }

    private func renderDetailRegion(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        rect: CGRect?,
        allowFallback: Bool
    ) throws -> RenderedDetailRegion {
        try Task.checkCancellation()
        guard let sourceIdentity = PreviewSourceIdentity(asset) else { throw ImagePipelineError.renderFailed }
        #if JNL_PERF_BENCHMARK
        if rect != nil { Self.regionEvents?.yield(.started) }
        #endif
        // RAW scaling happens before the aperture, geometry and picture crop.
        // A native-size request for the finished crop still needs the full RAW.
        var decodeDimension = maxDimension
        if StudioGeometry.isRAW(asset.url) {
            let tags = metadata(for: asset.url).oriented(for: asset)
            let size = Self.detailPixelSize(metadata: tags, asset: asset)
            let input = CGFloat(max(tags.orientedPixelWidth, tags.orientedPixelHeight))
            decodeDimension = max(maxDimension, input * min(1, maxDimension / max(1, size.width, size.height)))
        }
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: decodeDimension,
            forPreview: true,
            previewSource: sourceIdentity
        )
        try Task.checkCancellation()
        let rendered = try process(
            source,
            asset: asset,
            maxDimension: maxDimension,
            colorLook: colorLook,
            rollDensityReference: rollDensityReference
        )
        if !allowFallback, let step = rendered.missingStep { throw ImagePipelineError.missingRenderStep(step) }
        let target = rect.map {
            RenderedDetailRegion.limitedLongEdge(maxDimension, size: rendered.image.extent.size, rect: $0)
        } ?? maxDimension
        // A hidden film edge leaves a nonzero origin. Scaling it would round
        // out a different extra column or row at each zoom level.
        let extent = rendered.image.extent
        let aligned = rendered.image.transformed(by: CGAffineTransform(
            translationX: -extent.minX, y: -extent.minY
        ))
        let output = scaledForPreview(aligned, maxDimension: target)
        // createCGImage draws the integral enclosing extent. Round in that
        // same raster first, then flip from display rows to Core Image rows.
        let bounds = output.extent.integral
        var draw = bounds
        if let rect {
            let pixels = rect.applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height))
                .integral.intersection(CGRect(origin: .zero, size: bounds.size))
            guard !pixels.isEmpty, pixels.width * pixels.height <= RenderedDetailRegion.pixelBudget
            else { throw ImagePipelineError.renderFailed }
            draw = CGRect(x: bounds.minX + pixels.minX, y: bounds.maxY - pixels.maxY,
                          width: pixels.width, height: pixels.height)
        } else if bounds.width * bounds.height > RenderedDetailRegion.fullPixelBudget {
            throw ImagePipelineError.renderFailed
        }
        let image: CGImage
        if !StudioGeometry.isRAW(asset.url), max(bounds.width, bounds.height) > RenderedDetailRegion.baseLimit {
            image = try drawDetailTiles(output, bounds: bounds, draw: draw)
        } else {
            image = try drawPreview(output, from: rect == nil ? output.extent : draw)
        }
        // Decoding can be lazy. Never certify pixels or cache repairs if the
        // path changed between opening the source and drawing the last tile.
        guard let drawnSource = PreviewSourceIdentity(asset) else { throw ImagePipelineError.renderFailed }
        let stable = drawnSource == sourceIdentity
        if stable { try finishPreview(rendered) }
        let coverage = CGRect(
            x: (draw.minX - bounds.minX) / bounds.width, y: (bounds.maxY - draw.maxY) / bounds.height,
            width: draw.width / bounds.width, height: draw.height / bounds.height
        )
        return RenderedDetailRegion(image: image, rect: coverage, fullSize: bounds.size,
                                    targetLongEdge: target, sourceIdentity: stable ? sourceIdentity : nil)
    }

    /// GPU resampling of high-contrast scans depends on the draw origin.
    /// Anchor draws to the same grid for every viewport and the full-size
    /// reference. Only intersecting tiles are evaluated, one at a time.
    private func drawDetailTiles(_ output: CIImage, bounds: CGRect, draw: CGRect) throws -> CGImage {
        let side = 1_024
        let rowBytes = Int(draw.width) * 4
        let length = rowBytes * Int(draw.height)
        guard let data = CFDataCreateMutable(nil, length) else { throw ImagePipelineError.renderFailed }
        CFDataSetLength(data, length)
        guard let destination = CFDataGetMutableBytePtr(data) else { throw ImagePipelineError.renderFailed }
        let firstX = Int(draw.minX - bounds.minX) / side * side + Int(bounds.minX)
        let firstY = Int(draw.minY - bounds.minY) / side * side + Int(bounds.minY)
        var format = CGBitmapInfo()
        for y in stride(from: firstY, to: Int(draw.maxY), by: side) {
            for x in stride(from: firstX, to: Int(draw.maxX), by: side) {
                let tile = CGRect(x: x, y: y, width: side, height: side).intersection(bounds)
                let part = tile.intersection(draw)
                let image = try autoreleasepool { try drawPreview(output, from: tile) }
                guard image.width == Int(tile.width), image.height == Int(tile.height),
                      image.bitsPerPixel == 32, let bytes = image.dataProvider?.data,
                      CFDataGetLength(bytes) >= image.bytesPerRow * image.height,
                      let source = CFDataGetBytePtr(bytes) else { throw ImagePipelineError.renderFailed }
                defer { withExtendedLifetime(bytes) {} }
                format = image.bitmapInfo
                let src = source + Int(tile.maxY - part.maxY) * image.bytesPerRow + Int(part.minX - tile.minX) * 4
                let dst = destination + Int(draw.maxY - part.maxY) * rowBytes + Int(part.minX - draw.minX) * 4
                for row in 0..<Int(part.height) {
                    memcpy(dst + row * rowBytes, src + row * image.bytesPerRow, Int(part.width) * 4)
                }
            }
        }
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(
                width: Int(draw.width), height: Int(draw.height), bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: rowBytes, space: displayColorSpace, bitmapInfo: format,
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { throw ImagePipelineError.renderFailed }
        return image
    }

    /// Analyses a converted frame without rendering it, so anchors that other
    /// frames rely on (the automatic roll film base) do not depend on which
    /// photos were browsed. Uses the thumbnail resolution, like batch
    /// conversion, so analyses from either path agree.
    func densityAnalysis(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile? = nil,
        maxDimension: CGFloat = 240,
        rawDecodeRevision: RawDecodeRevision? = nil
    ) throws -> FilmAnalysis {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension,
            rawDecodeRevision: rawDecodeRevision
                ?? asset.filmAnalysis?.effectiveRawDecodeRevision
                ?? .extendedHighlights
        )
        try Task.checkCancellation()
        return try analyzeNegative(
            { try measurementSource(for: source) },
            for: asset,
            sourceFlatFieldRevision: source.flatFieldRevision,
            rawDecodeRevision: source.rawDecodeRevision,
            scanSession: metadata(for: asset.url).densityScanSession
        )
    }

    /// Samples the converted positive before global/local corrections. The
    /// returned deterministic gains are persisted in the photo rather than
    /// recomputed during every render.
    func sampleNeutralWhiteBalance(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        sampleRadius: Double = 0.012,
        maxDimension: CGFloat = 1_800
    ) throws -> NeutralWhiteBalance {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        guard asset.isDeveloped else { throw ImagePipelineError.whiteBalanceRequiresConversion }
        var asset = asset
        asset.adjustments = asset.adjustments.rendered
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        try Task.checkCancellation()
        // The same analysis and the same dust repairs as the render.
        // A slide is sampled as it was scanned.
        let analysis = asset.isConverted ? try resolvedAnalysis(
            for: asset,
            source: { try measurementSource(for: source) },
            sourceFlatFieldRevision: source.flatFieldRevision,
            rawDecodeRevision: source.rawDecodeRevision,
            rollDensityReference: rollDensityReference
        ) : nil

        let framing = source.image.framing(of: asset, analysis)
        let scanPoint = point.clamped()
        let samplePoint = framing.canvas?.point(forScanPoint: scanPoint) ?? scanPoint
        let aperture = framing.aperture.clamped()
        guard samplePoint.x >= aperture.x, samplePoint.x <= aperture.maxX,
              samplePoint.y >= aperture.y, samplePoint.y <= aperture.maxY else {
            throw ImagePipelineError.whiteBalanceSampleOutsideAperture
        }

        var developed = levelled(
            try healed(source.image, spots: asset.adjustments.resolvedHealSpots, input: source.healInput), framing.canvas)
        if let analysis {
            developed = developNegative(
                developed,
                analysis: analysis.onCanvas(aperture),
                aperture: aperture,
                adjustments: asset.adjustments,
                sourceFlatFieldRevision: source.flatFieldRevision,
                rollDensityReference: rollDensityReference
            )
        }
        let extent = developed.extent
        let radius = min(0.08, max(0.002, sampleRadius.isFinite ? sampleRadius : 0.012))
        let apertureRect = CGRect(
            x: extent.minX + extent.width * aperture.x,
            y: extent.minY + extent.height * aperture.y,
            width: extent.width * aperture.width,
            height: extent.height * aperture.height
        )
        // `sampleRadius` is relative to the shorter source edge so the picker
        // always covers a square pixel patch, including portrait and panorama
        // scans. The persisted point remains in normalized source space.
        let radiusPixels = min(extent.width, extent.height) * radius
        let sampleCenter = CGPoint(
            x: extent.minX + extent.width * samplePoint.x,
            y: extent.minY + extent.height * samplePoint.y
        )
        let sampleRect = CGRect(
            x: sampleCenter.x - radiusPixels,
            y: sampleCenter.y - radiusPixels,
            width: radiusPixels * 2,
            height: radiusPixels * 2
        ).intersection(apertureRect).intersection(extent)
        guard sampleRect.width >= 1, sampleRect.height >= 1 else {
            throw ImagePipelineError.invalidWhiteBalanceSample
        }

        let average = developed.applyingFilter(
            "CIAreaAverage",
            parameters: [kCIInputExtentKey: CIVector(cgRect: sampleRect)]
        )
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            average,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: average.extent,
            format: .RGBA8,
            colorSpace: samplingColorSpace
        )
        try Task.checkCancellation()
        let sampledColor = RGBValue(
            red: Double(pixel[0]) / 255,
            green: Double(pixel[1]) / 255,
            blue: Double(pixel[2]) / 255
        )
        guard let correction = NeutralWhiteBalanceSampler.correction(
            at: scanPoint,
            sampledColor: sampledColor,
            sampleRadius: radius,
            sourceFlatFieldRevision: source.flatFieldRevision
        ) else {
            throw ImagePipelineError.invalidWhiteBalanceSample
        }
        return correction
    }

    /// Samples the untouched source in Float32 linear sRGB. Unlike neutral
    /// white balance, density references may intentionally live on the film
    /// border or leader outside the detected image aperture.
    func sampleDensityReference(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile? = nil,
        sampleRadius: Double = 0.012,
        maxDimension: CGFloat = 2_400
    ) throws -> DensityReference {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        let extent = source.image.extent
        let samplePoint = point.clamped()
        let radius = min(0.08, max(0.002, sampleRadius.isFinite ? sampleRadius : 0.012))
        let radiusPixels = min(extent.width, extent.height) * radius
        let center = CGPoint(
            x: extent.minX + extent.width * samplePoint.x,
            y: extent.minY + extent.height * samplePoint.y
        )
        let sampleRect = CGRect(
            x: center.x - radiusPixels,
            y: center.y - radiusPixels,
            width: radiusPixels * 2,
            height: radiusPixels * 2
        ).intersection(extent)
        guard sampleRect.width >= 1, sampleRect.height >= 1 else {
            throw ImagePipelineError.invalidDensityReferenceSample
        }

        guard let linear = try trimmedLinearMean(of: source.image, in: sampleRect) else {
            throw ImagePipelineError.invalidDensityReferenceSample
        }
        return DensityReference(
            linearRGB: linear,
            point: samplePoint,
            sourceAssetID: asset.id,
            sourceFlatFieldRevision: source.flatFieldRevision
        )
    }

    /// Linear scan averages at a grid of patch centers (ColorChecker
    /// calibration). Each sample square follows the patch spacing, so it
    /// stays inside its patch whatever the chart's size or rotation.
    func sampleLinearPatches(
        for asset: FilmAsset,
        at centers: [NormalizedPoint],
        matching analysisSource: PreviewSourceIdentity,
        flatFieldProfile: FlatFieldProfile? = nil,
        spacingFraction: Double = 0.22,
        maxDimension: CGFloat = 2_400
    ) throws -> (samples: [RGBValue], flatFieldRevision: UUID?) {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        guard centers.count >= 2 else { throw ImagePipelineError.colorCheckerSampleInvalid }
        guard PreviewSourceIdentity(asset) == analysisSource else { throw ImagePipelineError.colorCheckerPreviewChanged }
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        let extent = source.image.extent
        let points = centers.map {
            CGPoint(x: extent.minX + extent.width * $0.x, y: extent.minY + extent.height * $0.y)
        }
        // Each square follows the distance to its own nearest neighbour:
        // on a chart seen at an angle the far patches are smaller, and a
        // square sized for the typical patch would reach into the next one.
        let spacings = points.indices.map { index in
            points.indices
                .filter { $0 != index }
                .map { hypot(points[$0].x - points[index].x, points[$0].y - points[index].y) }
                .min() ?? 0
        }
        var samples: [RGBValue] = []
        samples.reserveCapacity(points.count)
        for (point, spacing) in zip(points, spacings) {
            try Task.checkCancellation()
            let half = max(1.5, spacing * spacingFraction)
            let rect = CGRect(x: point.x - half, y: point.y - half, width: half * 2, height: half * 2)
            guard extent.contains(rect),
                  let linear = try trimmedLinearMean(of: source.image, in: rect) else {
                throw ImagePipelineError.colorCheckerSampleInvalid
            }
            samples.append(linear)
        }
        guard PreviewSourceIdentity(asset) == analysisSource else { throw ImagePipelineError.colorCheckerPreviewChanged }
        return (samples, source.flatFieldRevision)
    }

    /// The scan as the density analysis sees it, for reading single spots.
    func scanMap(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, longEdge: Int) throws -> ScanMap {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let image = try preparedSource(for: asset, flatFieldProfile: flatFieldProfile, maxDimension: 2_400).image
        let extent = image.extent
        let scale = min(1, CGFloat(longEdge) / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let small = image.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height))
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(
            small, toBitmap: &pixels, rowBytes: width * MemoryLayout<Float>.size * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: analysisColorSpace
        )
        try Task.checkCancellation()
        let clippingMode: ScanClippingMode = StudioGeometry.isRAW(asset.url) ? .unavailable : .display
        guard let map = ScanMap(width: width, height: height, rgba: pixels, clippingMode: clippingMode) else { throw ImagePipelineError.renderFailed }
        return map
    }

    /// Full linear readback. Fail a bad tile instead of reusing the last
    /// successful bitmap. The decoder handles scanner EXIF and RAW sensor axes.
    func lightPlane(for asset: FilmAsset, channel: Int, flatFieldProfile: FlatFieldProfile?, in file: URL) throws -> SameViewPlane {
        guard asset.sourceCrop == nil, let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw SameViewProblem.partial
        }
        defer { context.clearCaches() }
        let image = try preparedSource(for: asset, flatFieldProfile: flatFieldProfile, maxDimension: nil,
                                       rawDecodeRevision: .extendedHighlights).image
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        let writer = try LightPlaneWriter(width: width, height: height, channel: channel, file: file)
        for top in stride(from: 0, to: height, by: 128) {
            try Task.checkCancellation()
            let count = min(128, height - top)
            let region = CGRect(x: extent.minX, y: extent.maxY - CGFloat(top + count), width: extent.width, height: CGFloat(count))
            var pixels = [Float](repeating: 0, count: width * count * 4)
            try autoreleasepool {
                try pixels.withUnsafeMutableBytes { bytes in
                    let target = CIRenderDestination(bitmapData: bytes.baseAddress!, width: width, height: count,
                                                     bytesPerRow: width * 16, format: .RGBAf)
                    target.colorSpace = space
                    target.isFlipped = true
                    let task = try context.startTask(toRender: image, from: region, to: target, at: .zero)
                    _ = try task.waitUntilCompleted()
                }
            }
            try pixels.withUnsafeBufferPointer { try writer.append($0) }
        }
        return try writer.finish()
    }

    /// The untouched scan at full size, in strips.
    func stitchShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) throws -> StitchShot {
        defer { context.clearCaches() }
        let image = try preparedSource(for: asset, flatFieldProfile: flatFieldProfile, maxDimension: nil).image
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height), rows = 512
        let writer = try StitchShotWriter(width: width, height: height, file: file)
        var pixels = [Float](repeating: 0, count: width * rows * 4)
        for top in stride(from: 0, to: height, by: rows) {
            try Task.checkCancellation()
            let count = min(rows, height - top)
            autoreleasepool {
                context.render(
                    image, toBitmap: &pixels, rowBytes: width * MemoryLayout<Float>.size * 4,
                    bounds: CGRect(x: extent.minX, y: extent.maxY - CGFloat(top + count), width: extent.width, height: CGFloat(count)),
                    format: .RGBAf, colorSpace: analysisColorSpace
                )
            }
            try pixels.withUnsafeBufferPointer { try writer.append(UnsafeBufferPointer(rebasing: $0[..<(width * count * 4)])) }
        }
        return try writer.finish()
    }

    /// Full float32 scene-linear RGB for an exposure bracket. The readback is
    /// kept separate from `stitchShot` because the latter intentionally stores
    /// a compact square-root cache for panorama work.
    func exposureBracketShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) throws -> ExposureBracketShot {
        guard asset.sourceCrop == nil, let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw ExposureBracketProblem.partial
        }
        defer { context.clearCaches() }
        let image = try preparedSource(for: asset, flatFieldProfile: flatFieldProfile, maxDimension: nil,
                                       rawDecodeRevision: .extendedHighlights).image
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height), rows = 128
        let writer = try ExposureBracketShotWriter(width: width, height: height, file: file)
        for top in stride(from: 0, to: height, by: rows) {
            try Task.checkCancellation()
            let count = min(rows, height - top)
            var pixels = [Float](repeating: 0, count: width * count * 4)
            try autoreleasepool {
                try pixels.withUnsafeMutableBytes { bytes in
                    let target = CIRenderDestination(bitmapData: bytes.baseAddress!, width: width, height: count,
                                                     bytesPerRow: width * 16, format: .RGBAf)
                    target.colorSpace = space
                    target.isFlipped = true
                    let region = CGRect(x: extent.minX, y: extent.maxY - CGFloat(top + count), width: extent.width, height: CGFloat(count))
                    let task = try context.startTask(toRender: image, from: region, to: target, at: .zero)
                    _ = try task.waitUntilCompleted()
                }
            }
            try pixels.withUnsafeBufferPointer { try writer.append($0) }
        }
        return try writer.finish()
    }

    /// A 10%-trimmed patch statistic rejects small dust spots, scratches and
    /// illuminated sprocket pixels that would bias CIAreaAverage.
    private func trimmedLinearMean(of image: CIImage, in rect: CGRect) throws -> RGBValue? {
        let integralRect = rect.integral.intersection(image.extent)
        guard integralRect.width >= 1, integralRect.height >= 1 else { return nil }
        let pixelWidth = max(1, Int(integralRect.width))
        let pixelHeight = max(1, Int(integralRect.height))
        var pixels = [Float](repeating: 0, count: pixelWidth * pixelHeight * 4)
        context.render(
            image,
            toBitmap: &pixels,
            rowBytes: pixelWidth * MemoryLayout<Float>.size * 4,
            bounds: integralRect,
            format: .RGBAf,
            colorSpace: analysisColorSpace
        )
        try Task.checkCancellation()
        var channels = Array(repeating: [Float](), count: 3)
        channels.indices.forEach { channels[$0].reserveCapacity(pixelWidth * pixelHeight) }
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let red = pixels[offset]
            let green = pixels[offset + 1]
            let blue = pixels[offset + 2]
            guard red.isFinite, green.isFinite, blue.isFinite,
                  red >= 0, green >= 0, blue >= 0 else { continue }
            channels[0].append(red)
            channels[1].append(green)
            channels[2].append(blue)
        }
        guard let red = Self.trimmedMean(channels[0]),
              let green = Self.trimmedMean(channels[1]),
              let blue = Self.trimmedMean(channels[2]) else { return nil }
        let linear = RGBValue(red: red, green: green, blue: blue)
        guard linear.red.isFinite, linear.green.isFinite, linear.blue.isFinite,
              min(linear.red, linear.green, linear.blue) > DensityDevelopmentProfile.minimumSignal,
              max(linear.red, linear.green, linear.blue) < 8 else { return nil }
        return linear
    }

    /// Builds a compact low-frequency profile from a blank light-source frame.
    /// The original file is never retained or copied into the library.
    func makeFlatFieldProfile(from url: URL) throws -> FlatFieldProfile {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let metadata = metadata(for: url)
        let decoded = try sourceImage(
            at: url,
            rawSourceOrientation: .sensor,
            maxDimension: 1_024,
            disableAutomaticLensCorrection: true
        )
        if let flag = decoded.rawOrientationFlag, metadata.flatFieldCaptureSignature.sourceOrientation != flag {
            throw ImagePipelineError.incompatibleFlatFieldReference
        }
        let source = decoded.image
        let extent = source.extent.integral
        let longest = max(extent.width, extent.height)
        let scale = min(1, 768 / max(longest, 1))
        let width = max(32, Int((extent.width * scale).rounded()))
        let height = max(24, Int((extent.height * scale).rounded()))
        let normalized = source.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let scaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(width) / max(extent.width, 1),
                y: CGFloat(height) / max(extent.height, 1)
            )
        )
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: width * MemoryLayout<Float>.size * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBAf,
            colorSpace: analysisColorSpace
        )
        try Task.checkCancellation()
        return try FlatFieldCalibrator.build(
            linearRGBA: pixels,
            width: width,
            height: height,
            sourceFilename: url.lastPathComponent,
            // Persist the full native raster after EXIF orientation, never the
            // 768 px analysis buffer. This distinguishes same-aspect sensor
            // crop modes that cannot share one physical shading map.
            sourcePixelWidth: decoded.nativePixelWidth,
            sourcePixelHeight: decoded.nativePixelHeight,
            decodeClass: decoded.decodeClass,
            rawSourceOrientation: decoded.rawSourceOrientation,
            captureSignature: metadata.flatFieldCaptureSignature,
            // `render(toBitmap:)` writes the top row first.
            rowOrder: .topToBottom
        )
    }

    /// Fully decodes, applies and materializes a candidate profile against one
    /// source. Metadata-only compatibility is insufficient because a missing
    /// Core Image kernel or decoder/runtime failure otherwise appears only
    /// after the profile has already been persisted.
    func validateFlatFieldProfile(
        _ profile: FlatFieldProfile,
        for sourceURL: URL,
        materializationDimension: CGFloat = 96
    ) throws {
        try validateFlatFieldProfile(
            profile,
            for: [FlatFieldSource(FilmAsset(url: sourceURL))],
            materializationDimension: materializationDimension
        )
    }

    /// Materializes every distinct linked original before an atomic roll-level
    /// commit. Callers may pass a representative one-element list when that is
    /// the desired validation scope; the import path deliberately passes all.
    func validateFlatFieldProfile(
        _ profile: FlatFieldProfile,
        for sources: Set<FlatFieldSource>,
        materializationDimension: CGFloat = 96
    ) throws {
        defer { context.clearCaches() }
        guard profile.isEnabled, profile.isValid else {
            throw ImagePipelineError.invalidFlatFieldProfile
        }
        guard !sources.isEmpty else {
            throw ImagePipelineError.incompatibleFlatFieldReference
        }
        let materializationDimension = min(256, max(32, materializationDimension))

        for source in sources.sorted(by: { $0.url.path < $1.url.path }) {
            let sourceURL = source.url
            try Task.checkCancellation()
            let metadata = metadata(for: sourceURL)
            let decoded = try sourceImage(
                at: sourceURL,
                rawSourceOrientation: source.rawSourceOrientation,
                maxDimension: max(256, materializationDimension),
                disableAutomaticLensCorrection: true
            )
            let corrected = try applyingFlatFieldIfCompatible(
                to: decoded,
                profile: profile,
                captureSignature: profile.captureSignature == nil
                    ? nil
                    : metadata.flatFieldCaptureSignature
            ).image
            _ = try makeCGImage(corrected, maxDimension: materializationDimension)
            try Task.checkCancellation()
            context.clearCaches()
        }
    }

    // Compare the camera's wall-clock time even if the library moves time zones.
    private static let exifTimestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    func metadata(for url: URL) -> ImageMetadata {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return ImageMetadata() }

        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        var width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        // Both RAW source models keep sensor axes. Photo orientation comes
        // after the virtual-frame crop in metadata(for: asset).
        if (5...8).contains(orientation), !StudioGeometry.isRAW(url) {
            swap(&width, &height)
        }
        let make = tiff?[kCGImagePropertyTIFFMake] as? String ?? ""
        let model = tiff?[kCGImagePropertyTIFFModel] as? String ?? ""
        let lens = exif?[kCGImagePropertyExifLensModel] as? String ?? "未知镜头"
        let cameraSerial = exif?[kCGImagePropertyExifBodySerialNumber] as? String
        let lensSerial = exif?[kCGImagePropertyExifLensSerialNumber] as? String
        let focalLength = (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
        let aperture = (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        let exposureTime = (exif?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue

        return ImageMetadata(
            pixelWidth: width,
            pixelHeight: height,
            camera: [make, model].filter { !$0.isEmpty }.joined(separator: " "),
            lens: lens,
            cameraSerial: cameraSerial,
            lensSerial: lensSerial,
            focalLengthMM: focalLength,
            apertureFNumber: aperture,
            exposureTimeSeconds: exposureTime,
            isoSpeed: iso,
            sourceOrientation: orientation,
            capturedAt: (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(Self.exifTimestamp.date),
            mayHaveInfraredChannel: !StudioGeometry.isRAW(url)
                && (properties[kCGImagePropertyHasAlpha] as? Bool) == true
        )
    }

    func measureFilmEdgeSource(
        for asset: FilmAsset, aperture: NormalizedRect, format: FilmEdgeFormat,
        progress: @Sendable (Double) -> Void = { _ in }
    ) throws -> FilmEdgeDetector.SourceMeasurement {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        // A nil limit is deliberate.  Edge snapshots are never made from a
        // preview raster, and the detector itself rejects anything below the
        // requested long edge.
        let prepared = try preparedSource(
            for: asset, flatFieldProfile: nil, maxDimension: nil, forPreview: false,
            rawDecodeRevision: asset.filmAnalysis?.effectiveRawDecodeRevision ?? .extendedHighlights
        )
        let extent = prepared.image.extent.integral
        try Task.checkCancellation()
        let width = max(1, Int(extent.width)), height = max(1, Int(extent.height))
        progress(0.25)
        var rgba = [Float](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        context.render(prepared.image, toBitmap: &rgba, rowBytes: width * 16, bounds: extent,
                       format: .RGBAf, colorSpace: space)
        try Task.checkCancellation()
        progress(0.6)
        return try FilmEdgeDetector.measureSource(
            rgba: rgba, width: width, height: height, aperture: aperture,
            assetID: asset.id, fingerprint: asset.filmEdgeFingerprint,
            isSlide: asset.isSlide == true, format: format
        )
    }

    func analyzeFilmStrip(
        for asset: FilmAsset,
        batchSources: [FilmAsset] = [],
        flatFieldProfile: FlatFieldProfile? = nil,
        previewMaxDimension: CGFloat = 1_600,
        analysisMaxDimension: Int = 1_000
    ) throws -> FilmStripAnalysisPreview {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        // Always inspect the linked original rather than an existing child crop.
        let sourceMetadata = metadata(for: asset.url)
        let decoded = try sourceImage(
            at: asset.url,
            rawSourceOrientation: asset.rawSourceOrientation,
            maxDimension: previewMaxDimension,
            disableAutomaticLensCorrection: flatFieldProfile?.isEnabled == true,
            rawDecodeRevision: asset.filmAnalysis?.effectiveRawDecodeRevision ?? .extendedHighlights
        )
        let source = try applyingFlatFieldIfCompatible(
            to: decoded,
            profile: flatFieldProfile,
            captureSignature: flatFieldProfile?.captureSignature == nil
                ? nil
                : sourceMetadata.flatFieldCaptureSignature
        ).image
        let preview = try makeCGImage(source, maxDimension: previewMaxDimension)
        try Task.checkCancellation()
        let extent = source.extent
        let longest = max(extent.width, extent.height)
        let shortest = min(extent.width, extent.height)
        // The analyzer needs at least 64 samples across the film. A strip
        // longer than about 15:1 shrinks below that at the usual size, so
        // keep 96 across it (within a bounded raster).
        let scale = min(
            8_192 / max(longest, 1),
            max(CGFloat(analysisMaxDimension) / max(longest, 1), 96 / max(shortest, 1))
        )
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let normalized = source.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let scaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(width) / max(extent.width, 1),
                y: CGFloat(height) / max(extent.height, 1)
            )
        )
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: analysisColorSpace
        )
        try Task.checkCancellation()
        let segmentation = FilmStripAnalyzer.analyze(
            rgba8: pixels,
            width: width,
            height: height,
            transferFunction: .linearSRGB,
            // `render(toBitmap:)` writes the top row first.
            rowOrder: .topToBottom
        )
        var coordinates = [UUID: FilmStripRAWCoordinates]()
        // Legacy assets have no saved flag. Match the decoder, including for
        // strips in the same batch that aren't shown in the editor.
        for strip in [asset] + batchSources where StudioGeometry.isRAW(strip.url) {
            try Task.checkCancellation()
            if strip.rawSourceOrientation == .sensor {
                coordinates[strip.id] = .sensor
                continue
            }
            let flag = strip.id == asset.id ? decoded.rawOrientationFlag : autoreleasepool {
                CIRAWFilter(imageURL: strip.url).map { Int($0.orientation.rawValue) }
            }
            guard let flag else { throw ImagePipelineError.unsupportedImage(strip.url) }
            coordinates[strip.id] = flag == 6 || flag == 8 ? .sensorRotated180 : .sensor
        }
        return FilmStripAnalysisPreview(image: preview, segmentation: segmentation, rawCoordinates: coordinates)
    }

    /// Returns false when the image was written but its XMP could not be
    /// added; the finished image is kept either way.
    @discardableResult
    func export(
        asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        to destination: URL,
        recipe: ExportRecipe = .standardJPEG,
        metadata: ExportMetadata? = nil
    ) throws -> Bool {
        defer { context.clearCaches() }
        let recipe = recipe.normalized.forOutput(asset.adjustments, isConverted: asset.isConverted, hasColorLook: colorLook != nil)
        let caption = recipe.captionLines(metadata)
        var metadata = recipe.embedded(metadata)
        if metadata?.originalTime != nil, metadata?.digitizedAt == nil {
            metadata?.digitizedAt = ExportMetadata.scanTime(self.metadata(for: asset.url).capturedAt)
        }
        let written = try autoreleasepool {
            try writeExport(
                asset: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                rollDensityReference: rollDensityReference, to: destination, recipe: recipe, metadata: metadata,
                caption: caption
            )
        }
        try Task.checkCancellation()
        guard recipe.format == .jpeg, let metadata else { return written }
        do {
            try autoreleasepool { try Self.embed(metadata, in: destination) }
            return true
        } catch {
            return false
        }
    }

    private func writeExport(
        asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        to destination: URL,
        recipe: ExportRecipe,
        metadata: ExportMetadata?,
        caption: [FrameCaptionLine]
    ) throws -> Bool {
        let rendered = try exportPicture(asset, colorLook, flatFieldProfile, rollDensityReference, recipe)
        if recipe.isLinearDNG {
            let scale = recipe.downscaleFactor(width: rendered.extent.width, height: rendered.extent.height)
            return try writeNegative(resizedForExport(rendered, scale: scale), to: destination, source: asset.url,
                                     recipe: recipe, metadata: metadata)
        }
        let output = try finishedExport(rendered, asset: asset, recipe: recipe, caption: caption)
        return try writePicture(output, to: destination, recipe: recipe, metadata: metadata)
    }

    private func exportPicture(_ asset: FilmAsset, _ colorLook: ColorLook?, _ flatFieldProfile: FlatFieldProfile?,
                               _ rollDensityReference: RollDensityReference?, _ recipe: ExportRecipe) throws -> CIImage {
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: nil
        )
        try Task.checkCancellation()
        let rendered = try process(
            source,
            asset: asset,
            // A gallery margin leaves less of the file for the picture.
            maxDimension: (recipe.maxLongEdge ?? recipe.printSize?.longEdge).map { CGFloat(recipe.frame == nil ? $0 : $0 / 2) },
            colorLook: colorLook,
            rollDensityReference: rollDensityReference,
            flatMaster: recipe.isFlatMaster, linearDNG: recipe.isLinearDNG
        )
        if let step = rendered.missingStep { throw ImagePipelineError.missingRenderStep(step) }
        return rendered.image
    }

    /// Use the same native decode, finish and output profile as a single
    /// photo. Materialize just this frame and release its graph before the next.
    func sequenceFrame(_ input: SequenceInput, recipe: ExportRecipe) throws -> SequencePixels {
        defer { context.clearCaches() }
        return try autoreleasepool {
            let picture = try exportPicture(input.asset, input.look, input.flat, input.reference, recipe)
            let output = try finishedExport(picture, asset: input.asset, recipe: recipe, caption: [])
            let w = Int(output.extent.width), h = Int(output.extent.height)
            guard FrameSequenceSettings.accepts(width: w, height: h, budget: FrameSequenceSettings.outputPixels) else {
                throw PrintFileError.tooLarge
            }
            let row = w * (recipe.bitDepth.rawValue / 2)
            let space = outputColorSpace(for: recipe.colorSpace)
            let format: CIFormat = recipe.bitDepth == .sixteen ? .RGBA16 : .RGBA8
            guard let image = context.createCGImage(output, from: output.extent, format: format, colorSpace: space),
                  let data = image.dataProvider?.data, image.bitsPerPixel == recipe.bitDepth.rawValue * 4,
                  image.bytesPerRow >= row, CFDataGetLength(data) >= image.bytesPerRow * h else {
                throw ImagePipelineError.renderFailed
            }
            var bytes = Data(count: row * h)
            try bytes.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                let src = CFDataGetBytePtr(data)!
                for y in 0..<h {
                    if y % 64 == 0 { try Task.checkCancellation() }
                    dst.baseAddress!.advanced(by: row * y).copyMemory(from: src + image.bytesPerRow * y, byteCount: row)
                }
            }
            return try SequencePixels(width: w, height: h, depth: recipe.bitDepth, data: bytes)
        }
    }

    func writeSequence(_ pixels: SequencePixels, to file: URL, recipe: ExportRecipe) throws {
        guard FrameSequenceSettings.formats.contains(recipe.format) else { throw ImagePipelineError.renderFailed }
        defer { context.clearCaches() }
        let image = CIImage(bitmapData: pixels.data, bytesPerRow: pixels.width * (pixels.depth.rawValue / 2),
                            size: CGSize(width: pixels.width, height: pixels.height),
                            format: pixels.depth == .sixteen ? .RGBA16 : .RGBA8,
                            colorSpace: outputColorSpace(for: recipe.colorSpace))
        _ = try writePicture(image, to: file, recipe: recipe, metadata: nil)
    }

    private func writePicture(_ output: CIImage, to destination: URL, recipe: ExportRecipe,
                              metadata: ExportMetadata?) throws -> Bool {
        let gray = recipe.grayscale == true
        let colorSpace: CGColorSpace
        if recipe.isFlatMaster {
            // Draw into the working space. Attach the density profile below
            // without asking ColorSync to transform the channel values.
            colorSpace = analysisColorSpace
        } else if gray {
            guard let profile = CGColorSpace(iccData: ICCProfile.gray as CFData) else { throw ImagePipelineError.renderFailed }
            colorSpace = profile
        } else {
            colorSpace = outputColorSpace(for: recipe.colorSpace)
        }
        let size = output.extent.integral
        let resolution = recipe.pixelsPerInch(width: Int(size.width), height: Int(size.height))

        try Task.checkCancellation()
        switch recipe.format {
        case .jpeg:
            let qualityKey = CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality as String
            )
            // The encoder takes the resolution from the picture's own tags,
            // and only when both places agree.
            let tagged = resolution.map { value -> CIImage in
                var tags = output.properties
                var tiff = tags[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
                tiff[kCGImagePropertyTIFFXResolution as String] = value
                tiff[kCGImagePropertyTIFFYResolution as String] = value
                tiff[kCGImagePropertyTIFFResolutionUnit as String] = 2
                tags[kCGImagePropertyTIFFDictionary as String] = tiff
                tags[kCGImagePropertyDPIWidth as String] = value
                tags[kCGImagePropertyDPIHeight as String] = value
                return output.settingProperties(tags)
            }
            try context.writeJPEGRepresentation(
                of: tagged ?? output,
                to: destination,
                colorSpace: colorSpace,
                options: [qualityKey: recipe.jpegQuality]
            )
            return true
        case .avif:
            return try AVIFEncoder.write(output, context: context, to: destination, recipe: recipe,
                                         metadata: recipe.embedded(metadata), colorSpace: colorSpace)
        case .tiff:
            // Write straight to the file. The representation writer leaves a frame's
            // worth of freed malloc pages per job. Deferred drawing preserves its
            // tile origins (an eager draw can change resampled pixels).
            guard var image = context.createCGImage(
                output, from: output.extent,
                format: gray ? (recipe.bitDepth == .sixteen ? .L16 : .L8) : (recipe.bitDepth == .sixteen ? .RGBA16 : .RGBA8),
                colorSpace: colorSpace, deferred: true
            ) else { throw ImagePipelineError.renderFailed }
            // Include XMP in the same pass to avoid a second full-size TIFF on disk.
            // Same files as writeTIFFRepresentation: LZW for 8-bit, uncompressed 16-bit.
            // ImageIO's own default would leave 8-bit exports uncompressed.
            var tags: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFCompression: recipe.bitDepth == .sixteen ? 1 : 5
            ]]
            if let description = recipe.imageDescription {
                guard let profile = CGColorSpace(iccData: recipe.outputProfile as CFData),
                      let tagged = image.copy(colorSpace: profile) else { throw ImagePipelineError.renderFailed }
                image = tagged
                tags[kCGImagePropertyTIFFDictionary] = [
                    kCGImagePropertyTIFFCompression: 1,
                    kCGImagePropertyTIFFImageDescription: description
                ]
            }
            if let resolution {
                tags[kCGImagePropertyDPIWidth] = resolution
                tags[kCGImagePropertyDPIHeight] = resolution
            }
            let properties = tags as CFDictionary
            func write(_ xmp: CGImageMetadata?) throws -> Bool {
                guard let writer = CGImageDestinationCreateWithURL(
                    destination as CFURL, UTType.tiff.identifier as CFString, 1, nil
                ) else { throw ImagePipelineError.renderFailed }
                CGImageDestinationAddImageAndMetadata(writer, image, xmp, properties)
                return CGImageDestinationFinalize(writer)
            }
            if let metadata, let xmp = Self.xmpMetadata(for: metadata), try write(xmp) { return true }
            try Task.checkCancellation()
            guard try write(nil) else { throw ImagePipelineError.renderFailed }
            return metadata == nil
        }
    }

    /// Halve linear light before the unsigned conversion. The DNG baseline
    /// restores one stop, including clear film brighter than nominal white.
    private func writeNegative(_ image: CIImage, to file: URL, source: URL, recipe: ExportRecipe, metadata: ExportMetadata?) throws -> Bool {
        // Use float intermediates here so the 16-bit scan is not rounded
        // through a half-float display graph. Leave the preview context alone.
        let context = CIContext(options: [
            .workingColorSpace: analysisColorSpace,
            .workingFormat: CIFormat.RGBAf,
            .cacheIntermediates: false
        ])
        let output = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.5, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.5, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.5, w: 0)
        ])
        let bounds = output.extent.integral
        let width = Int(bounds.width), height = Int(bounds.height)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return try LinearDNG.write(to: file, source: source, recipe: recipe, metadata: metadata, version: version) { append in
            for first in stride(from: 0, to: height, by: 128) {
                try Task.checkCancellation()
                let count = min(128, height - first)
                let region = CGRect(x: bounds.minX, y: bounds.maxY - CGFloat(first + count),
                                    width: CGFloat(width), height: CGFloat(count))
                var data = Data(count: width * count * 8)
                try autoreleasepool {
                    try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                        let target = CIRenderDestination(bitmapData: bytes.baseAddress!, width: width, height: count,
                                                        bytesPerRow: width * 8, format: .RGBA16)
                        target.colorSpace = analysisColorSpace
                        target.isFlipped = true
                        target.isDithered = false
                        let task = try context.startTask(toRender: output, from: region, to: target, at: .zero)
                        _ = try task.waitUntilCompleted()
                    }
                }
                try append(first, width, count, data)
            }
        }
    }

    private nonisolated static func xmpMetadata(for metadata: ExportMetadata) -> CGImageMetadata? {
        guard let packet = CGImageMetadataCreateFromXMPData(Data(xmpPacket(for: metadata).utf8) as CFData) else { return nil }
        guard let original = metadata.originalTime else { return packet }
        guard let tags = CGImageMetadataCreateMutableCopy(packet) else { return nil }
        for (key, value) in [(kCGImagePropertyExifDateTimeOriginal, original), (kCGImagePropertyExifDateTimeDigitized, metadata.digitizedAt)] {
            if let value, !CGImageMetadataSetValueMatchingImageProperty(tags, kCGImagePropertyExifDictionary, key, value as CFString) {
                return nil
            }
        }
        return tags
    }

    nonisolated static func xmpPacket(for metadata: ExportMetadata) -> String {
        metadata.xmpPacket(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    /// Adds XMP to an encoded JPEG/TIFF without re-encoding pixels: the image
    /// data, bit depth and ICC profile are copied unchanged.
    nonisolated static func embed(_ metadata: ExportMetadata, in url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) else {
            throw ImagePipelineError.metadataWriteFailed
        }
        guard let xmp = xmpMetadata(for: metadata) else {
            throw ImagePipelineError.metadataWriteFailed
        }

        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".jnl-metadata-\(UUID().uuidString)-\(url.lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, type, 1, nil) else {
            throw ImagePipelineError.metadataWriteFailed
        }
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: xmp,
            kCGImageDestinationMergeMetadata: true
        ]
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? ImagePipelineError.metadataWriteFailed
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }

    /// The developed picture as the file shows it. Every limit counts for the
    /// finished file, with the film and the sheet around the picture.
    private func finishedExport(_ image: CIImage, asset: FilmAsset, recipe: ExportRecipe, caption: [FrameCaptionLine]) throws -> CIImage {
        let whole = filmEdgeMount(for: asset, around: image.extent)
        let full = whole.map { CGSize(width: $0.canvas.width, height: $0.canvas.height) } ?? image.extent.size
        let scale = recipe.downscaleFactor(width: full.width, height: full.height, captionLines: caption.count)
        var resized = try sharpened(resizedForExport(image, scale: scale), for: recipe.sharpening)
        if let whole {
            let size = resized.extent.integral.size
            resized = try mounted(resized, in: whole.scaled(by: scale, picture: .init(width: Int(size.width), height: Int(size.height))),
                                  tone: asset.adjustments.borderTone)
        }
        let limit = recipe.longEdgeLimit(width: full.width, height: full.height, captionLines: caption.count)
        return recipe.frame.map { onSheet(resized, frame: $0, caption: caption, longEdge: limit) } ?? resized
    }

    /// Full-quality render, then a Lanczos downsample to the recipe's long
    /// edge. Decoding stays at full resolution (no RAW draft mode) so small
    /// exports keep full demosaic quality.
    private func resizedForExport(_ image: CIImage, scale: Double) -> CIImage {
        let extent = image.extent
        guard scale < 1 else { return image }
        let normalized = image.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        // Clamp first: Lanczos samples beyond the edge, and transparent
        // pixels there would darken (JPEG) or fade (TIFF alpha) the border.
        let scaled = normalized.clampedToExtent().applyingFilter(
            "CILanczosScaleTransform",
            parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1]
        )
        let width = max(1, (extent.width * scale).rounded())
        let height = max(1, (extent.height * scale).rounded())
        return scaled.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// Output sharpening, as `Sharpener` does it on Windows.
    private func sharpened(_ image: CIImage, for settings: ExportSharpening?) throws -> CIImage {
        guard let settings else { return image }
        let kernels = PipelineKernels.shared
        let extent = image.extent
        guard let luma = kernels.outputLuma?.apply(extent: extent, arguments: [image]) else {
            throw ImagePipelineError.missingRenderStep("输出锐化")
        }
        let weights = CIVector(values: settings.weights.map { CGFloat($0) }, count: settings.weights.count)
        // Clamp first, so the picture's edge is not compared with nothing.
        let blurred = ["CIConvolution9Horizontal", "CIConvolution9Vertical"].reduce(luma.clampedToExtent()) {
            $0.applyingFilter($1, parameters: [kCIInputWeightsKey: weights, kCIInputBiasKey: 0])
        }
        guard let output = kernels.outputSharpen?.apply(extent: extent, arguments: [
            image, luma, blurred, settings.amount, ExportSharpening.grain, ExportSharpening.limit
        ]) else { throw ImagePipelineError.missingRenderStep("输出锐化") }
        return output
    }

    /// The picture on its gallery sheet. The layout is shared with Windows.
    private func onSheet(_ image: CIImage, frame: ExportFrame, caption: [FrameCaptionLine], longEdge: Int?) -> CIImage {
        let extent = image.extent.integral
        let sheet = FrameArtwork(picture: Int(extent.width), Int(extent.height), frame: frame, lines: caption,
                                 longEdge: longEdge, text: text)
        let layout = sheet.layout
        let paper = CIColor(red: sheet.paper.red, green: sheet.paper.green, blue: sheet.paper.blue,
                            colorSpace: samplingColorSpace) ?? .white
        let page = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
        // Core Image counts rows from the bottom.
        func placed(_ image: CIImage, _ x: Int, _ y: Int) -> CIImage {
            image.transformed(by: CGAffineTransform(
                translationX: CGFloat(x) - image.extent.minX,
                y: CGFloat(layout.height - y) - image.extent.maxY
            ))
        }
        let background = sheet.patches.reduce(CIImage(color: paper).cropped(to: page)) { page, patch in
            let text = CIImage(bitmapData: Data(patch.rgba), bytesPerRow: patch.width * 4,
                               size: CGSize(width: patch.width, height: patch.height), format: .RGBA8,
                               colorSpace: samplingColorSpace)
            return placed(text, patch.x, patch.y).composited(over: page)
        }
        return placed(image, layout.pictureX, layout.pictureY).composited(over: background).cropped(to: page)
    }

    private func outputColorSpace(for colorSpace: ExportColorSpace) -> CGColorSpace {
        let name: CFString
        switch colorSpace {
        case .sRGB: name = CGColorSpace.sRGB
        case .displayP3: name = CGColorSpace.displayP3
        case .adobeRGB1998: name = CGColorSpace.adobeRGB1998
        }
        return CGColorSpace(name: name) ?? displayColorSpace
    }

    /// A cold mapped scan can fault in one page at a time as earlier frames
    /// leave the file cache. Hint only for the current file, without a copy.
    private func adviseTIFFRead(_ url: URL) {
        guard url.isFileURL, ["tif", "tiff"].contains(url.pathExtension.lowercased()) else { return }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var volume = statfs()
        var file = stat()
        guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG, file.st_size > 0 else { return }
        // Bound speculative I/O for very large strips and tiled TIFFs.
        var hint = radvisory(ra_offset: 0, ra_count: Int32(min(file.st_size, 256 * 1_024 * 1_024)))
        _ = fcntl(fd, F_RDADVISE, &hint)
    }

    /// Keep the Core Image RAW decoder in extended linear mode. The extended
    /// highlight range preserves scanner negatives whose clear base is above
    /// 1.0 while gamut mapping still contains out-of-gamut fringes. This is
    /// package-visible so the diagnostics can inject a
    /// synthetic decoder and lock the contract without private photographs.
    static func configureRAWForLinearOutput(
        _ raw: CIRAWFilter, revision: RawDecodeRevision = .extendedHighlights
    ) {
        raw.boostAmount = 0
        raw.localToneMapAmount = 0
        raw.extendedDynamicRangeAmount = revision == .extendedHighlights ? 1 : 0
        raw.isGamutMappingEnabled = true
    }

    /// `frame` is the part of the source a virtual frame keeps. A RAW is
    /// decoded at a reduced size chosen for what will be shown, so a frame
    /// cut from a strip needs the strip decoded larger: sized for the whole
    /// strip, one of six frames had a sixth of the requested pixels.
    private func sourceImage(
        at url: URL,
        rawSourceOrientation: RAWSourceOrientation?,
        maxDimension: CGFloat?,
        disableAutomaticLensCorrection: Bool = false,
        frame: NormalizedRect? = nil,
        rawDecodeRevision: RawDecodeRevision = .extendedHighlights
    ) throws -> DecodedSource {
        if StudioGeometry.isRAW(url) {
            guard let raw = CIRAWFilter(imageURL: url) else {
                throw ImagePipelineError.unsupportedImage(url)
            }
            let cameraOrientation = rawSourceOrientation == .sensor ? raw.orientation : nil
            if cameraOrientation != nil { raw.orientation = .up }
            if let maxDimension {
                // Both source models keep sensor axes. Frame crops precede
                // the photo's quarter turns, including the camera default.
                let longest = max(
                    raw.nativeSize.width * CGFloat(frame?.width ?? 1),
                    raw.nativeSize.height * CGFloat(frame?.height ?? 1)
                )
                raw.scaleFactor = Float(min(1, maxDimension / max(longest, 1)))
                raw.isDraftModeEnabled = maxDimension <= 2_000
            } else {
                raw.scaleFactor = 1
                raw.isDraftModeEnabled = false
            }
            Self.configureRAWForLinearOutput(raw, revision: rawDecodeRevision)
            // A JNL flat-field map models the complete physical copy rig,
            // including lens falloff. Apple's RAW lens correction default
            // varies by image, so leaving it enabled would double-correct some
            // files and make one roll nondeterministic. Preserve the historic
            // decoder default when no JNL profile is active.
            if disableAutomaticLensCorrection, raw.isLensCorrectionSupported {
                raw.isLensCorrectionEnabled = false
            }
            guard let image = raw.outputImage else {
                throw ImagePipelineError.unsupportedImage(url)
            }
            let orientation = Int((cameraOrientation ?? raw.orientation).rawValue)
            var nativeWidth = max(1, Int(raw.nativeSize.width.rounded()))
            var nativeHeight = max(1, Int(raw.nativeSize.height.rounded()))
            // The flat-field compatibility key. It has always been swapped
            // for a turned RAW and saved profiles carry it that way, so it
            // stays, although the rendered frame below is not turned.
            if (5...8).contains(orientation) {
                swap(&nativeWidth, &nativeHeight)
            }
            // Preserve the double application for saved source coordinates.
            return DecodedSource(
                image: rawSourceOrientation == .sensor ? image : image.oriented(forExifOrientation: Int32(orientation)),
                decodeClass: .rawLinearWithLensCorrectionDisabledV1,
                rawSourceOrientation: rawSourceOrientation,
                rawOrientationFlag: orientation,
                nativePixelWidth: nativeWidth,
                nativePixelHeight: nativeHeight,
                hasLensCorrection: raw.isLensCorrectionSupported && raw.isLensCorrectionEnabled
            )
        }

        // Only a full-size decode of a whole file reads it front to back.
        // Thumbnails, previews, zoom regions and strip frames need far less.
        if maxDimension == nil, frame == nil { adviseTIFFRead(url) }
        guard let image = CIImage(
            contentsOf: url,
            options: [
                .applyOrientationProperty: true,
                .cacheImmediately: false
            ]
        ) else {
            throw ImagePipelineError.unsupportedImage(url)
        }
        // Scanner TIFFs often store an infrared dust channel in the fourth
        // sample. Core Image exposes that sample as alpha, so explicitly
        // unpremultiply RGB and then make photographic sources opaque. This
        // prevents IR data from darkening the visible scan.
        let unpremultiplied = image.applyingFilter("CIUnpremultiply")
        let opaqueBlack = CIImage(color: .black).cropped(to: image.extent)
        let prepared = unpremultiplied.applyingFilter(
            "CISourceOverCompositing",
            parameters: [kCIInputBackgroundImageKey: opaqueBlack]
        )
        let nativeExtent = prepared.extent.integral
        guard nativeExtent.width >= 1, nativeExtent.height >= 1 else {
            throw ImagePipelineError.unsupportedImage(url)
        }
        return DecodedSource(
            image: prepared,
            decodeClass: .renderedImageLinearV1,
            nativePixelWidth: max(1, Int(nativeExtent.width.rounded())),
            nativePixelHeight: max(1, Int(nativeExtent.height.rounded()))
        )
    }

    private static func trimmedMean(_ values: [Float], trimFraction: Double = 0.10) -> Double? {
        guard values.count >= 4 else { return nil }
        let sorted = values.sorted()
        let trim = min(sorted.count / 3, max(0, Int(Double(sorted.count) * trimFraction)))
        let range = trim..<(sorted.count - trim)
        guard !range.isEmpty else { return nil }
        let sum = range.reduce(0.0) { $0 + Double(sorted[$1]) }
        return sum / Double(range.count)
    }

    private func preparedSource(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile?,
        maxDimension: CGFloat?,
        forPreview: Bool = false,
        previewSource: PreviewSourceIdentity? = nil,
        rawDecodeRevision: RawDecodeRevision? = nil
    ) throws -> PreparedSource {
        let healKey = HealPreviewKey(asset: asset, dimension: maxDimension, source: previewSource)
        let sourceMetadata = flatFieldProfile?.isEnabled == true
            ? metadata(for: asset.url)
            : ImageMetadata()
        let frame = asset.sourceCrop?.clamped()
        let decoded = try sourceImage(
            at: asset.url,
            rawSourceOrientation: asset.rawSourceOrientation,
            maxDimension: maxDimension,
            disableAutomaticLensCorrection: flatFieldProfile?.isEnabled == true,
            frame: frame.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil },
            rawDecodeRevision: rawDecodeRevision
                ?? asset.filmAnalysis?.effectiveRawDecodeRevision
                ?? .extendedHighlights
        )
        let selectedRawDecodeRevision = rawDecodeRevision
            ?? asset.filmAnalysis?.effectiveRawDecodeRevision
            ?? .extendedHighlights
        var prepared = PreparedSource(image: decoded.image, rawDecodeRevision: selectedRawDecodeRevision)
        do {
            prepared = try applyingFlatFieldIfCompatible(
                to: decoded,
                profile: flatFieldProfile,
                captureSignature: flatFieldProfile?.captureSignature == nil
                    ? nil
                    : sourceMetadata.flatFieldCaptureSignature
            )
        } catch ImagePipelineError.flatFieldRendererUnavailable where forPreview {
            prepared = PreparedSource(image: decoded.image, flatFieldFailure: "平场校正（渲染器不可用）")
        } catch ImagePipelineError.flatFieldRenderFailed where forPreview {
            prepared = PreparedSource(image: decoded.image, flatFieldFailure: "平场校正（渲染失败）")
        }
        prepared.rawDecodeRevision = selectedRawDecodeRevision
        // A failed flat field has already changed the decoder's lens settings.
        if prepared.flatFieldFailure == nil {
            prepared.healKey = healKey
            prepared.healKey?.hasLensCorrection = decoded.hasLensCorrection
        }
        if StudioGeometry.isRAW(asset.url) {
            prepared.healInput = .raw(lensCorrection: decoded.hasLensCorrection, preview: maxDimension != nil)
        }
        prepared.request = SourceRequest(
            asset: asset, flatFieldProfile: flatFieldProfile, maxDimension: maxDimension,
            forPreview: forPreview, previewSource: previewSource
        )
        guard let frame, let cropRect = StudioGeometry.frameRect(frame, in: prepared.image.extent) else { return prepared }
        prepared.image = prepared.image
            .cropped(to: cropRect)
            .transformed(
                by: CGAffineTransform(
                    translationX: -cropRect.minX,
                    y: -cropRect.minY
                )
            )
        return prepared
    }

    private func applyingFlatFieldIfCompatible(
        to decoded: DecodedSource,
        profile: FlatFieldProfile?,
        captureSignature: FlatFieldCaptureSignature?
    ) throws -> PreparedSource {
        let source = decoded.image
        // An upside-down version 2 map (e.g. a queued export's snapshot) is
        // turned upright with the same derived revision the library uses.
        let profile = profile?.upgradedFromMirroredRows()
        guard let profile, profile.isEnabled else {
            return PreparedSource(image: source, flatFieldRevision: nil)
        }
        guard profile.isValid,
              let revision = profile.effectiveRenderRevision else {
            throw ImagePipelineError.invalidFlatFieldProfile
        }
        guard let flatFieldKernel = PipelineKernels.shared.flatField else {
            throw ImagePipelineError.flatFieldRendererUnavailable
        }
        let extent = source.extent
        var signature = captureSignature
        if profile.rawSourceOrientation == .sensor, decoded.rawSourceOrientation == .sensor {
            // Undo the size swap with the same flag the decoder used to make it.
            signature?.sourceOrientation = decoded.rawOrientationFlag
        }
        guard profile.isCompatible(
            pixelWidth: decoded.nativePixelWidth,
            pixelHeight: decoded.nativePixelHeight,
            decodeClass: decoded.decodeClass,
            rawSourceOrientation: decoded.rawSourceOrientation,
            captureSignature: signature
        ), let log2Gains = profile.decodedLog2Gains(
            for: decoded.rawSourceOrientation, sourceOrientation: decoded.rawOrientationFlag
        ) else {
            throw ImagePipelineError.incompatibleFlatFieldReference
        }

        // One extra cell on every side, extended in a straight line (in EV)
        // from the outer pair, as `FlatFieldProfile.log2Gain(at:)` does. A
        // grid value sits at its cell's centre, so without the padding the
        // outermost half cell had nothing to interpolate towards and kept
        // the edge cell's gain: the frame edge, where falloff is steepest,
        // was under-corrected by a few percent.
        let gridWidth = profile.gridWidth
        let gridHeight = profile.gridHeight
        let paddedWidth = gridWidth + 2
        let paddedHeight = gridHeight + 2
        let limit = FlatFieldProfile.maximumCompensationEV
        func value(_ x: Int, _ y: Int) -> RGBValue { log2Gains[y * gridWidth + x] }
        func extended(_ edge: RGBValue, _ inner: RGBValue) -> RGBValue {
            RGBValue(
                red: min(limit, max(-limit, 2 * edge.red - inner.red)),
                green: min(limit, max(-limit, 2 * edge.green - inner.green)),
                blue: min(limit, max(-limit, 2 * edge.blue - inner.blue))
            )
        }
        /// The grid value at a padded column/row; -1 and count are the pad.
        func padded(_ x: Int, _ y: Int) -> RGBValue {
            if x < 0 {
                return gridWidth > 1 ? extended(padded(0, y), padded(1, y)) : padded(0, y)
            }
            if x >= gridWidth {
                return gridWidth > 1
                    ? extended(padded(gridWidth - 1, y), padded(gridWidth - 2, y))
                    : padded(gridWidth - 1, y)
            }
            if y < 0 {
                return gridHeight > 1 ? extended(value(x, 0), value(x, 1)) : value(x, 0)
            }
            if y >= gridHeight {
                return gridHeight > 1
                    ? extended(value(x, gridHeight - 1), value(x, gridHeight - 2))
                    : value(x, gridHeight - 1)
            }
            return value(x, y)
        }
        var gainPixels: [Float] = []
        gainPixels.reserveCapacity(paddedWidth * paddedHeight * 4)
        for y in -1...gridHeight {
            for x in -1...gridWidth {
                let cell = padded(x, y)
                gainPixels.append(Float(exp2(cell.red)))
                gainPixels.append(Float(exp2(cell.green)))
                gainPixels.append(Float(exp2(cell.blue)))
                gainPixels.append(1)
            }
        }
        let gainData = gainPixels.withUnsafeBytes { Data($0) }
        let grid = CIImage(
            bitmapData: gainData,
            bytesPerRow: paddedWidth * MemoryLayout<Float>.size * 4,
            size: CGSize(width: paddedWidth, height: paddedHeight),
            format: .RGBAf,
            colorSpace: nil
        )
        // FlatFieldProfile rows are explicitly serialized bottom-to-top.
        // CIImage(bitmapData:) interprets the first memory row at the opposite
        // edge on this path, so normalize it once before interpolation. Without
        // this transform a gain sampled at y=0.15 is applied from y=0.85.
        let bottomToTopGrid = grid.transformed(
            by: CGAffineTransform(
                a: 1,
                b: 0,
                c: 0,
                d: -1,
                tx: 0,
                ty: CGFloat(paddedHeight)
            )
        )
        let cellWidth = extent.width / CGFloat(gridWidth)
        let cellHeight = extent.height / CGFloat(gridHeight)
        let scaled = bottomToTopGrid
            .transformed(by: CGAffineTransform(scaleX: cellWidth, y: cellHeight))
            // The pad cell lies just outside the frame.
            .transformed(
                by: CGAffineTransform(translationX: extent.minX - cellWidth, y: extent.minY - cellHeight)
            )
            .cropped(to: extent)
        guard let corrected = flatFieldKernel.apply(
            extent: extent,
            arguments: [source, scaled]
        ) else {
            throw ImagePipelineError.flatFieldRenderFailed
        }
        return PreparedSource(image: corrected, flatFieldRevision: revision)
    }

    private func process(
        _ prepared: PreparedSource,
        asset: FilmAsset,
        maxDimension: CGFloat?,
        colorLook: ColorLook? = nil,
        forceAnalysis: Bool = false,
        rollDensityReference: RollDensityReference? = nil,
        flatMaster: Bool = false,
        linearDNG: Bool = false
    ) throws -> ProcessedFrame {
        var asset = asset
        if flatMaster || linearDNG {
            guard asset.canExportMaster else { throw ImagePipelineError.renderFailed }
            asset.adjustments = linearDNG ? asset.adjustments.forLinearNegative : asset.adjustments.forFlatMaster
        }
        let colorLook = asset.adjustments.pausedSections?.contains(.lut) == true ? nil : colorLook
        asset.adjustments = asset.adjustments.rendered
        let status = RenderStatus(missingStep: prepared.flatFieldFailure)
        var repairs: PreviewRepairs?
        // Dust is repaired on the linear scan, so the repair follows every
        // later step. Analysis keeps reading the untouched scan: spot edits
        // never change the film base or white point.
        let source = prepared.image
        let sourceFlatFieldRevision = prepared.flatFieldRevision
        let resampling = asset.adjustments.hasGeometryCorrection
            || max(source.extent.width, source.extent.height) > (maxDimension ?? .infinity)
        var key = prepared.healKey
        key?.extent = source.extent
        key?.flatFieldRevision = sourceFlatFieldRevision
        let healedSource = try healed(
            source, spots: asset.adjustments.resolvedHealSpots,
            input: prepared.healInput, resampling: resampling, status: status,
            cached: key == previewRepairs?.key ? previewRepairs?.patches : nil,
            store: { patches, usage in
                // Keep just the detached output pages, never a decoder graph.
                guard let key, usage.retainedBytes <= 16 * 1_024 * 1_024 else { return }
                repairs = (key, patches)
            }
        )
        var analysis: FilmAnalysis?

        if asset.isConverted {
            let resolvedAnalysis = try resolvedAnalysis(
                for: asset,
                source: { try measurementSource(for: prepared) },
                forceAnalysis: forceAnalysis,
                sourceFlatFieldRevision: sourceFlatFieldRevision,
                rawDecodeRevision: prepared.rawDecodeRevision,
                rollDensityReference: rollDensityReference
            )
            analysis = resolvedAnalysis
        }
        // Everything from here on works on the upright scan, so the frame,
        // the masks and the crop are upright as well.
        let framing = source.framing(of: asset, analysis)
        let uprightSource = levelled(healedSource, framing.canvas)
        var image = uprightSource
        if let resolved = analysis, !linearDNG {
            image = developNegative(
                image,
                analysis: resolved.onCanvas(framing.aperture),
                aperture: framing.aperture,
                adjustments: asset.adjustments,
                sourceFlatFieldRevision: sourceFlatFieldRevision,
                rollDensityReference: rollDensityReference,
                flatMaster: flatMaster,
                status: status
            )
        }

        let adjustments = framing.canvas == nil ? asset.adjustments : asset.adjustments.afterLevelling
        let aperture = framing.edited
        if !flatMaster && !linearDNG {
            image = finishedDevelopment(image, asset: asset, adjustments: adjustments, aperture: aperture,
                                        canvas: framing.canvas, analysis: analysis, colorLook: colorLook,
                                        sourceFlatFieldRevision: sourceFlatFieldRevision, status: status)
        }

        // Film edge is a final-stage composite. Every edit above can affect the
        // picture aperture, while the matte/sprocket rendering remains stable
        // and can never change the subject's crop or tonal response.
        if asset.isConverted,
           adjustments.preserveSprockets,
           analysis != nil,
           adjustments.resolvedNegativeConversionMethod == .densityV1 {
            image = compositeFilmEdge(
                developed: image,
                source: uprightSource,
                aperture: aperture,
                borderTone: NegativeBorderTone(rawValue: adjustments.borderTone.rawValue) ?? .warmWhite,
                clearFilm: analysis?.densityStatistics.flatMap { statistics in
                    statistics.hasOwnFilmBorder ? statistics.filmBaseLinear : nil
                } ?? analysis.map { $0.filmBase.linearRGB } ?? RGBValue(red: 1, green: 1, blue: 1),
                status: status
            )
        }

        let quarterTurns = ((adjustments.rotationQuarterTurns ?? 0) % 4 + 4) % 4
        // With the film edge kept, a crop masks the picture with the border
        // tone (like a print through a smaller mask) instead of cutting
        // the film away.
        let showsFilmEdge = adjustments.preserveSprockets && analysis != nil
        if showsFilmEdge, adjustments.crop != nil {
            image = maskedToCrop(
                image,
                adjustments: adjustments,
                aperture: aperture,
                quarterTurns: quarterTurns,
                borderTone: NegativeBorderTone(rawValue: adjustments.borderTone.rawValue) ?? .warmWhite
            )
        }

        if !adjustments.preserveSprockets || framing.canvas != nil {
            let extent = image.extent
            let window = framing.window
            let crop = CGRect(
                x: extent.minX + extent.width * window.x,
                y: extent.minY + extent.height * window.y,
                width: extent.width * window.width,
                height: extent.height * window.height
            )
            // Core Image renders a crop edge that falls between pixels as a
            // partly transparent column: transparent in a TIFF, a dark line
            // in a JPEG, and Lanczos rings on it. Round inward so no film
            // edge is pulled in either.
            image = image.cropped(to: StudioGeometry.wholePixels(inside: crop))
        }

        switch quarterTurns {
        case 1:
            image = image.oriented(.right)
        case 2:
            image = image.oriented(.down)
        case 3:
            image = image.oriented(.left)
        default:
            break
        }

        if adjustments.isHorizontallyFlipped == true {
            image = image.oriented(.upMirrored)
        }

        image = geometryCorrected(image, adjustments: adjustments)

        var appliedCrop: NormalizedRect?
        if !showsFilmEdge, image.extent.width > 1, image.extent.height > 1,
           let crop = adjustments.effectiveCrop(frameAspect: image.extent.width / image.extent.height) {
            image = croppedOutput(image, to: crop)
            appliedCrop = crop
        }

        return ProcessedFrame(image: image, analysis: analysis, crop: appliedCrop,
                              missingStep: status.missingStep, repairs: repairs)
    }

    private func finishedDevelopment(
        _ developed: CIImage, asset: FilmAsset, adjustments: FilmAdjustments, aperture: NormalizedRect,
        canvas: ScanCanvas?, analysis: FilmAnalysis?, colorLook: ColorLook?,
        sourceFlatFieldRevision: UUID?, status: RenderStatus
    ) -> CIImage {
        var image = developed
        if asset.isDeveloped,
           let correction = adjustments.neutralWhiteBalance,
           correction.sourceFlatFieldRevision == sourceFlatFieldRevision {
            image = applyNeutralWhiteBalance(
                to: image,
                correction: correction,
                aperture: aperture,
                limitToAperture: analysis != nil,
                status: status
            )
        }
        // Photos edited before 0.22 keep their tone rendering: whites and
        // blacks as one brightness offset, positive highlights ignored.
        let usesToneLevels = adjustments.resolvedToneModel == .levelsV1
        image = image
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: adjustments.exposure])
            .applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: [
                    // Recovery only; the levels curve brightens highlights.
                    "inputHighlightAmount": max(0, min(1, 1 + adjustments.highlights)),
                    "inputShadowAmount": max(-1, min(1, adjustments.shadows))
                ]
            )
            .applyingFilter(
                "CIColorControls",
                parameters: [
                    kCIInputContrastKey: 1 + adjustments.contrast,
                    kCIInputSaturationKey: 1 + adjustments.saturation,
                    kCIInputBrightnessKey: usesToneLevels
                        ? 0
                        : (adjustments.whites + adjustments.blacks) * 0.035
                ]
            )
        if let levels = adjustments.toneLevels {
            image = applyToneLevels(levels, to: image)
        }

        if adjustments.temperature != 0 || adjustments.tint != 0 {
            image = image.applyingFilter(
                "CITemperatureAndTint",
                parameters: [
                    "inputNeutral": CIVector(x: 6_500, y: 0),
                    "inputTargetNeutral": CIVector(
                        x: 6_500 + adjustments.temperature,
                        y: adjustments.tint
                    )
                ]
            )
        }

        if let strength = adjustments.chromaNoiseReduction, strength > 0 {
            image = applyChromaNoise(to: image, strength: strength, status: status)
        }

        image = applyLocalAdjustments(
            to: image,
            adjustments: asset.isDeveloped ? adjustments.localAdjustments(on: canvas) : [],
            skinProtection: asset.isDeveloped ? adjustments.resolvedSkinProtection : 0,
            aperture: aperture,
            limitToAperture: analysis != nil,
            status: status
        )

        // White balance, also inside a mask, changes what the lens filter
        // sees. It never leaves a cast on the black-and-white picture.
        let monochrome = adjustments.activeMonochrome
        let limitsToAperture = adjustments.preserveSprockets && analysis != nil
        if let bands = adjustments.activeMixer {
            image = applyColorMixer(bands, to: image, aperture: aperture, limitToAperture: limitsToAperture, status: status)
        }
        if let monochrome {
            image = applyMonochrome(
                to: image, weights: monochrome.weights, aperture: aperture,
                limitToAperture: limitsToAperture, status: status
            )
        }

        let creativeOriginal = image
        let hasCreativeEffect = !adjustments.resolvedColorGrading.isNeutral || colorLook != nil
        image = applyColorGrading(
            to: image,
            grading: adjustments.resolvedColorGrading,
            aperture: aperture,
            preserveSprockets: adjustments.preserveSprockets && analysis != nil,
            status: status
        )
        if let colorLook {
            image = applyColorLook(
                to: image,
                cube: colorLook.cube,
                aperture: aperture,
                preserveSprockets: adjustments.preserveSprockets && analysis != nil
            )
        }
        if asset.isDeveloped, hasCreativeEffect, adjustments.resolvedSkinProtection > 0 {
            image = applySkinProtection(
                original: creativeOriginal,
                transformed: image,
                strength: adjustments.resolvedSkinProtection,
                aperture: aperture,
                limitToAperture: analysis != nil,
                status: status
            )
        }

        if let table = adjustments.toneCurveTable {
            image = applyToneCurve(
                to: image, table: table, aperture: aperture, limitToAperture: limitsToAperture, status: status
            )
        }

        if let print = monochrome?.print {
            image = applyPrintToning(
                to: image, print: print, aperture: aperture, limitToAperture: limitsToAperture, status: status
            )
        }
        return image
    }

    /// The analysis a converted frame renders with: the stored one while
    /// what it was measured from still holds, otherwise a fresh one (which
    /// keeps a manual aperture). Renders and the white-balance sampler share
    /// it, so a sample is always taken from the picture that is shown.
    /// Core Image can draw an ImageIO source wrongly the second time it
    /// renders it: rows shift in part of a large 16-bit TIFF, about one first
    /// preview in four and one density raster in seven (0.23 too), whatever
    /// the caching. Each measurement raster renders its own decode, so neither
    /// the measurement nor the picture drawn after it renders a source twice.
    /// Camera RAW did not show it (two ARWs, 40 first measurements) and a
    /// second RAW decode costs about a quarter second, so RAW keeps one source.
    private func measurementSource(for prepared: PreparedSource) throws -> CIImage {
        guard let request = prepared.request, !StudioGeometry.isRAW(request.asset.url) else { return prepared.image }
        return try preparedSource(
            for: request.asset,
            flatFieldProfile: request.flatFieldProfile,
            maxDimension: request.maxDimension,
            forPreview: request.forPreview,
            previewSource: request.previewSource
        ).image
    }

    private func resolvedAnalysis(
        for asset: FilmAsset,
        source: () throws -> CIImage,
        forceAnalysis: Bool = false,
        sourceFlatFieldRevision: UUID?,
        rawDecodeRevision: RawDecodeRevision,
        rollDensityReference: RollDensityReference?
    ) rethrows -> FilmAnalysis {
        let stored = asset.filmAnalysis?.upgradedFromMirroredCoreImageRows()
        let needsDensityAnalysis = asset.adjustments.resolvedNegativeConversionMethod == .densityV1
            && stored?.densityStatistics == nil
        let needsFlatFieldAnalysis = stored?.sourceFlatFieldRevision != sourceFlatFieldRevision
        // A borderless frame's Dmax chroma check is measured against the
        // roll base it renders with. A new roll base needs a new check, and
        // so does a roll base that is gone (its contributing frames were
        // trashed or re-analysed): Dmin then returns to the frame's own
        // estimate and Dmax must not stay chosen for the old base.
        let needsRollMaximumDensity = stored?.densityStatistics.map { statistics -> Bool in
            guard statistics.filmBaseSource == .frameHighlight else { return false }
            let applicableBase = rollDensityReference?.base(for: statistics, flatFieldRevision: sourceFlatFieldRevision)
            return statistics.maximumDensityBaseLinear != applicableBase
        } ?? false
        if !forceAnalysis,
           let stored,
           stored.version == FilmAnalysis.currentVersion,
           !needsDensityAnalysis,
           !needsFlatFieldAnalysis,
           !needsRollMaximumDensity {
            return stored
        }
        var measured = asset
        measured.filmAnalysis = stored
        return try analyzeNegative(
            source,
            for: measured,
            sourceFlatFieldRevision: sourceFlatFieldRevision,
            rollDensityReference: rollDensityReference,
            rawDecodeRevision: rawDecodeRevision,
            scanSession: metadata(for: asset.url).densityScanSession
        )
    }

    private func croppedOutput(_ image: CIImage, to crop: NormalizedRect) -> CIImage {
        guard let rect = StudioGeometry.pictureRect(crop, in: image.extent) else { return image }
        return image
            .cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    /// Covers the picture outside the crop with the border tone, in source
    /// space. The crop is defined on the aperture-only picture, so its
    /// corners are mapped back through that picture's geometry.
    private func maskedToCrop(
        _ image: CIImage,
        adjustments: FilmAdjustments,
        aperture: NormalizedRect,
        quarterTurns: Int,
        borderTone: NegativeBorderTone
    ) -> CIImage {
        let extent = image.extent
        let apertureWidth = extent.width * aperture.width
        let apertureHeight = extent.height * aperture.height
        guard apertureWidth > 1, apertureHeight > 1 else { return image }
        let frameAspect = quarterTurns % 2 == 0
            ? apertureWidth / apertureHeight
            : apertureHeight / apertureWidth
        guard let crop = adjustments.effectiveCrop(frameAspect: frameAspect) else { return image }
        let mapper = PreviewCoordinateMapper(
            sourceViewport: aperture,
            quarterTurns: quarterTurns,
            horizontallyFlipped: adjustments.isHorizontallyFlipped == true,
            straightenDegrees: adjustments.resolvedStraightenDegrees,
            displayAspect: frameAspect,
            keystoneVertical: adjustments.resolvedKeystoneVertical,
            keystoneHorizontal: adjustments.resolvedKeystoneHorizontal
        )
        let corners = [
            NormalizedPoint(x: crop.x, y: crop.y),
            NormalizedPoint(x: crop.maxX, y: crop.y),
            NormalizedPoint(x: crop.maxX, y: crop.maxY),
            NormalizedPoint(x: crop.x, y: crop.maxY)
        ].map { display -> CIVector in
            let source = mapper.unclampedSourcePoint(forDisplayPoint: display)
            return CIVector(x: extent.minX + extent.width * source.x, y: extent.minY + extent.height * source.y)
        }
        // A large white square keeps the warped window's edge crisp.
        let side: CGFloat = 4_096
        let window = CIImage(color: .white)
            .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
            .applyingFilter(
                "CIPerspectiveTransform",
                parameters: [
                    "inputTopLeft": corners[0],
                    "inputTopRight": corners[1],
                    "inputBottomRight": corners[2],
                    "inputBottomLeft": corners[3]
                ]
            )
        let border = borderTone.linearBorderColor
        guard let linear = CGColorSpace(name: CGColorSpace.linearSRGB),
              let matteColor = CIColor(
                red: CGFloat(border.red),
                green: CGFloat(border.green),
                blue: CGFloat(border.blue),
                colorSpace: linear
              ) else { return image }
        let apertureRect = CGRect(
            x: extent.minX + extent.width * aperture.x,
            y: extent.minY + extent.height * aperture.y,
            width: apertureWidth,
            height: apertureHeight
        )
        // Overlap the border by two pixels: a soft matte edge on a
        // fractional aperture would otherwise leave a seam of picture.
        let matted = CIImage(color: matteColor)
            .cropped(to: apertureRect.insetBy(dx: -2, dy: -2).intersection(extent))
            .composited(over: image)
        return image.applyingFilter(
            "CIBlendWithMask",
            parameters: [
                kCIInputBackgroundImageKey: matted,
                kCIInputMaskImageKey: window
            ]
        ).cropped(to: extent)
    }

    /// Evaluate each repair once, even when Core Image tiles the downstream render.
    nonisolated func healed(
        _ image: CIImage, spots allSpots: [HealSpot],
        input: HealInput = .scan, resampling: Bool = true,
        status renderStatus: RenderStatus? = nil,
        cached: [HealPatch]? = nil,
        store: ([HealPatch], HealBufferUsage) -> Void = { _, _ in },
        observeBuffers: ((HealBufferUsage) -> Void)? = nil
    ) throws -> CIImage {
        try Task.checkCancellation()
        let spots = allSpots.filter(\.isEnabled)
        let extent = image.extent
        guard !spots.isEmpty, extent.width >= 2, extent.height >= 2, extent.width.isFinite, extent.height.isFinite else {
            return image
        }
        // The old processor saw RAW in Float32, but scanner inputs had
        // already passed through a shared working-format intermediate.
        let status = renderStatus ?? RenderStatus()
        let scan = image.insertingIntermediate()
        let background: CIImage, samples: CIImage, rawPreview: Bool
        switch input {
        case .scan:
            samples = scan
            rawPreview = false
            background = roundedHealBackground(image, status: status)
        case .raw(let lensCorrection, let preview):
            samples = image
            rawPreview = preview
            // Keep the decoder's lens warp and colour conversion in one
            // pass. Otherwise CI rounds the warp result before conversion.
            background = lensCorrection ? scan : roundedHealBackground(image, status: status)
        }
        func composite(_ patches: [HealPatch]) throws -> CIImage {
            try Task.checkCancellation()
            if resampling, patches.count > 1 {
                // The four coverage samples can straddle a batch boundary.
                let repair = try HealPatch.merged(patches[...])
                return repair.replacing(in: background, resampling: true, status: status)
            }
            return try patches.reduce(background) { image, patch in
                try Task.checkCancellation()
                return patch.replacing(in: image, resampling: resampling, status: status)
            }
        }
        if let cached { return try composite(cached) }
        let width = Int(extent.width.rounded())
        let height = Int(extent.height.rounded())
        let pixelSpots = spots.map { $0.pixelSpot(imageWidth: width, imageHeight: height) }
        var tiles = try HealTiles(spots: pixelSpots, width: width, height: height)
        do {
            try tiles.read(samples, context: context, colorSpace: analysisColorSpace, rawPreview: rawPreview)
        } catch {
            try Task.checkCancellation()
            // Samplers must not save measurements from an unintended input.
            guard let renderStatus else { throw ImagePipelineError.renderFailed }
            return renderStatus.fallback("除尘读取", to: image)
        }
        for spot in pixelSpots {
            try Task.checkCancellation()
            #if JNL_STORE_DIAGNOSTICS
            Self.beforeHealSpot?()
            #endif
            guard HealSpotRenderer.apply(spot, to: &tiles, isCancelled: { Task.isCancelled }) else {
                throw CancellationError()
            }
        }
        try Task.checkCancellation()
        let patches = try tiles.patches(in: extent)
        let result = try composite(patches)
        try Task.checkCancellation()
        store(patches, tiles.usage)
        observeBuffers?(tiles.usage)
        observeHealBuffers?(tiles.usage)
        return result
    }

    private nonisolated func roundedHealBackground(_ image: CIImage, status: RenderStatus) -> CIImage {
        guard context.workingFormat == .RGBAh else { return image }
        return PipelineKernels.shared.healBackground?.apply(extent: image.extent, arguments: [image])
            ?? status.fallback("除尘背景", to: image.insertingIntermediate())
    }

    /// The whole scan turned upright, on the smallest canvas that holds it.
    /// Beyond its corners the edge pixels go on.
    private func levelled(_ image: CIImage, _ canvas: ScanCanvas?) -> CIImage {
        guard let canvas else { return image }
        let level = canvas.level, extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }
        let correction = GeometryCorrection(
            aspect: level.aspect, straightenDegrees: level.degrees,
            keystoneVertical: level.vertical, keystoneHorizontal: level.horizontal
        )
        let unit = extent.height
        return turned(image.clampedToExtent(), correction, around: extent)
            .transformed(by: CGAffineTransform(
                translationX: -extent.minX - canvas.originX * unit, y: -extent.minY - canvas.originY * unit
            ))
            .cropped(to: CGRect(x: 0, y: 0, width: (extent.width * canvas.scaleX).rounded(),
                                height: (unit * canvas.scaleY).rounded()))
    }

    /// Keystone, then straightening, on the finished oriented frame, cropped
    /// to the largest centered same-aspect rectangle with no empty areas.
    /// Uses `GeometryCorrection` so overlays and taps stay exactly aligned.
    private func geometryCorrected(_ image: CIImage, adjustments: FilmAdjustments) -> CIImage {
        guard adjustments.hasGeometryCorrection else { return image }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }
        let correction = adjustments.geometryCorrection(aspect: extent.width / extent.height)
        // Clamp first so resampling at the crop edge never sees the
        // transparent pixels outside the warped and rotated frame.
        let output = turned(image.clampedToExtent(), correction, around: extent)
        let center = CGPoint(x: extent.midX, y: extent.midY)
        let width = max(1, (extent.width * correction.cropScale).rounded(.down))
        let height = max(1, (extent.height * correction.cropScale).rounded(.down))
        let crop = CGRect(
            x: center.x - width / 2,
            y: center.y - height / 2,
            width: width,
            height: height
        )
        return output
            .cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
    }

    /// Keystone, then the turn, of an endless image around `extent`.
    private func turned(_ image: CIImage, _ correction: GeometryCorrection, around extent: CGRect) -> CIImage {
        var output = image
        if correction.hasKeystone {
            // Aspect space is measured in units of the frame height, y down;
            // Core Image is y up.
            let corners = GeometryCorrection.keystoneCorners(
                aspect: correction.aspect,
                vertical: correction.keystoneVertical,
                horizontal: correction.keystoneHorizontal
            )
            func vector(_ corner: (x: Double, y: Double)) -> CIVector {
                CIVector(
                    x: extent.minX + corner.x * extent.height,
                    y: extent.minY + (1 - corner.y) * extent.height
                )
            }
            output = output.applyingFilter(
                "CIPerspectiveTransformWithExtent",
                parameters: [
                    "inputExtent": CIVector(cgRect: extent),
                    "inputTopLeft": vector(corners[0]),
                    "inputTopRight": vector(corners[1]),
                    "inputBottomRight": vector(corners[2]),
                    "inputBottomLeft": vector(corners[3])
                ]
            )
        }

        let center = CGPoint(x: extent.midX, y: extent.midY)
        if correction.straightenDegrees != 0 {
            // A clockwise turn on screen is negative in y-up Core Image space.
            let rotation = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: -correction.straightenDegrees * .pi / 180)
                .translatedBy(x: -center.x, y: -center.y)
            output = output.transformed(by: rotation)
        }
        return output
    }

    /// White point, black point and highlight lift as one curve on
    /// sRGB-encoded values (`ToneLevels`), the same for the three channels.
    /// The table spans values well outside 0...1 and the curve does not
    /// clip, so super-whites and colours outside sRGB survive for the later
    /// steps and for wide-gamut output, as they do without the curve.
    private func applyToneLevels(_ levels: ToneLevels, to image: CIImage) -> CIImage {
        let table = levels.lookupTable()
        let domain = ToneLevels.lookupDomain
        return image.applyingFilter(
            "CIColorCurves",
            parameters: [
                "inputCurvesData": table.withUnsafeBytes { Data($0) },
                "inputCurvesDomain": CIVector(x: domain.lowerBound, y: domain.upperBound),
                "inputColorSpace": samplingColorSpace
            ]
        )
    }

    private func applyChromaNoise(to image: CIImage, strength: Double, status: RenderStatus) -> CIImage {
        guard let kernel = PipelineKernels.shared.chromaNoise else {
            return status.fallback("彩噪抑制", to: image)
        }
        let extent = image.extent
        func shifted(_ x: CGFloat, _ y: CGFloat) -> CIImage {
            image
                .transformed(by: CGAffineTransform(translationX: x, y: y))
                .clampedToExtent()
                .cropped(to: extent)
        }
        return kernel.apply(extent: extent, arguments: [
            image, shifted(1, 0), shifted(-1, 0), shifted(0, 1), shifted(0, -1), min(1, max(0, strength))
        ]) ?? status.fallback("彩噪抑制", to: image)
    }

    private func applyNeutralWhiteBalance(
        to image: CIImage,
        correction: NeutralWhiteBalance,
        aperture: NormalizedRect,
        limitToAperture: Bool,
        status: RenderStatus
    ) -> CIImage {
        let extent = image.extent
        let gains = correction.effectiveGains
        return whiteBalanceKernel?.apply(
            extent: extent,
            arguments: [
                image,
                CIVector(x: gains.red, y: gains.green, z: gains.blue, w: 1),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                limitToAperture ? 1.0 : 0.0
            ]
        ) ?? (gains == RGBValue(red: 1, green: 1, blue: 1) ? image : status.fallback("白平衡", to: image))
    }

    private func applyLocalAdjustments(
        to image: CIImage,
        adjustments: [RadialLocalAdjustment],
        skinProtection: Double,
        aperture: NormalizedRect,
        limitToAperture: Bool,
        status: RenderStatus
    ) -> CIImage {
        let extent = image.extent
        var output = image
        for entry in adjustments.prefix(RadialLocalAdjustment.maximumCount)
        where entry.isEnabled && !entry.tone.isNeutral {
            let safe = entry.clamped
            if !safe.usesSingleEllipse {
                output = applyCompositeMask(to: output, entry: safe, protection: skinProtection,
                                            aperture: aperture, limit: limitToAperture)
                    ?? status.fallback("局部调整", to: output)
                continue
            }
            output = localToneKernel?.apply(
                extent: extent,
                arguments: [
                    output,
                    CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                    CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                    limitToAperture ? 1.0 : 0.0,
                    CIVector(
                        x: safe.mask.center.x,
                        y: safe.mask.center.y,
                        z: safe.mask.radiusX,
                        w: safe.mask.radiusY
                    ),
                    safe.mask.feather,
                    CIVector(
                        x: safe.tone.exposure,
                        y: safe.tone.contrast,
                        z: safe.tone.saturation,
                        w: safe.tone.temperature
                    ),
                    safe.tone.tint,
                    skinProtection,
                    safe.tone.resolvedExposureModel == .linearV1 ? 1.0 : 0.0
                ]
            ) ?? status.fallback("局部调整", to: output)
        }
        return output
    }

    private func applyCompositeMask(to image: CIImage, entry: RadialLocalAdjustment, protection: Double,
                                    aperture: NormalizedRect, limit: Bool) -> CIImage? {
        let extent = image.extent
        let bounds = CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height)
        let kernels = PipelineKernels.shared
        var coverage = CIImage(color: .black).cropped(to: extent)
        for part in entry.parts {
            let shape = part.shape
            let geometry = CIVector(x: shape.center.x, y: shape.center.y,
                                    z: part.kind == .linear ? part.end.x : shape.radiusX,
                                    w: part.kind == .linear ? part.end.y : shape.radiusY)
            let sample = CIVector(x: part.sample.red, y: part.sample.green, z: part.sample.blue, w: part.tolerance)
            let kind = switch part.kind {
            case .radial: 0.0
            case .linear: 1.0
            case .luminance: 2.0
            case .color: 3.0
            }
            let mode = CIVector(x: kind, y: shape.feather, z: part.subtract ? 1 : 0, w: 0)
            guard let next = kernels.maskPart?.apply(extent: extent, arguments: [image, coverage, bounds, geometry, sample, mode])
            else { return nil }
            coverage = next
        }
        let t = entry.tone
        let options = CIVector(x: limit ? 1 : 0, y: entry.inverted == true ? 1 : 0, z: entry.amount ?? 1,
                               w: t.resolvedExposureModel == .linearV1 ? 1 : 0)
        return kernels.maskedTone?.apply(extent: extent, arguments: [
            image, coverage, bounds, CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
            options, CIVector(x: t.exposure, y: t.contrast, z: t.saturation, w: t.temperature), t.tint, protection
        ])
    }

    private func applySkinProtection(
        original: CIImage,
        transformed: CIImage,
        strength: Double,
        aperture: NormalizedRect,
        limitToAperture: Bool,
        status: RenderStatus
    ) -> CIImage {
        let extent = original.extent
        return skinProtectionKernel?.apply(
            extent: extent,
            arguments: [
                original,
                transformed,
                min(1, max(0, strength)),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                limitToAperture ? 1.0 : 0.0
            ]
        ) ?? status.fallback("肤色保护", to: transformed)
    }

    private func applyMonochrome(
        to image: CIImage, weights: RGBValue, aperture: NormalizedRect, limitToAperture: Bool, status: RenderStatus
    ) -> CIImage {
        let extent = image.extent
        return monochromeKernel?.apply(
            extent: extent,
            arguments: [
                image,
                CIVector(x: weights.red, y: weights.green, z: weights.blue, w: 0),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                limitToAperture ? 1.0 : 0.0
            ]
        ) ?? status.fallback("黑白", to: image)
    }

    private func applyColorMixer(
        _ bands: [MixerBand], to image: CIImage, aperture: NormalizedRect, limitToAperture: Bool, status: RenderStatus
    ) -> CIImage {
        let extent = image.extent
        var arguments: [Any] = [image]
        for (band, center) in zip(bands, MixerHue.centers) {
            arguments.append(CIVector(x: band.hue, y: band.saturation, z: band.luminance, w: center))
        }
        arguments.append(CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height))
        arguments.append(CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height))
        arguments.append(limitToAperture ? 1.0 : 0.0)
        return PipelineKernels.shared.colorMixer?.apply(extent: extent, arguments: arguments)
            ?? status.fallback("混色器", to: image)
    }

    private func applyToneCurve(
        to image: CIImage, table: [RGBValue], aperture: NormalizedRect, limitToAperture: Bool, status: RenderStatus
    ) -> CIImage {
        let extent = image.extent
        let values = table.flatMap { [Float($0.red), Float($0.green), Float($0.blue)] }
        let curved = image.applyingFilter("CIColorCurves", parameters: [
            "inputCurvesData": values.withUnsafeBytes { Data($0) },
            "inputCurvesDomain": CIVector(x: 0, y: 1),
            "inputColorSpace": samplingColorSpace
        ])
        let outside = ToneCurve.keepsLight(outside: table)
        func vector(_ value: RGBValue) -> CIVector { CIVector(x: value.red, y: value.green, z: value.blue, w: 0) }
        return PipelineKernels.shared.toneCurve?.apply(
            extent: extent,
            arguments: [
                image, curved, vector(outside.below), vector(outside.above),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                limitToAperture ? 1.0 : 0.0
            ]
        ) ?? status.fallback("色调曲线", to: image)
    }

    private func applyPrintToning(
        to image: CIImage, print: MonochromePrint, aperture: NormalizedRect, limitToAperture: Bool, status: RenderStatus
    ) -> CIImage {
        let extent = image.extent
        return toningKernel?.apply(
            extent: extent,
            arguments: [
                image,
                CIVector(x: print.tint.red, y: print.tint.green, z: print.tint.blue, w: print.density),
                CIVector(x: print.balance.x, y: print.balance.y, z: 0, w: 0),
                CIVector(x: print.paper.red, y: print.paper.green, z: print.paper.blue, w: 1),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                limitToAperture ? 1.0 : 0.0
            ]
        ) ?? status.fallback("暗房调色", to: image)
    }

    private func applyColorGrading(
        to image: CIImage,
        grading: ThreeWayColorGrading,
        aperture: NormalizedRect,
        preserveSprockets: Bool,
        status: RenderStatus
    ) -> CIImage {
        guard !grading.isNeutral else { return image }
        let extent = image.extent
        let shadows = grading.shadows.clamped
        let midtones = grading.midtones.clamped
        let highlights = grading.highlights.clamped
        let shadowTint = ThreeWayColorGrader.tintVector(for: shadows)
        let midtoneTint = ThreeWayColorGrader.tintVector(for: midtones)
        let highlightTint = ThreeWayColorGrader.tintVector(for: highlights)
        let arguments: [Any] = [
            image,
            CIVector(x: shadowTint.red, y: shadowTint.green, z: shadowTint.blue, w: shadows.amount),
            CIVector(x: midtoneTint.red, y: midtoneTint.green, z: midtoneTint.blue, w: midtones.amount),
            CIVector(x: highlightTint.red, y: highlightTint.green, z: highlightTint.blue, w: highlights.amount),
            CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
            CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
            preserveSprockets ? 1.0 : 0.0
        ]
        return gradingKernel?.apply(extent: extent, arguments: arguments) ?? status.fallback("调色", to: image)
    }

    private func applyColorLook(
        to image: CIImage,
        cube: CubeLUT,
        aperture: NormalizedRect,
        preserveSprockets: Bool
    ) -> CIImage {
        let domainScale = RGBValue(
            red: 1 / (cube.domainMax.red - cube.domainMin.red),
            green: 1 / (cube.domainMax.green - cube.domainMin.green),
            blue: 1 / (cube.domainMax.blue - cube.domainMin.blue)
        )
        // The grid is looked up with sRGB-encoded values (the cube's colour
        // space below), so DOMAIN_MIN/MAX rescales encoded values, as
        // `CubeLUT.sample` does. The default 0...1 domain keeps the original
        // filter chain bit for bit.
        let hasCustomDomain = cube.domainMin != RGBValue(red: 0, green: 0, blue: 0)
            || cube.domainMax != RGBValue(red: 1, green: 1, blue: 1)
        let lookupInput = hasCustomDomain ? image.applyingFilter("CILinearToSRGBToneCurve") : image
        let rescaled = lookupInput.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: domainScale.red, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: domainScale.green, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: domainScale.blue, w: 0),
                "inputBiasVector": CIVector(
                    x: -cube.domainMin.red * domainScale.red,
                    y: -cube.domainMin.green * domainScale.green,
                    z: -cube.domainMin.blue * domainScale.blue,
                    w: 0
                )
            ]
        )
        // Back to working-space numbers; the cube filter re-encodes them.
        let normalized = hasCustomDomain ? rescaled.applyingFilter("CISRGBToneCurveToLinear") : rescaled
        let values = cube.values.flatMap { color in
            [Float(color.red), Float(color.green), Float(color.blue), Float(1)]
        }
        let data = values.withUnsafeBytes { Data($0) }
        let looked = normalized.applyingFilter(
            "CIColorCubeWithColorSpace",
            parameters: [
                "inputCubeDimension": cube.size,
                "inputCubeData": data,
                "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB) as Any
            ]
        )
        guard preserveSprockets else { return looked }

        let extent = image.extent
        let apertureRect = CGRect(
            x: extent.minX + extent.width * aperture.x,
            y: extent.minY + extent.height * aperture.y,
            width: extent.width * aperture.width,
            height: extent.height * aperture.height
        )
        let background = CIImage(color: .black).cropped(to: extent)
        let foreground = CIImage(color: .white).cropped(to: apertureRect)
        let mask = foreground.composited(over: background)
        return looked.applyingFilter(
            "CIBlendWithMask",
            parameters: [
                kCIInputBackgroundImageKey: image,
                kCIInputMaskImageKey: mask
            ]
        )
    }

    private func developNegative(
        _ image: CIImage,
        analysis: FilmAnalysis,
        aperture: NormalizedRect,
        adjustments: FilmAdjustments,
        sourceFlatFieldRevision: UUID? = nil,
        rollDensityReference: RollDensityReference? = nil,
        flatMaster: Bool = false,
        status: RenderStatus = RenderStatus()
    ) -> CIImage {
        guard let negativeKernel else {
            return status.fallback("负片显影", to: image.applyingFilter("CIColorInvert"))
        }

        let extent = image.extent
        let profile = NegativeProfile(analysis: analysis)
        let sharedSettings = NegativeDevelopmentSettings(
            gammaScale: adjustments.gamma,
            preserveSprockets: adjustments.preserveSprockets,
            borderTone: NegativeBorderTone(rawValue: adjustments.borderTone.rawValue) ?? .warmWhite,
            conversionMethod: adjustments.resolvedNegativeConversionMethod,
            densityCalibration: adjustments.densityCalibration,
            paperResponse: adjustments.paperResponse,
            sourceFlatFieldRevision: sourceFlatFieldRevision
        )
        let density = DensityDevelopmentProfile(
            analysis: analysis,
            calibration: sharedSettings.densityCalibration,
            sourceFlatFieldRevision: sourceFlatFieldRevision,
            rollReference: rollDensityReference
        )
        let useDensity = sharedSettings.conversionMethod == .densityV1 && density.isValid
        if flatMaster && !useDensity { return status.fallback("负片显影", to: image) }
        let borderColor = sharedSettings.borderTone.linearBorderColor
        let paperColor = sharedSettings.borderTone.linearPaperColor
        let clearFilm = analysis.densityStatistics.flatMap { statistics in
            statistics.hasOwnFilmBorder ? statistics.filmBaseLinear : nil
        } ?? analysis.filmBase.linearRGB
        let matrix = density.crosstalkMatrix

        let arguments: [Any] = [
            image,
            CIVector(x: profile.low.x, y: profile.low.y, z: profile.low.z, w: 0),
            CIVector(x: profile.high.x, y: profile.high.y, z: profile.high.z, w: 1),
            CIVector(
                x: profile.channelGamma.x * sharedSettings.gammaScale,
                y: profile.channelGamma.y * sharedSettings.gammaScale,
                z: profile.channelGamma.z * sharedSettings.gammaScale,
                w: 1
            ),
            sharedSettings.saturation,
            CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
            CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
            // Density mode composites the edge after every creative/global
            // edit. Legacy mode retains the exact 0.14 early-edge behavior.
            useDensity ? 0.0 : (sharedSettings.preserveSprockets ? 1.0 : 0.0),
            CIVector(x: borderColor.red, y: borderColor.green, z: borderColor.blue, w: 1),
            CIVector(x: paperColor.red, y: paperColor.green, z: paperColor.blue, w: 1),
            CIVector(x: clearFilm.red, y: clearFilm.green, z: clearFilm.blue, w: 1),
            useDensity ? 1.0 : 0.0,
            CIVector(x: density.baseLinear.red, y: density.baseLinear.green, z: density.baseLinear.blue, w: 1),
            CIVector(x: density.densityRange.red, y: density.densityRange.green, z: density.densityRange.blue, w: 1),
            CIVector(x: matrix.row0.red, y: matrix.row0.green, z: matrix.row0.blue, w: 0),
            CIVector(x: matrix.row1.red, y: matrix.row1.green, z: matrix.row1.blue, w: 0),
            CIVector(x: matrix.row2.red, y: matrix.row2.green, z: matrix.row2.blue, w: 0),
            density.crosstalkStrength,
            sharedSettings.gammaScale,
            Float(sharedSettings.paperResponse?.gpuValue ?? 0),
            CIVector(
                x: density.channelSlope?.red ?? 1,
                y: density.channelSlope?.green ?? 1,
                z: density.channelSlope?.blue ?? 1,
                w: density.channelSlope == nil ? 0 : 1
            ),
            flatMaster ? 1.0 : 0.0
        ]

        return negativeKernel.apply(extent: extent, arguments: arguments) ?? status.fallback("负片显影", to: image)
    }

    private func compositeFilmEdge(
        developed: CIImage,
        source: CIImage,
        aperture: NormalizedRect,
        borderTone: NegativeBorderTone,
        clearFilm: RGBValue,
        status: RenderStatus
    ) -> CIImage {
        let extent = developed.extent
        let border = borderTone.linearBorderColor
        let paper = borderTone.linearPaperColor
        return filmEdgeKernel?.apply(
            extent: extent,
            arguments: [
                developed,
                source,
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                CIVector(x: border.red, y: border.green, z: border.blue, w: 1),
                CIVector(x: paper.red, y: paper.green, z: paper.blue, w: 1),
                CIVector(x: clearFilm.red, y: clearFilm.green, z: clearFilm.blue, w: 1)
            ]
        ) ?? status.fallback("片边合成", to: developed)
    }

    /// Each of the two rasters renders its own decode: see `measurementSource`.
    /// Measures the scan as the photo is turned: on a tilted one, neither the
    /// frame nor the densities inside it could be found. A frame the user has
    /// drawn is kept.
    private func analyzeNegative(
        _ source: () throws -> CIImage,
        for asset: FilmAsset,
        sourceFlatFieldRevision: UUID? = nil,
        rollDensityReference: RollDensityReference? = nil,
        rawDecodeRevision: RawDecodeRevision = .extendedHighlights,
        scanSession: DensityScanSession? = nil
    ) rethrows -> FilmAnalysis {
        // Keep the established 4:3 analysis raster so tonal percentiles remain
        // stable across upgrades while the new core detects its aperture.
        let width = 128
        let height = 96
        func normalized(_ image: CIImage) -> CIImage {
            image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        }
        let scan = try source()
        let framing = scan.framing(of: asset, asset.filmAnalysis)
        let canvas = framing.canvas
        let manual = asset.filmAnalysis?.manualAperture
        let densityApertureOverride = manual.map { _ in framing.aperture }
        let image = levelled(scan, canvas)
        let extent = image.extent
        let scaled = normalized(image).transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(width) / max(extent.width, 1),
                y: CGFloat(height) / max(extent.height, 1)
            )
        )

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: analysisColorSpace
        )

        // `render(toBitmap:)` writes the top row first; both analyzers return
        // and take apertures in bottom-left image coordinates.
        var analysis = FilmFrameAnalyzer.analyze(
            rgba8: pixels,
            width: width,
            height: height,
            transferFunction: .linearSRGB,
            rowOrder: .topToBottom
        )
        analysis.settle(on: canvas)

        // Density inversion receives a separate Float32 analysis raster. The
        // legacy analyzer above remains unchanged for aperture and old renders.
        let densityWidth = 256
        let densityHeight = 192
        let densityScaled = normalized(levelled(try source(), canvas)).transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(densityWidth) / max(extent.width, 1),
                y: CGFloat(densityHeight) / max(extent.height, 1)
            )
        )
        var linearPixels = [Float](repeating: 0, count: densityWidth * densityHeight * 4)
        context.render(
            densityScaled,
            toBitmap: &linearPixels,
            rowBytes: densityWidth * MemoryLayout<Float>.size * 4,
            bounds: CGRect(x: 0, y: 0, width: densityWidth, height: densityHeight),
            format: .RGBAf,
            colorSpace: analysisColorSpace
        )
        // Without a detected film edge the band outside the fallback aperture
        // is picture, never border. A roll base from the same session and
        // flat field lets a borderless frame check its Dmax chroma.
        analysis.sourceFlatFieldRevision = sourceFlatFieldRevision
        analysis.rawDecodeRevision = rawDecodeRevision
        analysis.measureDensities(
            rgba: linearPixels, width: densityWidth, height: densityHeight, on: canvas,
            manual: densityApertureOverride, rollReference: rollDensityReference, session: scanSession
        )
        if let manual { analysis.setManualAperture(manual, on: asset.filmAnalysis?.manualApertureLevel) }
        return analysis
    }

    private func histogram(from image: CIImage) -> HistogramData {
        let width = 256
        let height = 160
        let extent = image.extent
        let normalized = image.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let scaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(width) / max(extent.width, 1),
                y: CGFloat(height) / max(extent.height, 1)
            )
        )

        // Count the encoded values the preview shows. In linear light middle
        // grey sits a fifth of the way along and every normal exposure reads
        // as underexposed.
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: displayColorSpace
        )

        var red = [Double](repeating: 0, count: 64)
        var green = [Double](repeating: 0, count: 64)
        var blue = [Double](repeating: 0, count: 64)

        for index in stride(from: 0, to: pixels.count, by: 4) {
            red[min(63, Int(pixels[index]) / 4)] += 1
            green[min(63, Int(pixels[index + 1]) / 4)] += 1
            blue[min(63, Int(pixels[index + 2]) / 4)] += 1
        }

        let maximum = max(red.max() ?? 1, green.max() ?? 1, blue.max() ?? 1, 1)
        return HistogramData(
            red: red.map { sqrt($0 / maximum) },
            green: green.map { sqrt($0 / maximum) },
            blue: blue.map { sqrt($0 / maximum) }
        )
    }

    private func makeCGImage(_ image: CIImage, maxDimension: CGFloat?) throws -> CGImage {
        try Task.checkCancellation()
        let output = scaledForPreview(image, maxDimension: maxDimension)
        return try drawPreview(output, from: output.extent)
    }

    /// The film edge of the roll around a finished picture of this size.
    private func filmEdgeMount(for asset: FilmAsset, around extent: CGRect) -> FilmEdgeMount? {
        FilmEdgeMount(
            FilmEdgeRenderContext.source, for: asset.adjustments, isNegative: asset.isConverted && asset.isSlide != true,
            picture: .init(width: max(1, Int(extent.width.rounded())), height: max(1, Int(extent.height.rounded())))
        )
    }

    /// Lays the picture into its mount, pixel for pixel and in linear light.
    private func mounted(_ picture: CIImage, in mount: FilmEdgeMount, tone: BorderTone) throws -> CIImage {
        let canvas = CGRect(x: 0, y: 0, width: mount.canvas.width, height: mount.canvas.height)
        let tone = NegativeBorderTone(rawValue: tone.rawValue) ?? .warmWhite
        func plain(_ value: RGBValue) throws -> CIImage {
            guard let color = CIColor(red: value.red, green: value.green, blue: value.blue, colorSpace: analysisColorSpace)
            else { throw ImagePipelineError.missingRenderStep("片边合成") }
            return CIImage(color: color).cropped(to: canvas)
        }
        var film = try plain(tone.linearBorderColor)
        if !mount.holes.isEmpty {
            let holes = CIImage(bitmapData: Data(mount.paper()), bytesPerRow: mount.canvas.width, size: canvas.size, format: .R8, colorSpace: nil)
            film = try plain(tone.linearPaperColor).applyingFilter("CIBlendWithRedMask", parameters: [
                kCIInputBackgroundImageKey: film, kCIInputMaskImageKey: holes
            ])
        }
        // Core Image counts rows from the bottom.
        let place = CGAffineTransform(
            translationX: CGFloat(mount.pictureX) - picture.extent.minX,
            y: CGFloat(mount.canvas.height - mount.pictureY - mount.picture.height) - picture.extent.minY
        )
        return picture.transformed(by: place).composited(over: film).cropped(to: canvas)
    }

    /// A finished photo within a size limit, in the film edge of its roll if
    /// it asks for one. The limit counts for the film as well.
    private func finishedCGImage(_ image: CIImage, asset: FilmAsset, maxDimension: CGFloat) throws -> CGImage {
        guard let whole = filmEdgeMount(for: asset, around: image.extent) else { return try makeCGImage(image, maxDimension: maxDimension) }
        let scale = min(1, maxDimension / CGFloat(max(whole.canvas.width, whole.canvas.height)))
        let small = scaledForPreview(image, maxDimension: max(1, max(image.extent.width, image.extent.height) * scale))
        // Whole pixels, so that nothing of the film shows through at the seam.
        let extent = small.extent.insetBy(dx: 1e-6, dy: 1e-6).integral
        let mount = whole.scaled(by: scale, picture: .init(width: Int(extent.width), height: Int(extent.height)))
        return try makeCGImage(mounted(small.clampedToExtent().cropped(to: extent), in: mount, tone: asset.adjustments.borderTone), maxDimension: nil)
    }

    private func scaledForPreview(_ image: CIImage, maxDimension: CGFloat?) -> CIImage {
        var output = image
        let extent = image.extent

        if let maxDimension {
            let longest = max(extent.width, extent.height)
            if longest > maxDimension {
                let scale = maxDimension / longest
                output = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                // A cut that starts between two pixels would touch one more
                // than the limit allows.
                let pixels = output.extent.insetBy(dx: 1e-6, dy: 1e-6).integral
                if max(pixels.width, pixels.height) > maxDimension {
                    output = image
                        .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                        .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                }
            }
        }

        return output
    }

    private func drawPreview(_ output: CIImage, from rect: CGRect) throws -> CGImage {
        try Task.checkCancellation()
        guard let result = context.createCGImage(
            output,
            from: rect,
            format: .RGBA8,
            colorSpace: displayColorSpace
        ) else { throw ImagePipelineError.renderFailed }
        try Task.checkCancellation()
        return result
    }
}

private extension CIImage {
    /// How a photo is cut from this scan.
    func framing(of asset: FilmAsset, _ analysis: FilmAnalysis?) -> ScanFraming {
        let width = Int(extent.width.rounded()), height = Int(extent.height.rounded())
        return ScanFraming(asset.adjustments, analysis: analysis, aspect: height > 0 ? Double(width) / Double(height) : 1)
            .onPixels(width: width, height: height)
    }
}

extension CGImage {
    /// The clipping warning for this preview, or nil for a layout the preview
    /// renderer never produces.
    func clippingOverlay() -> (image: CGImage, summary: ClippingSummary)? {
        guard bitsPerPixel == 32, bitsPerComponent == 8, alphaInfo == .premultipliedLast,
              let bytes = dataProvider?.data as Data? else { return nil }
        let (width, height, rowBytes) = (self.width, self.height, self.bytesPerRow)
        let result = bytes.withUnsafeBytes {
            ClippingAnalysis.overlay(rgba: $0, width: width, height: height, rowBytes: rowBytes)
        }
        guard let image = CGImage.overlay(result.pixels, width: width, height: height) else { return nil }
        return (image, result.summary)
    }

    /// Associated-alpha RGBA8 pixels to lay over the picture.
    static func overlay(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        CGDataProvider(data: Data(pixels) as CFData).flatMap {
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )
        }
    }

    func clippingSummary() -> ClippingSummary? {
        guard bitsPerPixel == 32, bitsPerComponent == 8, alphaInfo == .premultipliedLast,
              let bytes = dataProvider?.data as Data? else { return nil }
        return bytes.withUnsafeBytes {
            ClippingAnalysis.summary(rgba: $0, width: width, height: height, rowBytes: bytesPerRow)
        }
    }
}

/// Precompiled Core Image colour kernels from `Kernels/JNLKernels.ci.metal`.
///
/// `scripts/build-metal-kernels.sh` compiles that file ahead of time into
/// `Kernels/JNLKernels.metallib`, and SwiftPM embeds the library in the binary
/// (`.embedInCode`). No kernel-language source is compiled at runtime (Core
/// Image still compiles the Metal library for the GPU), no resource bundle is
/// looked up, and the app builds with only the Command Line Tools.
struct PipelineKernels: Sendable {
    /// Loaded once per process and shared by every pipeline.
    #if JNL_STORE_DIAGNOSTICS
    @TaskLocal static var unavailableFunction: String?
    private static let standard = PipelineKernels()
    static var shared: PipelineKernels { unavailableFunction == nil ? standard : PipelineKernels() }
    #else
    static let shared = PipelineKernels()
    #endif

    private static let logger = Logger(subsystem: "com.jiguang.negative-lab", category: "ImagePipeline")

    // Each kernel loads on its own, so one unusable function only disables
    // its stage, which then falls back exactly as a runtime compile failure
    // of the old kernel-language source did.
    let negative: CIColorKernel?
    let grading: CIColorKernel?
    let monochrome: CIColorKernel?
    let toning: CIColorKernel?
    let filmEdge: CIColorKernel?
    let whiteBalance: CIColorKernel?
    let localTone: CIColorKernel?
    let maskPart: CIColorKernel?
    let maskedTone: CIColorKernel?
    let skinProtection: CIColorKernel?
    let flatField: CIColorKernel?
    let healBackground: CIColorKernel?
    let healReplace: CIColorKernel?
    let outputLuma: CIColorKernel?
    let outputSharpen: CIColorKernel?
    let colorMixer: CIColorKernel?
    let toneCurve: CIColorKernel?
    let chromaNoise: CIColorKernel?

    /// Functions that failed to load; empty in a healthy build.
    let unavailableFunctions: [String]

    init(metalLibrary: Data = Data(PackageResources.JNLKernels_metallib)) {
        var unavailable: [String] = []
        func kernel(_ name: String) -> CIColorKernel? {
            #if JNL_STORE_DIAGNOSTICS
            if name == Self.unavailableFunction { return nil }
            #endif
            do {
                return try CIColorKernel(functionName: name, fromMetalLibraryData: metalLibrary)
            } catch {
                Self.logger.error(
                    "Core Image kernel \(name, privacy: .public) failed to load: \(error.localizedDescription, privacy: .public)"
                )
                unavailable.append(name)
                return nil
            }
        }
        negative = kernel("jnlNegative")
        grading = kernel("jnlThreeWayGrade")
        monochrome = kernel("jnlMonochrome")
        toning = kernel("jnlPrintToning")
        filmEdge = kernel("jnlFilmEdge")
        whiteBalance = kernel("jnlNeutralWhiteBalance")
        localTone = kernel("jnlLocalTone")
        maskPart = kernel("jnlMaskPart")
        maskedTone = kernel("jnlMaskedTone")
        skinProtection = kernel("jnlSkinProtection")
        flatField = kernel("jnlFlatField")
        healBackground = kernel("jnlHealBackground")
        healReplace = kernel("jnlHealReplace")
        outputLuma = kernel("jnlOutputLuma")
        outputSharpen = kernel("jnlOutputSharpen")
        colorMixer = kernel("jnlColorMixer")
        toneCurve = kernel("jnlToneCurve")
        chromaNoise = kernel("jnlChromaNoise")
        unavailableFunctions = unavailable
    }
}

// MARK: - Dust removal

extension ImagePipeline {
    /// Picks a source for a heal spot from the scan around it, with the
    /// frame's other repairs applied first. Nil when no nearby patch fits
    /// inside `allowedArea` (normalized source coordinates).
    func suggestHealSource(
        for asset: FilmAsset,
        spot: HealSpot,
        otherSpots: [HealSpot] = [],
        flatFieldProfile: FlatFieldProfile? = nil,
        allowedArea: NormalizedRect? = nil
    ) throws -> NormalizedPoint? {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        // Enough resolution that the brush spans a few pixels.
        let maxDimension = CGFloat(min(3_600, max(1_800, 4 / max(spot.radius, HealSpot.minimumRadius))))
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        let image = try healed(source.image, spots: otherSpots, input: source.healInput)
        let extent = image.extent
        let width = max(1, Int(extent.width.rounded()))
        let height = max(1, Int(extent.height.rounded()))
        let pixelSpot = spot.pixelSpot(imageWidth: width, imageHeight: height)
        let region = HealSourceFinder.searchBounds(for: pixelSpot)
            .intersection(PixelRect(minX: 0, minY: 0, maxX: width, maxY: height))
        guard !region.isEmpty else { return nil }
        let raster = healRaster(of: image, region: region)
        try Task.checkCancellation()
        let allowed = allowedArea.map { Self.pixelRect(for: $0, width: width, height: height) }
        guard let offset = HealSourceFinder.bestOffset(for: pixelSpot, in: raster, allowed: allowed) else {
            return nil
        }
        return NormalizedPoint(
            x: spot.anchor.x + offset.dx / Double(width),
            y: spot.anchor.y + offset.dy / Double(height)
        ).clamped()
    }

    /// Finds dust, hairs and scratches automatically. Scans with an
    /// infrared fourth channel use it as the defect map (ICE-style);
    /// others fall back to a conservative visible-light search. Existing
    /// repairs are applied first and never detected twice.
    func detectDust(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile? = nil,
        sensitivity: Double = 0.5,
        searchArea: NormalizedRect? = nil,
        existing: [HealSpot] = [],
        maxDimension: CGFloat = 3_000
    ) throws -> DustDetectionResult {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        let base = try healed(source.image, spots: existing, input: source.healInput)
        let extent = base.extent
        let scale = min(1, maxDimension / max(1, max(extent.width, extent.height)))
        let width = max(8, Int((extent.width * scale).rounded()))
        let height = max(8, Int((extent.height * scale).rounded()))
        let visible = Self.resampled(base, width: width, height: height)
        let raster = healRaster(of: visible, region: PixelRect(minX: 0, minY: 0, maxX: width, maxY: height))
        try Task.checkCancellation()

        var luminance = [Float](repeating: 0, count: width * height)
        for index in luminance.indices {
            let offset = index * 4
            luminance[index] = (raster.pixels[offset] + raster.pixels[offset + 1] + raster.pixels[offset + 2]) / 3
        }
        var channel = DustDetectionChannel.visible
        var plane = luminance
        let polarity: DustDetectionPolarity = asset.isSlide == true ? .light : .dark
        var infraredShowsPicture = false
        if let infrared = infraredPlane(for: asset, width: width, height: height),
           DustDetector.isInfraredChannel(infrared, width: width, height: height) {
            if DustDetector.infraredShowsPicture(infrared: infrared, luminance: luminance, width: width, height: height) {
                infraredShowsPicture = true
            } else {
                channel = .infrared
                plane = infrared
            }
        }
        try Task.checkCancellation()

        let allowed = searchArea.map { Self.pixelRect(for: $0, width: width, height: height) }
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
        let repaired = existing.map { $0.pixelSpot(imageWidth: width, imageHeight: height) }
        let fresh = defects.filter { defect in
            !repaired.contains { spot in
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
            guard let offset = HealSourceFinder.bestOffset(
                for: pixelSpots[index],
                in: raster,
                allowed: allowed,
                avoiding: others
            ) else { continue }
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

    /// Whether the source file has a fourth channel that may hold infrared
    /// dust data (scanner TIFF/PNG). RAW files never do.
    func mayHaveInfraredChannel(_ asset: FilmAsset) -> Bool {
        guard !StudioGeometry.isRAW(asset.url),
              let source = CGImageSourceCreateWithURL(asset.url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return false }
        return (properties[kCGImagePropertyHasAlpha] as? Bool) == true
    }

    /// The fourth channel of a scanner file at the prepared source's
    /// geometry (EXIF orientation, virtual-frame crop) and `width` × `height`.
    /// Rows bottom to top.
    private func infraredPlane(for asset: FilmAsset, width: Int, height: Int) -> [Float]? {
        guard mayHaveInfraredChannel(asset),
              let image = CIImage(
                contentsOf: asset.url,
                options: [.applyOrientationProperty: true, .cacheImmediately: false]
              ) else { return nil }
        // Core Image exposes the fourth sample as alpha, which is never
        // colour-managed; it is read straight from the float render.
        var plane = image
        let extent = plane.extent
        if let crop = asset.sourceCrop?.clamped(), crop.width > 0, crop.height > 0 {
            let cropRect = CGRect(
                x: extent.minX + extent.width * crop.x,
                y: extent.minY + extent.height * crop.y,
                width: extent.width * crop.width,
                height: extent.height * crop.height
            ).integral.intersection(extent)
            guard cropRect.width >= 1, cropRect.height >= 1 else { return nil }
            plane = plane.cropped(to: cropRect)
        }
        let resampled = Self.resampled(plane, width: width, height: height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        // No colour matching: the values are infrared transmission, not colour.
        context.render(
            resampled,
            toBitmap: &pixels,
            rowBytes: width * 4 * MemoryLayout<Float>.size,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBAf,
            colorSpace: nil
        )
        var values = [Float](repeating: 0, count: width * height)
        for row in 0..<height {
            let memoryRow = height - 1 - row
            for column in 0..<width {
                values[row * width + column] = pixels[(memoryRow * width + column) * 4 + 3]
            }
        }
        return values
    }

    /// `image` scaled (Lanczos, so small specks survive) to exactly
    /// `width` × `height` at the origin.
    private static func resampled(_ image: CIImage, width: Int, height: Int) -> CIImage {
        let extent = image.extent
        let normalized = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        guard abs(extent.width - CGFloat(width)) > 0.5 || abs(extent.height - CGFloat(height)) > 0.5 else {
            return normalized.cropped(to: target)
        }
        let scale = CGFloat(height) / max(1, extent.height)
        let aspect = (CGFloat(width) / max(1, extent.width)) / scale
        return normalized
            .clampedToExtent()
            .applyingFilter(
                "CILanczosScaleTransform",
                parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: aspect]
            )
            .cropped(to: target)
    }

    /// Renders `region` (pixels from `image`'s origin) as a bottom-up
    /// linear float raster.
    private func healRaster(of image: CIImage, region: PixelRect) -> HealRaster {
        let extent = image.extent
        let width = max(1, region.width)
        let height = max(1, region.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(
            image,
            toBitmap: &pixels,
            rowBytes: width * 4 * MemoryLayout<Float>.size,
            bounds: CGRect(
                x: extent.minX + CGFloat(region.minX),
                y: extent.minY + CGFloat(region.minY),
                width: CGFloat(width),
                height: CGFloat(height)
            ),
            format: .RGBAf,
            colorSpace: analysisColorSpace
        )
        var bottomUp = [Float](repeating: 0, count: pixels.count)
        let rowLength = width * 4
        for row in 0..<height {
            let from = (height - 1 - row) * rowLength
            bottomUp.replaceSubrange(row * rowLength..<(row + 1) * rowLength, with: pixels[from..<(from + rowLength)])
        }
        return HealRaster(width: width, height: height, originX: region.minX, originY: region.minY, pixels: bottomUp)
    }

    private static func pixelRect(for rect: NormalizedRect, width: Int, height: Int) -> PixelRect {
        let safe = rect.clamped()
        return PixelRect(
            minX: Int((safe.x * Double(width)).rounded(.up)),
            minY: Int((safe.y * Double(height)).rounded(.up)),
            maxX: Int((safe.maxX * Double(width)).rounded(.down)),
            maxY: Int((safe.maxY * Double(height)).rounded(.down))
        )
    }
}

/// Counts RGBA float pixels actually allocated for repairs. The readback
/// scratch is gone by the time the output pages are uploaded.
struct HealBufferUsage {
    var working = 0
    var readbacks = 0
    var largestRead = 0
    var output = 0
    var retainedBytes = 0
    var bitmapBatches = 0
    var patches = 0
    var peak: Int { working + max(largestRead, output) }
}

enum HealInput {
    case scan
    case raw(lensCorrection: Bool, preview: Bool)
}

/// RAW alpha can stray either side of one. Only the page map controls
/// replacement, so even a partially transparent pixel is copied exactly.
struct HealPatch {
    let image: CIImage
    let coverage: CIImage

    // Batches are in spatial order. A balanced tree keeps intermediate
    // extents small instead of repeatedly compositing over most of a scan.
    static func merged(_ parts: ArraySlice<HealPatch>) throws -> HealPatch {
        try Task.checkCancellation()
        guard parts.count > 1 else { return parts[parts.startIndex] }
        let half = parts.count / 2
        let left = try merged(parts.prefix(half))
        let right = try merged(parts.dropFirst(half))
        // The bitmaps are disjoint. Add the partial samples at a seam:
        // source-over would attenuate one of them by the other's alpha.
        let image = right.image.applyingFilter(
            "CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: left.image]
        )
        return HealPatch(image: image, coverage: right.coverage.composited(over: left.coverage))
    }

    func replacing(in background: CIImage, resampling: Bool, status: RenderStatus) -> CIImage {
        // At native resolution one mask is enough. Extra texture reads
        // can split the colour pipeline into extra half-float passes.
        if resampling, let kernel = PipelineKernels.shared.healReplace {
            // Stay just inside the page at pixel centres, even at 16K.
            let offset: CGFloat = 0.498
            func corner(_ x: CGFloat, _ y: CGFloat) -> CIImage {
                coverage.transformed(by: CGAffineTransform(translationX: x, y: y))
            }
            if let result = kernel.apply(extent: background.extent, arguments: [
                background, image, corner(-offset, -offset), corner(offset, -offset),
                corner(-offset, offset), corner(offset, offset)
            ]) {
                return result
            }
        }
        let blended = image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: coverage
        ]).cropped(to: background.extent)
        return resampling ? status.fallback("除尘合成", to: blended) : blended
    }
}

/// One copy of each tile, shared by targets and sources. A later spot
/// sees earlier edits even if their sources are on opposite edges.
private final class HealTiles: HealSurface {
    typealias Tile = SIMD2<Int>
    typealias Pixel = SIMD4<Float>
    static let side = 32
    static let area = side * side
    static let pixelBytes = MemoryLayout<Pixel>.stride
    private static let commandQueue = MTLCreateSystemDefaultDevice()?.makeCommandQueue()

    let bounds: PixelRect
    private let offsets: [Tile: Int]
    private let targets: [Tile]
    private let pixels: UnsafeMutableBufferPointer<Pixel>
    private(set) var usage = HealBufferUsage()

    init(spots: [HealPixelSpot], width: Int, height: Int) throws {
        bounds = PixelRect(minX: 0, minY: 0, maxX: width, maxY: height)
        var reads = Set<Tile>()
        var writes = Set<Tile>()
        func include(_ region: PixelRect) {
            // An off-frame span of a translated stroke samples the edge.
            let x0 = min(width - 1, max(0, region.minX)) / Self.side
            let x1 = min(width - 1, max(0, region.maxX - 1)) / Self.side
            let y0 = min(height - 1, max(0, region.minY)) / Self.side
            let y1 = min(height - 1, max(0, region.maxY - 1)) / Self.side
            for y in y0...y1 {
                for x in x0...x1 { reads.insert(Tile(x, y)) }
            }
        }
        for spot in spots where spot.opacity > 0 {
            try Task.checkCancellation()
            spot.forEachRegion { target, source in
                include(target)
                include(source)
            }
            let spans = HealSpotRenderer.repairedSpans(of: spot, within: bounds, isCancelled: { Task.isCancelled })
            try Task.checkCancellation()
            for (index, span) in spans.enumerated() {
                if index.isMultiple(of: 8) { try Task.checkCancellation() }
                for x in (span.minX / Self.side)...((span.maxX - 1) / Self.side) {
                    writes.insert(Tile(x, span.y / Self.side))
                }
            }
        }
        // Only the prefix containing writable pages is uploaded to Metal.
        targets = Array(writes)
        let keys = targets + reads.subtracting(writes)
        offsets = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0 * Self.area) })
        try Task.checkCancellation()
        // Dense strokes can need a gigabyte of scratch. Unmap it as soon as
        // the patches own their copies, including on cancellation and errors.
        let count = keys.count * Self.area
        guard count > 0 else {
            pixels = UnsafeMutableBufferPointer(start: nil, count: 0)
            return
        }
        let bytes = count * Self.pixelBytes
        guard let memory = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
              memory != MAP_FAILED else { throw ImagePipelineError.renderFailed }
        pixels = UnsafeMutableBufferPointer(start: memory.bindMemory(to: Pixel.self, capacity: count), count: count)
        pixels.initialize(repeating: .zero)
        usage.working = count
    }

    deinit {
        if let start = pixels.baseAddress { munmap(start, pixels.count * Self.pixelBytes) }
    }

    private func index(x: Int, y: Int) -> Int {
        let tile = Tile(x / Self.side, y / Self.side)
        return offsets[tile]! + (y % Self.side) * Self.side + x % Self.side
    }

    func pixel(x: Int, y: Int) -> SIMD3<Double> {
        let i = index(x: min(bounds.maxX - 1, max(0, x)), y: min(bounds.maxY - 1, max(0, y)))
        let value = pixels[i]
        return SIMD3(Double(value.x), Double(value.y), Double(value.z))
    }

    func setPixel(x: Int, y: Int, _ value: SIMD3<Double>) {
        let i = index(x: x, y: y)
        pixels[i] = Pixel(Float(value.x), Float(value.y), Float(value.z), pixels[i].w)
    }

    /// Nearby tiles share one GPU readback. Bisect sparse regions until
    /// each batch is at most 512² and at most three times its occupied area.
    private static func batches(_ keys: [Tile], bounds: PixelRect, visit: ([Tile], PixelRect) throws -> Void) throws {
        try Task.checkCancellation()
        guard var low = keys.first else { return }
        var high = low
        for key in keys {
            low = pointwiseMin(low, key)
            high = pointwiseMax(high, key)
        }
        let w = high.x - low.x + 1, h = high.y - low.y + 1
        if w * h > 3 * keys.count || max(w, h) * side > 512 {
            let axis = w >= h ? 0 : 1
            let middle = (low[axis] + high[axis]) / 2
            try batches(keys.filter { $0[axis] <= middle }, bounds: bounds, visit: visit)
            try batches(keys.filter { $0[axis] > middle }, bounds: bounds, visit: visit)
            return
        }
        let rect = PixelRect(minX: low.x * side, minY: low.y * side,
                             maxX: (high.x + 1) * side, maxY: (high.y + 1) * side)
        try visit(keys, rect.intersection(bounds))
    }

    /// CI bitmaps start at the top, the CPU and Metal pages at the bottom.
    private static func rows(
        _ keys: [Tile], rect: PixelRect, offsets: [Tile: Int], copy: (Int, Int, Int) -> Void
    ) {
        for key in keys {
            let x = key.x * side - rect.minX, y = key.y * side - rect.minY
            let start = offsets[key]!
            for row in 0..<min(side, rect.height - y) {
                copy(start + row * side, (rect.height - 1 - y - row) * rect.width + x, min(side, rect.width - x))
            }
        }
    }

    func read(_ image: CIImage, context: CIContext, colorSpace: CGColorSpace, rawPreview: Bool) throws {
        // RAW decoding can vary with the requested region. Coalesce a dense
        // preview only if the read fits both the page budget and 48 MiB.
        let coalesce = rawPreview && max(bounds.width, bounds.height) <= 2_000
            && bounds.width * bounds.height <= min(5 * pixels.count, 3 * 1_024 * 1_024)
        func readBatch(_ keys: [Tile], _ rect: PixelRect) throws {
            try Task.checkCancellation()
            let region = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
                .offsetBy(dx: image.extent.minX, dy: image.extent.minY)
            var buffer = [Pixel](repeating: .zero, count: rect.width * rect.height)
            usage.largestRead = max(usage.largestRead, buffer.count)
            usage.readbacks += 1
            // Release temporary decoder resources before the next batch.
            try autoreleasepool {
                try buffer.withUnsafeMutableBytes { bytes in
                    let destination = CIRenderDestination(
                        bitmapData: bytes.baseAddress!, width: rect.width, height: rect.height,
                        bytesPerRow: rect.width * Self.pixelBytes, format: .RGBAf
                    )
                    destination.colorSpace = colorSpace
                    destination.isFlipped = true
                    #if JNL_STORE_DIAGNOSTICS
                    if ImagePipeline.failedHealRead == usage.readbacks { throw ImagePipelineError.renderFailed }
                    #endif
                    let task = try context.startTask(toRender: image, from: region, to: destination, at: .zero)
                    _ = try task.waitUntilCompleted()
                }
            }
            buffer.withUnsafeBufferPointer { input in
                Self.rows(keys, rect: rect, offsets: offsets) { page, bitmap, count in
                    (pixels.baseAddress! + page).update(from: input.baseAddress! + bitmap, count: count)
                }
            }
        }
        let keys = Array(offsets.keys)
        if coalesce {
            try readBatch(keys, bounds)
        } else {
            try Self.batches(keys, bounds: bounds, visit: readBatch)
        }
    }

    /// One overlay regardless of spot count. Only mapped pages have
    /// backing storage. Unmapped pages sample as transparent black.
    private func overlay() throws -> CIImage? {
        #if JNL_STORE_DIAGNOSTICS
        if ImagePipeline.forceBitmapPatches { return nil }
        #endif
        guard bounds.maxX <= 16_384, bounds.maxY <= 16_384,
              let queue = Self.commandQueue, queue.device.supportsFamily(.apple6) else { return nil }
        let device = queue.device
        let side = Self.side
        let tile = device.sparseTileSize(with: .type2D, pixelFormat: .rgba32Float, sampleCount: 1)
        let bytes = Self.area * Self.pixelBytes
        guard tile.width == side, tile.height == side, device.sparseTileSizeInBytes == bytes,
              targets.count * bytes <= device.maxBufferLength else { return nil }
        let descriptor = MTLHeapDescriptor()
        descriptor.type = .sparse
        descriptor.storageMode = .private
        descriptor.size = targets.count * bytes
        let texture = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: bounds.maxX, height: bounds.maxY, mipmapped: false
        )
        texture.storageMode = .private
        texture.usage = .shaderRead
        guard let heap = device.makeHeap(descriptor: descriptor),
              let output = heap.makeTexture(descriptor: texture),
              let staging = device.makeBuffer(bytes: pixels.baseAddress!, length: descriptor.size, options: .storageModeShared),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeResourceStateCommandEncoder(),
              let map = encoder.updateTextureMapping(_:mode:region:mipLevel:slice:) else { return nil }
        for (index, key) in targets.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled {
                encoder.endEncoding()
                throw CancellationError()
            }
            map(output, .map, MTLRegionMake2D(key.x, key.y, 1, 1), 0, 0)
        }
        encoder.endEncoding()
        try Task.checkCancellation()
        guard let blit = command.makeBlitCommandEncoder() else { return nil }
        for (index, key) in targets.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled {
                blit.endEncoding()
                throw CancellationError()
            }
            let x = key.x * side, y = key.y * side
            let size = MTLSize(width: min(side, output.width - x), height: min(side, output.height - y), depth: 1)
            blit.copy(
                from: staging, sourceOffset: index * bytes, sourceBytesPerRow: side * Self.pixelBytes,
                sourceBytesPerImage: bytes, sourceSize: size, to: output, destinationSlice: 0, destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: x, y: y, z: 0)
            )
        }
        blit.endEncoding()
        try Task.checkCancellation()
        command.commit()
        command.waitUntilCompleted()
        try Task.checkCancellation()
        guard command.status == .completed,
              let image = CIImage(mtlTexture: output, options: [.colorSpace: NSNull()]) else { return nil }
        // Sparse mappings disappear when the heap dies. CI retains the
        // texture for deferred draws, but the texture doesn't retain its heap.
        let key = Unmanaged.passUnretained(output as AnyObject).toOpaque()
        objc_setAssociatedObject(output, key, heap, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        usage.output = (staging.length + heap.usedSize) / Self.pixelBytes
        usage.retainedBytes = heap.size
        usage.patches = 1
        return image
    }

    // One byte per page. The sparse texture is limited to 512 × 512 pages.
    private static func patch(_ image: CIImage, keys: [Tile], rect: PixelRect, usage: inout HealBufferUsage) -> HealPatch {
        let w = (rect.width + side - 1) / side, h = (rect.height + side - 1) / side
        var mask = Data(count: w * h)
        for key in keys {
            let x = key.x - rect.minX / side, y = key.y - rect.minY / side
            mask[(h - 1 - y) * w + x] = 255
        }
        usage.retainedBytes += mask.count
        usage.output += (mask.count + pixelBytes - 1) / pixelBytes
        let coverage = CIImage(bitmapData: mask, bytesPerRow: w, size: CGSize(width: w, height: h),
                               format: .L8, colorSpace: nil)
            .samplingNearest()
            .transformed(by: CGAffineTransform(a: CGFloat(side), b: 0, c: 0, d: CGFloat(side),
                                                tx: image.extent.minX, ty: image.extent.minY))
            .cropped(to: image.extent)
        return HealPatch(image: image, coverage: coverage)
    }

    func patches(in extent: CGRect) throws -> [HealPatch] {
        // A few pages cost less as ordinary bitmaps. This also works beyond
        // the device's maximum texture dimensions or without sparse support.
        if targets.count > 8, let patch = try overlay() {
            let image = patch.transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            return [Self.patch(image, keys: targets, rect: bounds, usage: &usage)]
        }
        typealias Batch = (keys: [Tile], rect: PixelRect)
        var batches: [Batch] = []
        try Self.batches(targets, bounds: bounds) { batches.append(($0, $1)) }
        usage.bitmapBatches = batches.count
        guard let first = batches.first else { return [] }
        let union = batches.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        // Separate texture coordinates can round a bilinear weight one step
        // apart after a warp. On a superwhite edge that exceeds one 8-bit level.
        // Share a texture for adjacent HDR or translucent patches without
        // adding padding or changing standard opaque scans.
        let pack = batches.count > 1 && max(union.width, union.height) <= 16_384
            && union.width * union.height <= 1_024 * 1_024
            && union.width * union.height == batches.reduce(0, { $0 + $1.rect.width * $1.rect.height })
            && pixels.prefix(targets.count * Self.area).contains {
                // Unused pixels in partial edge tiles are zero.
                ($0.w != 1 && $0 != .zero) || $0.x > 1 || $0.y > 1 || $0.z > 1
            }
        var result = [HealPatch]()
        let groups = pack ? [batches[...]] : batches.indices.map { batches[$0...$0] }
        for group in groups {
            try Task.checkCancellation()
            let (keys, rect) = pack ? (targets, union) : group[group.startIndex]
            let rowBytes = rect.width * Self.pixelBytes
            var buffer = Data(count: rowBytes * rect.height)
            try buffer.withUnsafeMutableBytes { bytes in
                let output = bytes.bindMemory(to: Pixel.self)
                for part in group {
                    try Task.checkCancellation()
                    Self.rows(part.keys, rect: rect, offsets: offsets) { page, bitmap, count in
                        (output.baseAddress! + bitmap).update(from: pixels.baseAddress! + page, count: count)
                    }
                }
            }
            usage.output += buffer.count / Self.pixelBytes
            usage.retainedBytes += buffer.count
            usage.patches += 1
            let patch = CIImage(
                bitmapData: buffer, bytesPerRow: rowBytes, size: CGSize(width: rect.width, height: rect.height),
                format: .RGBAf, colorSpace: nil
            ).transformed(by: CGAffineTransform(
                translationX: extent.minX + CGFloat(rect.minX), y: extent.minY + CGFloat(rect.minY)
            ))
            result.append(Self.patch(patch, keys: keys, rect: rect, usage: &usage))
        }
        return result
    }
}
