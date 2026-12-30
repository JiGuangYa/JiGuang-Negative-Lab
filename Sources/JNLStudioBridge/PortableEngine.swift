import Foundation
import JNLCore
import JNLRender
import JNLStudio

/// Decoders return top-first, unassociated linear sRGB. IR is a separate plane.
/// A nil dimension requires native resolution. Metadata always describes the original.
package protocol ScanDecoder: Sendable {
    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan
    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?,
                legacyDNGPreview: Bool) throws -> DecodedScan
    /// The most pixels a scan may have, if there is a limit.
    var largestScan: Int? { get }
}

package extension ScanDecoder {
    var largestScan: Int? { nil }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?,
                legacyDNGPreview: Bool) throws -> DecodedScan {
        try decode(url, orientation: orientation, maxDimension: maxDimension)
    }
}

/// A decoder with a header-only path can import a roll without demosaicing it.
package protocol ScanHeaderReader: ScanDecoder {
    func metadata(for url: URL) throws -> ImageMetadata
}

/// Native-size top-first JPEG rectangle, using its embedded profile.
package protocol ExportProofDecoder: ScanDecoder {
    func proof(_ jpeg: Data, x: Double, y: Double) throws -> (ExportProofCrop, LinearImage)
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
    func writeSequence(_ pixels: SequencePixels, to file: URL, recipe: ExportRecipe) throws
    /// A baseline picture; profile and resolution are added afterwards.
    func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data
}

package extension ScanExporter {
    func writeSequence(_ pixels: SequencePixels, to file: URL, recipe: ExportRecipe) throws {
        guard let target = self as? any ScanEncoder else { throw RenderError.invalidSettings }
        _ = try target.encode(to: file, recipe: recipe, metadata: nil) { consume in
            for y in stride(from: 0, to: pixels.height, by: 64) {
                try Task.checkCancellation()
                try consume(y, RenderedPixels(pixels, colorSpace: recipe.colorSpace, rows: y..<min(y + 64, pixels.height)))
            }
        }
    }

    func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data { throw RenderError.invalidSettings }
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
        let output = recipe.forOutput(request.adjustments, isConverted: request.isConverted && !request.isSlide, hasColorLook: request.colorLook != nil)
        var input = request
        input.target = .export(output)
        if output.isLinearDNG {
            return try LinearDNG.write(to: file, source: sourceURL, recipe: output, metadata: metadata) { append in
                try Renderer.streamExport(input) { y, tile in
                    try append(y, tile.width, tile.height, tile.data)
                }
            }
        }
        return try encode(to: file, recipe: output, metadata: metadata) { consume in
            try Renderer.streamExport(input, consume)
        }
    }
}

