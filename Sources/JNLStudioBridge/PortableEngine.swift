import Foundation
import JNLCore
import JNLRender
import JNLStudio

/// Decoders return top-first, unassociated linear sRGB. IR is a separate plane.
/// A nil dimension requires native resolution. Metadata always describes the original.
package protocol ScanDecoder: Sendable {
    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan
}

/// A decoder with a header-only path can import a roll without demosaicing it.
package protocol ScanHeaderReader: ScanDecoder {
    func metadata(for url: URL) throws -> ImageMetadata
}

package struct DecodedScan: Sendable {
    package let image: LinearImage
    package let metadata: ImageMetadata
    package let input: HealInput

    package init(_ image: LinearImage, metadata: ImageMetadata, input: HealInput = .scan) {
        self.image = image
        self.metadata = metadata
        self.input = input
    }
}

/// The queue has exclusively created the file. Write into it without replacing
/// its identity. Throw on failure, return false only for lost metadata.
package protocol ScanExporter: Sendable {
    func export(_ request: RenderRequest, to file: URL, recipe: ExportRecipe,
                metadata: ExportMetadata?, sourceURL: URL) throws -> Bool
}

/// Portable row consumers share this implementation. A native streaming
/// exporter may own the row loop and need the original file to copy EXIF.
package protocol ScanEncoder: ScanExporter {
    func encode(to file: URL, recipe: ExportRecipe, metadata: ExportMetadata?,
                rows: (_ consume: (Int, RenderedPixels) throws -> Void) throws -> Void) throws -> Bool
}

package extension ScanEncoder {
    func export(_ request: RenderRequest, to file: URL, recipe: ExportRecipe,
                metadata: ExportMetadata?, sourceURL: URL) throws -> Bool {
        try encode(to: file, recipe: recipe, metadata: metadata) { consume in
            try Renderer.streamExport(request, consume)
        }
    }
}

/// A single resident scan per lane bounds memory across long rolls. Checking
/// the open file identity also invalidates cached bytes after in-place edits.
private actor ScanCache {
    let decoder: any ScanDecoder
    private var current: (PreviewSourceIdentity, DecodedScan)?
    init(_ decoder: any ScanDecoder) { self.decoder = decoder }

    func metadata(for url: URL) throws -> ImageMetadata {
        try Task.checkCancellation()
        if let reader = decoder as? any ScanHeaderReader { return try reader.metadata(for: url) }
        return try read(FilmAsset(url: url)).metadata
    }

    func read(_ asset: FilmAsset) throws -> DecodedScan {
        try Task.checkCancellation()
        guard let key = PreviewSourceIdentity(asset) else { throw ImagePipelineError.unsupportedImage(asset.url) }
        if let (old, scan) = current, old.url == key.url, old.orientation == key.orientation,
           old.device == key.device, old.inode == key.inode, old.size == key.size,
           old.changed == key.changed, old.modified == key.modified { return scan }
        current = nil
        let scan = try decoder.decode(asset.url, orientation: asset.rawSourceOrientation, maxDimension: nil)
        guard PreviewSourceIdentity(asset) == key else { throw ImagePipelineError.colorCheckerPreviewChanged }
        current = (key, scan)
        return scan
    }

    func request(_ asset: FilmAsset, _ flat: FlatFieldProfile? = nil, _ look: ColorLook? = nil,
                 _ reference: RollDensityReference? = nil, _ target: RenderTarget = .preview(longEdge: 1800))
        throws -> RenderRequest {
        let scan = try read(asset)
        try Task.checkCancellation()
        var input = RenderRequest(source: scan.image, adjustments: asset.adjustments,
                                  isConverted: asset.isConverted, analysis: asset.filmAnalysis, target: target)
        input.sourceCrop = asset.sourceCrop
        input.sourceAssetID = asset.id
        input.colorLook = look?.cube
        input.flatField = flat
        input.rollReference = reference
        input.scanSession = scan.metadata.densityScanSession
        input.captureSignature = scan.metadata.flatFieldCaptureSignature
        input.nativePixelWidth = scan.metadata.pixelWidth
        input.nativePixelHeight = scan.metadata.pixelHeight
        if case .raw(let lensCorrection, _) = scan.input {
            input.rawSourceOrientation = asset.rawSourceOrientation
            input.rawOrientationFlag = scan.metadata.sourceOrientation
            // Native dimensions in a flat-field signature follow EXIF, even
            // when the cached pixels are in sensor orientation.
            if (5...8).contains(scan.metadata.sourceOrientation) {
                input.nativePixelWidth = scan.metadata.pixelHeight
                input.nativePixelHeight = scan.metadata.pixelWidth
            }
            let preview = if case .export = target { false } else { true }
            input.healInput = .raw(lensCorrection: lensCorrection, preview: preview)
        }
        return input
    }

    // Do not let every tile of a newly visible contact sheet hold its own
    // decoded negative. Serialize decode and rasterization in this lane.
    func thumbnail(_ asset: FilmAsset, _ flat: FlatFieldProfile?, _ look: ColorLook?,
                   _ reference: RollDensityReference?, _ edge: Int) throws -> StudioThumbnail<StudioImage> {
        let frame = try Renderer.render(request(asset, flat, look, reference, .thumbnail(longEdge: edge)))
        return .init(image: frame.image.studioImage, analysis: frame.info.analysis, missingStep: frame.info.missingStep)
    }
}

