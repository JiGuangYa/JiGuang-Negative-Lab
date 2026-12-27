import JNLStudio
import AppKit
import ImageIO
import UniformTypeIdentifiers
import JNLCore

private final class NativeRaster: Sendable {
    let image: CGImage
    @MainActor lazy var display = NSImage(cgImage: image, size: .zero)
    init(_ image: CGImage) { self.image = image }
}

extension StudioImage {
    convenience init(_ image: CGImage) {
        self.init(width: image.width, height: image.height, storage: NativeRaster(image))
    }

    private var raster: NativeRaster {
        guard let raster = storage as? NativeRaster else {
            preconditionFailure("Expected a Core Image raster")
        }
        return raster
    }
    @MainActor var nsImage: NSImage { raster.display }
    var cgImage: CGImage { raster.image }
}

/// Each instance owns a separate render actor, just as the three queues
/// (interactive preview, zoom and export) did before the store moved.
struct CoreImageStudioEngine: StudioImageEngine {
    private let pipeline = ImagePipeline(text: CoreTextRasterizer())

    var typesetter: (any TextRasterizer)? { CoreTextRasterizer() }

    func raster(_ image: StudioImage) throws -> PrintRaster {
        let picture = image.cgImage
        let width = picture.width, height = picture.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn, let raster = PrintRaster(width: width, height: height, rgba: bytes) else {
            throw ImagePipelineError.renderFailed
        }
        return raster
    }

    func image(_ raster: PrintRaster) throws -> StudioImage { StudioImage(try cgImage(raster)) }