/// A single resident scan per lane bounds memory across long rolls. Checking
/// the open file identity also invalidates cached bytes after in-place edits.
private actor ScanCache {
    let decoder: any ScanDecoder
    private var current: (key: PreviewSourceIdentity, limit: Int?, scan: DecodedScan)?
    init(_ decoder: any ScanDecoder) { self.decoder = decoder }

    func metadata(for url: URL) throws -> ImageMetadata {
        try Task.checkCancellation()
        if let current, current.key.url == url,
           let key = PreviewSourceIdentity(FilmAsset(url: url, rawSourceOrientation: current.key.orientation)),
           matches(key) { return current.scan.metadata }
        if let reader = decoder as? any ScanHeaderReader { return try reader.metadata(for: url) }
        return try read(FilmAsset(url: url), edge: 240).metadata
    }

    private func matches(_ key: PreviewSourceIdentity) -> Bool {
        guard let old = current?.key else { return false }
        return old.url == key.url && old.orientation == key.orientation && old.device == key.device
            && old.inode == key.inode && old.size == key.size && old.changed == key.changed && old.modified == key.modified
    }

    // Scale the entire sensor for the displayed portion. A six-frame strip
    // must still deliver a full preview of each virtual frame. The header
    // stays in sensor axes even when camera orientation turns the output.
    private func decodeLimit(_ edge: Int, asset: FilmAsset) throws -> Int? {
        let raw = StudioGeometry.isRAW(asset.url)
        let pictureCrop = asset.adjustments.crop != nil || asset.adjustments.hasGeometryCorrection ||
            (asset.isConverted && !asset.adjustments.preserveSprockets)
        guard asset.sourceCrop != nil || (!raw && pictureCrop) else { return edge }
        let header: ImageMetadata
        if let current { header = current.scan.metadata }
        else if let reader = decoder as? any ScanHeaderReader { header = try reader.metadata(for: asset.url) }
        else { return nil }
        let source = max(header.pixelWidth, header.pixelHeight)
        let longest: Double
        if raw {
            // CIRAW scales before measurement. Only the virtual frame can
            // affect that scale, never an aperture or later picture edit.
            guard let frame = asset.sourceCrop?.clamped(), frame.width > 0, frame.height > 0 else { return edge }
            longest = max(Double(header.pixelWidth) * frame.width, Double(header.pixelHeight) * frame.height)
        } else {
            let size = StudioGeometry.detailPixelSize(metadata: header.oriented(for: asset), asset: asset)
            longest = Double(max(size.width, size.height))
        }
        let fraction = Double(edge) / max(1, longest)
        return fraction >= 1 ? nil : Int(ceil(Double(source) * fraction))
    }

    private func read(_ asset: FilmAsset, edge: Int?, draft: Bool = false, retain: Bool = true) throws -> DecodedScan {
        try Task.checkCancellation()
        guard let key = PreviewSourceIdentity(asset) else { throw ImagePipelineError.unsupportedImage(asset.url) }
        if !matches(key) || current?.key.legacyDNGPreview != key.legacyDNGPreview { current = nil }
        // A draft only lives for a gesture. Never evict a settled preview
        // for a 320 px drag, or accept draft pixels for the refinement.
        if draft, let current { return current.scan }
        let limit = try edge.flatMap { try decodeLimit($0, asset: asset) }
        if let current, current.limit == limit { return current.scan }
        current = nil
        let scan = try decoder.decode(asset.url, orientation: asset.rawSourceOrientation, maxDimension: limit,
                                      legacyDNGPreview: key.legacyDNGPreview)
        guard PreviewSourceIdentity(asset) == key else { throw ImagePipelineError.colorCheckerPreviewChanged }
        let bytes = scan.image.pixels.count * 16 + (scan.image.infrared?.count ?? 0) * 4
        if retain && bytes <= 512 * 1024 * 1024 { current = (key, limit, scan) }
        return scan
    }

    func request(_ asset: FilmAsset, _ flat: FlatFieldProfile? = nil, _ look: ColorLook? = nil,
                 _ reference: RollDensityReference? = nil, _ target: RenderTarget? = nil,
                 forceAnalysis: Bool = false, draft: Bool = false, keeping: Bool = true) throws -> RenderRequest {
        let edge: Int?
        var retain = keeping
        switch target {
        case .thumbnail(let n), .preview(let n): edge = n
        case .export: edge = nil; retain = false
        case .detail, nil: edge = nil
        }
        var measured = asset
        let revision = flat?.upgradedFromMirroredRows().effectiveRenderRevision
        // ImagePipeline reads scanner aperture (128x96) and density
        // (256x192) from the untouched linear source. WIC Fant filters
        // encoded samples, so its display raster cannot feed analysis.
        // CIRAW, by contrast, scales before measurement at the target edge.
        let needsMeasurement = asset.isConverted && (forceAnalysis || !Renderer.canReuse(
            asset.filmAnalysis, adjustments: asset.adjustments, revision: revision, reference: reference))
        let measureScanner = edge != nil && needsMeasurement && !StudioGeometry.isRAW(asset.url)
        let identity = measureScanner ? PreviewSourceIdentity(asset) : nil
        if measureScanner {
            let native = try request(asset, flat, look, reference, keeping: keeping)
            measured.filmAnalysis = try Renderer.analyze(native)
        }
        let scan = try read(measured, edge: edge, draft: draft && !measureScanner, retain: retain)
        if measureScanner && identity != PreviewSourceIdentity(asset) { throw ImagePipelineError.colorCheckerPreviewChanged }
        try Task.checkCancellation()
        var input = RenderRequest(source: scan.image, adjustments: asset.adjustments,
                                  isConverted: asset.isConverted, analysis: measured.filmAnalysis,
                                  target: target ?? .preview(longEdge: 1800))
        input.isSlide = asset.isSlide == true
        input.forceAnalysis = forceAnalysis && !measureScanner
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

    /// What was measured for a development that needs more than the photo's
    /// own analysis, such as a density preset on a photo from the old method.
    private var measured: (key: PreviewSourceIdentity, asset: UUID, analysis: FilmAnalysis)?

    /// Never decodes again while the scan of the photo in view is here.
    func variant(_ asset: FilmAsset, _ flat: FlatFieldProfile?, _ look: ColorLook?, _ reference: RollDensityReference?,
                 source: Int, _ edge: Int) throws -> RenderRequest {
        var asset = asset
        let revision = flat?.upgradedFromMirroredRows().effectiveRenderRevision
        func reuses(_ analysis: FilmAnalysis?) -> Bool {
            Renderer.canReuse(analysis, adjustments: asset.adjustments, revision: revision, reference: reference)
        }
        if asset.isConverted, !reuses(asset.filmAnalysis), let measured, measured.asset == asset.id,
           measured.key == PreviewSourceIdentity(asset), reuses(measured.analysis) {
            asset.filmAnalysis = measured.analysis
        }
        var input = try request(asset, flat, look, reference, .preview(longEdge: source), draft: true)
        if asset.isConverted, !reuses(asset.filmAnalysis), let key = PreviewSourceIdentity(asset) {
            let analysis = try input.analysis.flatMap { reuses($0) ? $0 : nil } ?? Renderer.analyze(input)
            input.analysis = analysis
            measured = (key, asset.id, analysis)
        }
        input.target = .thumbnail(longEdge: edge)
        return input
    }

    func releaseVariants() { measured = nil }

    // Do not let every tile of a newly visible contact sheet hold its own
    // decoded negative. Serialize decode and rasterization in this lane.
    func thumbnail(_ asset: FilmAsset, _ flat: FlatFieldProfile?, _ look: ColorLook?,
                   _ reference: RollDensityReference?, _ edge: Int, keeping: Bool = true) throws -> StudioThumbnail<StudioImage> {
        let frame = try Renderer.render(request(asset, flat, look, reference, .thumbnail(longEdge: edge), keeping: keeping))
        return .init(image: frame.image.studioImage, analysis: frame.info.analysis, missingStep: frame.info.missingStep)
    }
}

extension RenderedPixels {
    var studioImage: StudioImage { StudioImage(width: width, height: height, storage: self) }
}

package final class PortableEngine: SequenceEngine {
    private let cache: ScanCache
    private let thumbnails: ScanCache
    private let encoder: any ScanExporter
    private let proofDecoder: (any ExportProofDecoder)?
    private let text: (any TextRasterizer)?
    private let softProofAdapter: (any StudioSoftProofAdapter)?
    package let largestScan: Int?

    package init(decoder: any ScanDecoder, encoder: any ScanExporter, text: (any TextRasterizer)? = nil,
                 softProofAdapter: (any StudioSoftProofAdapter)? = nil) {
        self.text = text
        self.softProofAdapter = softProofAdapter
        largestScan = decoder.largestScan
        cache = ScanCache(decoder)
        thumbnails = ScanCache(decoder)
        self.encoder = encoder
        proofDecoder = decoder as? any ExportProofDecoder
    }

    package func softProof(
        _ image: StudioImage, profile: Data, intent: SoftProofIntent, gamutWarning: Bool
    ) throws -> StudioImage {
        guard let softProofAdapter else { throw SoftProofError.unsupportedAdapter }
        return try softProofAdapter.render(image, profile: profile, intent: intent, gamutWarning: gamutWarning)
    }

    package func measureFilmEdgeSource(
        for asset: FilmAsset, aperture: NormalizedRect, format: FilmEdgeFormat,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> FilmEdgeDetector.SourceMeasurement {
        let request = try await cache.request(asset, nil, nil, nil, nil, keeping: false)
        try Task.checkCancellation()
        let image = request.source
        progress(0.6)
        return try image.pixels.withUnsafeBytes { bytes in
            try FilmEdgeDetector.measureSource(
                buffer: bytes.bindMemory(to: Float.self), width: image.width, height: image.height,
                aperture: aperture, assetID: asset.id, fingerprint: asset.filmEdgeFingerprint,
                isSlide: asset.isSlide == true, format: format
            )
        }
    }

    package func metadata(for url: URL) async -> ImageMetadata {
        // Import keeps unreadable and offline links. The throwing raster
        // request later supplies the actual decoder error to the inspector.
        (try? await cache.metadata(for: url)) ?? ImageMetadata()
    }

    func request(_ asset: FilmAsset, _ flat: FlatFieldProfile? = nil, _ look: ColorLook? = nil,
                 _ reference: RollDensityReference? = nil, _ target: RenderTarget? = nil)
        async throws -> RenderRequest {
        try await cache.request(asset, flat, look, reference, target)
    }

    package var typesetter: (any TextRasterizer)? { text }

    package func raster(_ image: StudioImage) throws -> PrintRaster {
        guard let pixels = image.storage as? RenderedPixels else { throw ImagePipelineError.renderFailed }
        return try pixels.raster()
    }

    package func image(_ raster: PrintRaster) throws -> StudioImage {
        RenderedPixels(raster).studioImage
    }

    package func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data {
        try encoder.jpeg(raster, quality: quality)
    }

    /// The export sheet shows a small copy of the finished file.
    func framed(_ image: StudioImage, _ frame: ExportFrame, _ lines: [FrameCaptionLine]) throws -> StudioImage {
        guard let picture = image.storage as? RenderedPixels else { throw ImagePipelineError.renderFailed }
        return try picture.framed(frame.normalized, lines: lines, text: text).studioImage
    }

    package func interactive(_ asset: FilmAsset, _ flat: FlatFieldProfile?, _ look: ColorLook?,
                     _ reference: RollDensityReference?) async throws -> StudioImage {
        let input = try await cache.request(asset, flat, look, reference, .thumbnail(longEdge: 320), draft: true)
        return try Renderer.interactive(input).studioImage
    }

    package func variant(for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                         rollDensityReference: RollDensityReference?, sourceDimension: CGFloat, maxDimension: CGFloat)
        async throws -> StudioImage {
        let input = try await cache.variant(asset, flatFieldProfile, colorLook, rollDensityReference,
                                            source: Int(sourceDimension), Int(maxDimension))
        try Task.checkCancellation()
        return try Renderer.render(input).image.studioImage
    }

    package func releaseVariants() async { await cache.releaseVariants() }

    package func thumbnail(for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                           rollDensityReference: RollDensityReference?, maxDimension: CGFloat) async throws -> StudioImage {
        try await thumbnailFrame(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                                 rollDensityReference: rollDensityReference, maxDimension: maxDimension).image
    }

    package func page(for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                      rollDensityReference: RollDensityReference?, maxDimension: CGFloat) async throws -> StudioImage {
        try await cache.thumbnail(asset, flatFieldProfile, colorLook, rollDensityReference, Int(maxDimension), keeping: false).image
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
        let input = try await cache.request(asset, flatFieldProfile, colorLook, rollDensityReference,
                                            .preview(longEdge: Int(maxDimension)), forceAnalysis: forceAnalysis)
        PreviewTrace.record("raster start \(maxDimension)")
        let frame = try Renderer.render(input)
        PreviewTrace.record("raster end")
        guard let histogram = frame.histogram, let thumbnail = frame.thumbnail,
              identity == PreviewSourceIdentity(asset) else { throw ImagePipelineError.renderFailed }
        return .init(image: frame.image.studioImage, thumbnail: thumbnail.studioImage,
                     histogram: .init(red: histogram.red, green: histogram.green, blue: histogram.blue,
                                      clipping: histogram.clipping),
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

    // ImagePipeline.preparedSource scales the RAW before density, patch
    // sampling and dust detection. A scanner's measurement stays native
    // until the linear resampling in JNLRender.
    private func measurement(_ asset: FilmAsset, _ flat: FlatFieldProfile?, _ maxDimension: CGFloat,
                             reference: RollDensityReference? = nil) async throws -> RenderRequest {
        let target: RenderTarget? = StudioGeometry.isRAW(asset.url) ? .preview(longEdge: Int(maxDimension)) : nil
        return try await request(asset, flat, nil, reference, target)
    }

    package func densityAnalysis(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, maxDimension: CGFloat)
        async throws -> FilmAnalysis {
        try await Renderer.analyze(measurement(asset, flatFieldProfile, maxDimension))
    }

    package func sampleNeutralWhiteBalance(for asset: FilmAsset, at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?, rollDensityReference: RollDensityReference?, sampleRadius: Double,
        maxDimension: CGFloat) async throws -> NeutralWhiteBalance {
        let input = try await measurement(asset, flatFieldProfile, maxDimension, reference: rollDensityReference)
        return try Renderer.sampleNeutralWhiteBalance(input, at: point, sampleRadius: sampleRadius)
    }

    package func sampleDensityReference(for asset: FilmAsset, at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?, sampleRadius: Double, maxDimension: CGFloat) async throws -> DensityReference {
        try await Renderer.sampleDensityReference(measurement(asset, flatFieldProfile, maxDimension),
                                                  at: point, sampleRadius: sampleRadius)
    }

    package func sampleLinearPatches(for asset: FilmAsset, at centers: [NormalizedPoint],
        matching analysisSource: PreviewSourceIdentity, flatFieldProfile: FlatFieldProfile?,
        spacingFraction: Double, maxDimension: CGFloat) async throws -> (samples: [RGBValue], flatFieldRevision: UUID?) {
        guard PreviewSourceIdentity(asset) == analysisSource else { throw ImagePipelineError.colorCheckerPreviewChanged }
        let result = try await Renderer.sampleLinearPatches(measurement(asset, flatFieldProfile, maxDimension),
                                                           at: centers, spacingFraction: spacingFraction)
        guard PreviewSourceIdentity(asset) == analysisSource else { throw ImagePipelineError.colorCheckerPreviewChanged }
        return result
    }

    package func scanMap(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, longEdge: Int)
        async throws -> ScanMap {
        try await Renderer.scanMap(measurement(asset, flatFieldProfile, 2_400), longEdge: longEdge)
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
        for other in batchSources where StudioGeometry.isRAW(other.url) {
            coordinates[other.id] = try await request(other).filmStripCoordinates()
        }
        return .init(image: frame.image.studioImage, segmentation: frame.segmentation, rawCoordinates: coordinates)
    }

    package func readExportProof(_ jpeg: Data, x: Double, y: Double) throws -> (ExportProofCrop, StudioImage) {
        guard let proofDecoder else { throw ExportProofFailure.failed }
        let (crop, tile) = try proofDecoder.proof(jpeg, x: x, y: y)
        try Task.checkCancellation()
        return try (crop, RenderedPixels(exportProof: tile).studioImage)
    }

    package func export(asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
                        rollDensityReference: RollDensityReference?, to destination: URL, recipe: ExportRecipe,
                        metadata: ExportMetadata?) async throws -> Bool {
        if recipe.isNegativeMaster && !asset.canExportMaster { throw RenderError.invalidSettings }
        let settings = recipe.normalized
        var input = try await request(asset, flatFieldProfile, colorLook, rollDensityReference, .export(settings))
        input.frameLines = settings.captionLines(metadata)
        input.text = text
        return try encoder.export(input, to: destination, recipe: settings, metadata: metadata, sourceURL: asset.url)
    }

    package func sequenceFrame(_ input: SequenceInput, recipe: ExportRecipe) async throws -> SequencePixels {
        let request = try await request(input.asset, input.flat, input.look, input.reference, .export(recipe.normalized))
        let result = try Renderer.render(request)
        if let step = result.info.missingStep { throw ImagePipelineError.missingRenderStep(step) }
        let tile = result.image
        return try SequencePixels(width: tile.width, height: tile.height, depth: tile.bitDepth, data: tile.data)
    }

    package func sequenceColor(_ srgb: RGBValue, in space: ExportColorSpace) throws -> RGBValue {
        let rgb = SIMD3(RGBColor.decode(Float(srgb.red)), RGBColor.decode(Float(srgb.green)), RGBColor.decode(Float(srgb.blue)))
        let output = RGBColor.fromLinearSRGB(rgb, to: space)
        func encode(_ v: Float) -> Double { Double(RGBColor.encode(v, space: space)) }
        return RGBValue(red: encode(output.x), green: encode(output.y), blue: encode(output.z))
    }

    package func writeSequence(_ pixels: SequencePixels, to file: URL, recipe: ExportRecipe) async throws {
        try encoder.writeSequence(pixels, to: file, recipe: recipe)
    }

    package func stitchShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> StitchShot {
        let input = try await cache.request(asset, flatFieldProfile, keeping: false)
        return try Renderer.stitchShot(input, in: file)
    }

    package func exposureBracketShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> ExposureBracketShot {
        let input = try await cache.request(asset, flatFieldProfile, keeping: false)
        return try Renderer.exposureBracketShot(input, in: file)
    }

    package func lightPlane(for asset: FilmAsset, channel: Int, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> SameViewPlane {
        let input = try await cache.request(asset, flatFieldProfile, keeping: false)
        return try Renderer.lightPlane(input, channel: channel, in: file)
    }

    package func suggestHealSource(for asset: FilmAsset, spot: HealSpot, otherSpots: [HealSpot],
        flatFieldProfile: FlatFieldProfile?, allowedArea: NormalizedRect?) async throws -> NormalizedPoint? {
        try await Renderer.suggestHealSource(request(asset, flatFieldProfile), spot: spot,
                                             otherSpots: otherSpots, allowedArea: allowedArea)
    }

    package func detectDust(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, sensitivity: Double,
        searchArea: NormalizedRect?, existing: [HealSpot], maxDimension: CGFloat) async throws -> DustDetectionResult {
        try await Renderer.detectDust(measurement(asset, flatFieldProfile, maxDimension), sensitivity: sensitivity,
                                      searchArea: searchArea, existing: existing, maxDimension: Int(maxDimension))
    }

    package func mayHaveInfraredChannel(_ asset: FilmAsset) async -> Bool {
        await metadata(for: asset.url).mayHaveInfraredChannel
    }
}