extension RenderedPixels {
    var studioImage: StudioImage { StudioImage(width: width, height: height, storage: self) }
}

package final class PortableEngine: StudioImageEngine {
    private let cache: ScanCache
    private let thumbnails: ScanCache
    private let encoder: any ScanExporter

    package init(decoder: any ScanDecoder, encoder: any ScanExporter) {
        cache = ScanCache(decoder)
        thumbnails = ScanCache(decoder)
        self.encoder = encoder
    }

    package func metadata(for url: URL) async -> ImageMetadata {
        // Import keeps unreadable and offline links. The throwing raster
        // request later supplies the actual decoder error to the inspector.
        (try? await cache.metadata(for: url)) ?? ImageMetadata()
    }

    func request(_ asset: FilmAsset, _ flat: FlatFieldProfile? = nil, _ look: ColorLook? = nil,
                 _ reference: RollDensityReference? = nil, _ target: RenderTarget = .preview(longEdge: 1800))
        async throws -> RenderRequest {
        try await cache.request(asset, flat, look, reference, target)
    }

    package func interactive(_ asset: FilmAsset, _ flat: FlatFieldProfile?, _ look: ColorLook?,
                     _ reference: RollDensityReference?) async throws -> StudioImage {
        let input = try await request(asset, flat, look, reference, .thumbnail(longEdge: 320))
        return try Renderer.interactive(input).studioImage
    }

    package func thumbnail(for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                           rollDensityReference: RollDensityReference?, maxDimension: CGFloat) async throws -> StudioImage {
        try await thumbnailFrame(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                                 rollDensityReference: rollDensityReference, maxDimension: maxDimension).image
    }

    package func thumbnailFrame(for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                                rollDensityReference: RollDensityReference?, maxDimension: CGFloat)
        async throws -> StudioThumbnail<StudioImage> {
        let lane = maxDimension <= 240 ? thumbnails : cache
        return try await lane.thumbnail(asset, flatFieldProfile, colorLook, rollDensityReference, Int(maxDimension))
    }

    package func preview(for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                         rollDensityReference: RollDensityReference?, maxDimension: CGFloat, forceAnalysis: Bool)
        async throws -> StudioFrame<StudioImage> {
        let identity = PreviewSourceIdentity(asset)
        var input = try await request(asset, flatFieldProfile, colorLook, rollDensityReference,
                                      .preview(longEdge: Int(maxDimension)))
        input.forceAnalysis = forceAnalysis
        let frame = try Renderer.render(input)
        guard let histogram = frame.histogram, let thumbnail = frame.thumbnail,
              identity == PreviewSourceIdentity(asset) else { throw ImagePipelineError.renderFailed }
        return .init(image: frame.image.studioImage, thumbnail: thumbnail.studioImage,
                     histogram: .init(red: histogram.red, green: histogram.green, blue: histogram.blue),
                     filmBase: frame.info.analysis?.filmBase ?? .fallback, analysis: frame.info.analysis,
                     sourceIdentity: identity, missingStep: frame.info.missingStep, crop: frame.info.crop)
    }

    package func detailPreview(for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                               rollDensityReference: RollDensityReference?, maxDimension: CGFloat, allowFallback: Bool)
        async throws -> StudioImage {
        try await detailRegion(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                               rollDensityReference: rollDensityReference, maxDimension: maxDimension, rect: nil,
                               allowFallback: allowFallback).image
    }

    package func detailRegion(for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                              rollDensityReference: RollDensityReference?, maxDimension: CGFloat,
                              rect: CGRect?, allowFallback: Bool) async throws -> StudioDetailRegion<StudioImage> {
        let identity = PreviewSourceIdentity(asset)
        let region = rect.map { RenderRect(x: Double($0.origin.x), y: Double($0.origin.y),
                                          width: Double($0.size.width), height: Double($0.size.height)) }
        var input = try await request(asset, flatFieldProfile, colorLook, rollDensityReference,
                                      .detail(longEdge: Double(maxDimension), rect: region))
        input.allowDetailFallback = allowFallback
        let frame = try Renderer.render(input)
        let r = frame.info.rect, size = frame.info.fullSize
        guard identity == PreviewSourceIdentity(asset) else { throw ImagePipelineError.colorCheckerPreviewChanged }
        return .init(image: frame.image.studioImage,
                     rect: CGRect(origin: CGPoint(x: CGFloat(r.x), y: CGFloat(r.y)), size: CGSize(width: CGFloat(r.width), height: CGFloat(r.height))),
                     fullSize: CGSize(width: CGFloat(size.width), height: CGFloat(size.height)),
                     targetLongEdge: CGFloat(frame.info.targetLongEdge), sourceIdentity: identity)
    }

    package func densityAnalysis(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, maxDimension: CGFloat)
        async throws -> FilmAnalysis {
        try await Renderer.analyze(request(asset, flatFieldProfile))
    }

    package func sampleNeutralWhiteBalance(for asset: FilmAsset, at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?, rollDensityReference: RollDensityReference?, sampleRadius: Double,
        maxDimension: CGFloat) async throws -> NeutralWhiteBalance {
        try await Renderer.sampleNeutralWhiteBalance(request(asset, flatFieldProfile, nil, rollDensityReference),
                                                       at: point, sampleRadius: sampleRadius)
    }

    package func sampleDensityReference(for asset: FilmAsset, at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?, sampleRadius: Double, maxDimension: CGFloat) async throws -> DensityReference {
        try await Renderer.sampleDensityReference(request(asset, flatFieldProfile), at: point, sampleRadius: sampleRadius)
    }

    package func sampleLinearPatches(for asset: FilmAsset, at centers: [NormalizedPoint],
        matching analysisSource: PreviewSourceIdentity, flatFieldProfile: FlatFieldProfile?,
        spacingFraction: Double, maxDimension: CGFloat) async throws -> (samples: [RGBValue], flatFieldRevision: UUID?) {
        guard PreviewSourceIdentity(asset) == analysisSource else { throw ImagePipelineError.colorCheckerPreviewChanged }
        let result = try await Renderer.sampleLinearPatches(request(asset, flatFieldProfile),
                                                           at: centers, spacingFraction: spacingFraction)
        guard PreviewSourceIdentity(asset) == analysisSource else { throw ImagePipelineError.colorCheckerPreviewChanged }
        return result
    }

    package func makeFlatFieldProfile(from url: URL) async throws -> FlatFieldProfile {
        try await Renderer.makeFlatFieldProfile(request(FilmAsset(url: url)), filename: url.lastPathComponent)
    }

    package func validateFlatFieldProfile(_ profile: FlatFieldProfile, for sources: Set<FlatFieldSource>,
                                          materializationDimension: CGFloat) async throws {
        guard !sources.isEmpty else { throw ImagePipelineError.incompatibleFlatFieldReference }
        for source in sources {
            let asset = FilmAsset(url: source.url, rawSourceOrientation: source.rawSourceOrientation)
            try await Renderer.validateFlatFieldProfile(profile, for: [request(asset)])
        }
    }

    package func analyzeFilmStrip(for asset: FilmAsset, batchSources: [FilmAsset], flatFieldProfile: FlatFieldProfile?,
                                  previewMaxDimension: CGFloat, analysisMaxDimension: Int)
        async throws -> StudioStripPreview<StudioImage> {
        let frame = try await Renderer.analyzeFilmStrip(request(asset, flatFieldProfile),
            previewLongEdge: Int(previewMaxDimension), analysisLongEdge: analysisMaxDimension)
        var coordinates = [UUID: FilmStripRAWCoordinates]()
        coordinates[asset.id] = frame.rawCoordinates
        for other in batchSources where other.rawSourceOrientation != nil {
            coordinates[other.id] = try await request(other).filmStripCoordinates()
        }
        return .init(image: frame.image.studioImage, segmentation: frame.segmentation, rawCoordinates: coordinates)
    }

    package func export(asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                        rollDensityReference: RollDensityReference?, to destination: URL, recipe: ExportRecipe,
                        metadata: ExportMetadata?) async throws -> Bool {
        let settings = recipe.normalized
        let input = try await request(asset, flatFieldProfile, colorLook, rollDensityReference, .export(settings))
        return try encoder.export(input, to: destination, recipe: settings, metadata: metadata, sourceURL: asset.url)
    }

    package func suggestHealSource(for asset: FilmAsset, spot: HealSpot, otherSpots: [HealSpot],
        flatFieldProfile: FlatFieldProfile?, allowedArea: NormalizedRect?) async throws -> NormalizedPoint? {
        try await Renderer.suggestHealSource(request(asset, flatFieldProfile), spot: spot,
                                             otherSpots: otherSpots, allowedArea: allowedArea)
    }

    package func detectDust(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, sensitivity: Double,
        searchArea: NormalizedRect?, existing: [HealSpot], maxDimension: CGFloat) async throws -> DustDetectionResult {
        try await Renderer.detectDust(request(asset, flatFieldProfile), sensitivity: sensitivity,
                                      searchArea: searchArea, existing: existing, maxDimension: Int(maxDimension))
    }

    package func mayHaveInfraredChannel(_ asset: FilmAsset) async -> Bool {
        await metadata(for: asset.url).mayHaveInfraredChannel
    }
}