    func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ImagePipelineError.renderFailed }
        CGImageDestinationAddImage(destination, try cgImage(raster),
                                   [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImagePipelineError.renderFailed }
        return data as Data
    }

    private func cgImage(_ raster: PrintRaster) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(raster.rgba) as CFData),
              let image = CGImage(
                width: raster.width, height: raster.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: raster.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { throw ImagePipelineError.renderFailed }
        return image
    }

    func metadata(for url: URL) async -> ImageMetadata {
        await pipeline.metadata(for: url)
    }

    func measureFilmEdgeSource(
        for asset: FilmAsset, aperture: NormalizedRect, minimumLongEdge: Int
    ) async throws -> FilmEdgeDetector.SourceMeasurement {
        try await pipeline.measureFilmEdgeSource(for: asset, aperture: aperture, minimumLongEdge: minimumLongEdge)
    }

    func thumbnail(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat
    ) async throws -> StudioImage {
        StudioImage(try await pipeline.thumbnail(
            for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, maxDimension: maxDimension
        ))
    }

    func variant(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        sourceDimension: CGFloat,
        maxDimension: CGFloat
    ) async throws -> StudioImage {
        StudioImage(try await pipeline.variant(
            for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, sourceDimension: sourceDimension, maxDimension: maxDimension
        ))
    }

    func releaseVariants() async { await pipeline.releaseVariants() }

    func thumbnailFrame(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat
    ) async throws -> StudioThumbnail<StudioImage> {
        let result = try await pipeline.thumbnailFrame(
            for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, maxDimension: maxDimension
        )
        return .init(image: StudioImage(result.image), analysis: result.analysis, missingStep: result.missingStep)
    }

    func thumbnailFrame(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, maxDimension: CGFloat,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioThumbnail<StudioImage> {
        try await FilmEdgeRenderContext.$source.withValue(filmEdgeSource) {
            try await thumbnailFrame(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                                     rollDensityReference: rollDensityReference, maxDimension: maxDimension)
        }
    }

    func thumbnail(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, maxDimension: CGFloat,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioImage {
        try await FilmEdgeRenderContext.$source.withValue(filmEdgeSource) {
            StudioImage(try await pipeline.thumbnail(for: asset, colorLook: colorLook,
                                                     flatFieldProfile: flatFieldProfile,
                                                     rollDensityReference: rollDensityReference,
                                                     maxDimension: maxDimension))
        }
    }

    func preview(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        forceAnalysis: Bool
    ) async throws -> StudioFrame<StudioImage> {
        let result = try await pipeline.preview(
            for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, maxDimension: maxDimension,
            forceAnalysis: forceAnalysis
        )
        return .init(image: StudioImage(result.image), thumbnail: StudioImage(result.thumbnail),
                     histogram: result.histogram, filmBase: result.filmBase, analysis: result.analysis,
                     sourceIdentity: result.sourceIdentity, missingStep: result.missingStep, crop: result.crop)
    }

    func preview(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        forceAnalysis: Bool,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioFrame<StudioImage> {
        try await FilmEdgeRenderContext.$source.withValue(filmEdgeSource) {
            try await preview(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                              rollDensityReference: rollDensityReference, maxDimension: maxDimension,
                              forceAnalysis: forceAnalysis)
        }
    }

    func detailPreview(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        allowFallback: Bool
    ) async throws -> StudioImage {
        StudioImage(try await pipeline.detailPreview(
            for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, maxDimension: maxDimension,
            allowFallback: allowFallback
        ))
    }

    func detailRegion(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        rect: CGRect?,
        allowFallback: Bool
    ) async throws -> StudioDetailRegion<StudioImage> {
        let result = try await pipeline.detailRegion(
            for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, maxDimension: maxDimension, rect: rect,
            allowFallback: allowFallback
        )
        return .init(image: StudioImage(result.image), rect: result.rect, fullSize: result.fullSize,
                     targetLongEdge: result.targetLongEdge, sourceIdentity: result.sourceIdentity)
    }

    func detailRegion(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, maxDimension: CGFloat, rect: CGRect?,
        allowFallback: Bool, filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioDetailRegion<StudioImage> {
        try await FilmEdgeRenderContext.$source.withValue(filmEdgeSource) {
            try await detailRegion(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                                   rollDensityReference: rollDensityReference, maxDimension: maxDimension,
                                   rect: rect, allowFallback: allowFallback)
        }
    }

    func densityAnalysis(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile?,
        maxDimension: CGFloat
    ) async throws -> FilmAnalysis {
        try await pipeline.densityAnalysis(
            for: asset, flatFieldProfile: flatFieldProfile, maxDimension: maxDimension
        )
    }

    func sampleNeutralWhiteBalance(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        sampleRadius: Double,
        maxDimension: CGFloat
    ) async throws -> NeutralWhiteBalance {
        try await pipeline.sampleNeutralWhiteBalance(
            for: asset, at: point, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, sampleRadius: sampleRadius,
            maxDimension: maxDimension
        )
    }

    func sampleDensityReference(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?,
        sampleRadius: Double,
        maxDimension: CGFloat
    ) async throws -> DensityReference {
        try await pipeline.sampleDensityReference(
            for: asset, at: point, flatFieldProfile: flatFieldProfile, sampleRadius: sampleRadius,
            maxDimension: maxDimension
        )
    }

    func sampleLinearPatches(
        for asset: FilmAsset,
        at centers: [NormalizedPoint],
        matching analysisSource: PreviewSourceIdentity,
        flatFieldProfile: FlatFieldProfile?,
        spacingFraction: Double,
        maxDimension: CGFloat
    ) async throws -> (samples: [RGBValue], flatFieldRevision: UUID?) {
        try await pipeline.sampleLinearPatches(
            for: asset, at: centers, matching: analysisSource, flatFieldProfile: flatFieldProfile,
            spacingFraction: spacingFraction, maxDimension: maxDimension
        )
    }

    func scanMap(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, longEdge: Int) async throws -> ScanMap {
        try await pipeline.scanMap(for: asset, flatFieldProfile: flatFieldProfile, longEdge: longEdge)
    }

    func makeFlatFieldProfile(from url: URL) async throws -> FlatFieldProfile {
        try await pipeline.makeFlatFieldProfile(from: url)
    }

    func validateFlatFieldProfile(
        _ profile: FlatFieldProfile,
        for sources: Set<FlatFieldSource>,
        materializationDimension: CGFloat
    ) async throws {
        try await pipeline.validateFlatFieldProfile(
            profile, for: sources, materializationDimension: materializationDimension
        )
    }

    func analyzeFilmStrip(
        for asset: FilmAsset,
        batchSources: [FilmAsset],
        flatFieldProfile: FlatFieldProfile?,
        previewMaxDimension: CGFloat,
        analysisMaxDimension: Int
    ) async throws -> StudioStripPreview<StudioImage> {
        let result = try await pipeline.analyzeFilmStrip(
            for: asset, batchSources: batchSources, flatFieldProfile: flatFieldProfile,
            previewMaxDimension: previewMaxDimension, analysisMaxDimension: analysisMaxDimension
        )
        return .init(image: StudioImage(result.image), segmentation: result.segmentation,
                     rawCoordinates: result.rawCoordinates)
    }

    func export(
        asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        to destination: URL,
        recipe: ExportRecipe,
        metadata: ExportMetadata?
    ) async throws -> Bool {
        try await pipeline.export(
            asset: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference, to: destination, recipe: recipe,
            metadata: metadata
        )
    }

    func export(
        asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, to destination: URL, recipe: ExportRecipe,
        metadata: ExportMetadata?, filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> Bool {
        try await FilmEdgeRenderContext.$source.withValue(filmEdgeSource) {
            try await export(asset: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                             rollDensityReference: rollDensityReference, to: destination,
                             recipe: recipe, metadata: metadata)
        }
    }

    func suggestHealSource(
        for asset: FilmAsset,
        spot: HealSpot,
        otherSpots: [HealSpot],
        flatFieldProfile: FlatFieldProfile?,
        allowedArea: NormalizedRect?
    ) async throws -> NormalizedPoint? {
        try await pipeline.suggestHealSource(
            for: asset, spot: spot, otherSpots: otherSpots, flatFieldProfile: flatFieldProfile,
            allowedArea: allowedArea
        )
    }

    func detectDust(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile?,
        sensitivity: Double,
        searchArea: NormalizedRect?,
        existing: [HealSpot],
        maxDimension: CGFloat
    ) async throws -> DustDetectionResult {
        try await pipeline.detectDust(
            for: asset, flatFieldProfile: flatFieldProfile, sensitivity: sensitivity,
            searchArea: searchArea, existing: existing, maxDimension: maxDimension
        )
    }

    func stitchShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> StitchShot {
        try await pipeline.stitchShot(for: asset, flatFieldProfile: flatFieldProfile, in: file)
    }

    func mayHaveInfraredChannel(_ asset: FilmAsset) async -> Bool {
        await pipeline.mayHaveInfraredChannel(asset)
    }
}
