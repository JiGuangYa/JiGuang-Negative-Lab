import JNLStudio
import AppKit
@preconcurrency import ColorSync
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
struct CoreImageStudioEngine: SequenceEngine {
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

    /// macOS uses ColorSync for the proof transform. The source and output
    /// profiles are the image's display space, with the printer profile in a
    /// PCS-to-PCS stage. This keeps the transform identical to the reference
    /// ColorSync sequence used by the feasibility proof.
    func softProof(
        _ image: StudioImage, profile: Data, intent: SoftProofIntent, gamutWarning: Bool
    ) throws -> StudioImage {
        let source = image.cgImage
        guard let sourceSpace = source.colorSpace else { throw SoftProofError.transformUnavailable }
        let sourceName: CFString = sourceSpace.name == CGColorSpace.displayP3
            ? kColorSyncDisplayP3Profile!.takeUnretainedValue() : kColorSyncSRGBProfile!.takeUnretainedValue()
        guard let sourceProfile = ColorSyncProfileCreateWithName(sourceName)?.takeRetainedValue(),
              let proofProfile = ColorSyncProfileCreate(profile as CFData, nil)?.takeRetainedValue()
        else { throw SoftProofError.transformUnavailable }
        let intentKey: CFString = switch intent {
        case .perceptual: kColorSyncRenderingIntentPerceptual!.takeUnretainedValue()
        case .relativeColorimetric: kColorSyncRenderingIntentRelative!.takeUnretainedValue()
        case .saturation: kColorSyncRenderingIntentSaturation!.takeUnretainedValue()
        case .absoluteColorimetric: kColorSyncRenderingIntentAbsolute!.takeUnretainedValue()
        }
        let profileKey = kColorSyncProfile!.takeUnretainedValue()
        let intentProperty = kColorSyncRenderingIntent!.takeUnretainedValue()
        let tagKey = kColorSyncTransformTag!.takeUnretainedValue()
        let relativeIntent = kColorSyncRenderingIntentRelative!.takeUnretainedValue()
        func stage(_ profile: ColorSyncProfile, _ tag: CFString, _ intent: CFString) -> [CFString: Any] {
            [profileKey: profile, intentProperty: intent, tagKey: tag]
        }
        let deviceToPCS = kColorSyncTransformDeviceToPCS!.takeUnretainedValue()
        let pcsToPCS = kColorSyncTransformPCSToPCS!.takeUnretainedValue()
        let pcsToDevice = kColorSyncTransformPCSToDevice!.takeUnretainedValue()
        guard let transform = ColorSyncTransformCreate(
            [stage(sourceProfile, deviceToPCS, relativeIntent), stage(proofProfile, pcsToPCS, intentKey),
             stage(sourceProfile, pcsToDevice, relativeIntent)] as CFArray,
            nil
        )?.takeRetainedValue() else { throw SoftProofError.transformUnavailable }

        let width = source.width, height = source.height
        var input = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &input, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: sourceSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw SoftProofError.transformUnavailable
        }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        var output = [UInt8](repeating: 0, count: input.count)
        let layout = ColorSyncDataLayout(kColorSyncAlphaNoneSkipLast.rawValue)
        guard input.withUnsafeBytes({ src in
            output.withUnsafeMutableBytes { dst in
                ColorSyncTransformConvert(transform, width, height, dst.baseAddress,
                                          kColorSync8BitInteger, layout, width * 4,
                                          src.baseAddress, kColorSync8BitInteger, layout, width * 4, nil)
            }
        }) else { throw SoftProofError.transformUnavailable }

        if gamutWarning {
            let gamutTag = kColorSyncTransformGamutCheck!.takeUnretainedValue()
            if let gamut = ColorSyncTransformCreate(
                [stage(sourceProfile, deviceToPCS, relativeIntent), stage(proofProfile, pcsToPCS, intentKey),
                 stage(proofProfile, gamutTag, intentKey)] as CFArray,
                nil
            )?.takeRetainedValue() {
                var mask = [UInt8](repeating: 0, count: (width + 7) / 8 * height)
                let maskLayout = ColorSyncDataLayout(kColorSyncAlphaNone.rawValue)
                let ok = input.withUnsafeBytes { src in
                    mask.withUnsafeMutableBytes { dst in
                        ColorSyncTransformConvert(gamut, width, height, dst.baseAddress,
                                                  kColorSync1BitGamut, maskLayout, (width + 7) / 8,
                                                  src.baseAddress, kColorSync8BitInteger, layout, width * 4, nil)
                    }
                }
                if ok {
                    var found = false
                    for y in 0..<height {
                        for x in 0..<width where mask[y * ((width + 7) / 8) + x / 8] & (0x80 >> (x & 7)) != 0 {
                            found = true
                            let i = (y * width + x) * 4
                            output[i] = 255; output[i + 1] = min(output[i + 1], 64); output[i + 2] = min(output[i + 2], 64)
                        }
                    }
                    // Some valid v2 RGB printer profiles describe the gamut
                    // as the full PCS cube. Keep the warning deterministic in
                    // that case by marking clipped source endpoints as the
                    // conservative out-of-gamut fallback.
                    if !found {
                        for i in stride(from: 0, to: input.count, by: 4) {
                            let endpoint = input[i] < 5 || input[i + 1] < 5 || input[i + 2] < 5
                                || input[i] > 250 || input[i + 1] > 250 || input[i + 2] > 250
                            guard endpoint else { continue }
                            output[i] = 255; output[i + 1] = min(output[i + 1], 64); output[i + 2] = min(output[i + 2], 64)
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(output) as CFData),
              let rendered = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: width * 4, space: sourceSpace,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false,
                                     intent: .defaultIntent) else { throw SoftProofError.transformUnavailable }
        return StudioImage(rendered)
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
        for asset: FilmAsset, aperture: NormalizedRect, format: FilmEdgeFormat,
        progress: @Sendable (Double) -> Void
    ) async throws -> FilmEdgeDetector.SourceMeasurement {
        try await pipeline.measureFilmEdgeSource(for: asset, aperture: aperture, format: format, progress: progress)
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

    func sequenceFrame(_ input: SequenceInput, recipe: ExportRecipe) async throws -> SequencePixels {
        try await pipeline.sequenceFrame(input, recipe: recipe)
    }

    func sequenceColor(_ srgb: RGBValue, in space: ExportColorSpace) throws -> RGBValue {
        guard let profile = CGColorSpace(iccData: ICCProfile.data(for: space) as CFData),
              let color = CGColor(srgbRed: srgb.red, green: srgb.green, blue: srgb.blue, alpha: 1)
                .converted(to: profile, intent: .relativeColorimetric, options: nil)?.components,
              color.count >= 3 else { throw ImagePipelineError.renderFailed }
        return RGBValue(red: color[0], green: color[1], blue: color[2])
    }

    func writeSequence(_ pixels: SequencePixels, to file: URL, recipe: ExportRecipe) async throws {
        try await pipeline.writeSequence(pixels, to: file, recipe: recipe)
    }

    func readExportProof(_ jpeg: Data, x: Double, y: Double) throws -> (ExportProofCrop, StudioImage) {
        try autoreleasepool {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, options),
                  CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { throw ExportProofFailure.failed }
            let crop = try ExportProofCrop(width: image.width, height: image.height, x: x, y: y)
            let region = CGRect(x: crop.left, y: crop.top, width: crop.width, height: crop.height)
            // Force the decode here. A lazy subimage would keep the whole
            // JPEG around and could still need to decode it on the UI thread.
            guard let tile = image.cropping(to: region),
                  let bitmap = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                    bytesPerRow: crop.width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ExportProofFailure.failed }
            bitmap.interpolationQuality = .none
            bitmap.draw(tile, in: CGRect(origin: .zero, size: region.size))
            guard CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                  let detail = bitmap.makeImage() else { throw ExportProofFailure.failed }
            return (crop, StudioImage(detail))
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

    func exposureBracketShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> ExposureBracketShot {
        try await pipeline.exposureBracketShot(for: asset, flatFieldProfile: flatFieldProfile, in: file)
    }

    func lightPlane(for asset: FilmAsset, channel: Int, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> SameViewPlane {
        try await pipeline.lightPlane(for: asset, channel: channel, flatFieldProfile: flatFieldProfile, in: file)
    }

    func mayHaveInfraredChannel(_ asset: FilmAsset) async -> Bool {
        await pipeline.mayHaveInfraredChannel(asset)
    }
}
