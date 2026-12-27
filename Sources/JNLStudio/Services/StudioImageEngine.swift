import Foundation
import JNLCore

package func filmEdgeFingerprint(_ asset: FilmAsset) -> String {
    let info = asset.originalFileInfo
    let size = info?.byteCount.map(String.init) ?? "?"
    let changed = info?.modifiedAt?.timeIntervalSince1970.description ?? "?"
    let dimensions = info.map { "\($0.width)x\($0.height)" } ?? "?"
    return "\(asset.url.standardizedFileURL.path)|\(size)|\(changed)|\(dimensions)"
}

/// A retained native raster. The originating engine and its presentation
/// adapter agree on the payload type. The store only needs dimensions and
/// object identity and never copies or converts the pixels.
package final class StudioImage: Sendable {
    package let width: Int
    package let height: Int
    package let storage: any Sendable
    package var size: CGSize { CGSize(width: CGFloat(width), height: CGFloat(height)) }

    package init(width: Int, height: Int, storage: any Sendable) {
        self.width = width
        self.height = height
        self.storage = storage
    }
}

/// The shared import and relink algorithms require just these two operations.
package protocol StudioSourceReader: Sendable {
    func metadata(for url: URL) async -> ImageMetadata
    func validateFlatFieldProfile(
        _ profile: FlatFieldProfile, for sources: Set<FlatFieldSource>, materializationDimension: CGFloat
    ) async throws
}

/// What a composed page needs from the platform. Layout and file formats are
/// shared; only text, the picture payload and JPEG compression are not.
package protocol StudioPrinter: Sendable {
    var typesetter: (any TextRasterizer)? { get }
    /// The pixels in sRGB.
    func raster(_ image: StudioImage) throws -> PrintRaster
    func image(_ raster: PrintRaster) throws -> StudioImage
    func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data
}

package protocol StudioImageEngine: StudioSourceReader, StudioPrinter {
    /// Decode one real source at native resolution and run the shared roll
    /// edge acceptance rules.  This is intentionally separate from preview
    /// rendering so a thumbnail can never become a stored edge snapshot.
    func measureFilmEdgeSource(
        for asset: FilmAsset, aperture: NormalizedRect, minimumLongEdge: Int
    ) async throws -> FilmEdgeDetector.SourceMeasurement
    func thumbnail(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat
    ) async throws -> StudioImage
    /// A whole photo rendered ahead. Its scan is not kept: the photo in view
    /// needs the memory.
    func page(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat
    ) async throws -> StudioImage
    func thumbnailFrame(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat
    ) async throws -> StudioThumbnail<StudioImage>
    func thumbnailFrame(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioThumbnail<StudioImage>
    func thumbnail(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioImage
    func preview(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        forceAnalysis: Bool
    ) async throws -> StudioFrame<StudioImage>
    func preview(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        forceAnalysis: Bool,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioFrame<StudioImage>
    func detailPreview(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        allowFallback: Bool
    ) async throws -> StudioImage
    func detailRegion(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        rect: CGRect?,
        allowFallback: Bool
    ) async throws -> StudioDetailRegion<StudioImage>
    func detailRegion(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        rect: CGRect?,
        allowFallback: Bool,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioDetailRegion<StudioImage>
    /// Another development of a photo that is already open, for looking at
    /// several of them next to each other. The scan is decoded once, as large
    /// as the preview needs it, and kept until `releaseVariants`.
    func variant(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        sourceDimension: CGFloat,
        maxDimension: CGFloat
    ) async throws -> StudioImage
    func releaseVariants() async
    func densityAnalysis(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile?,
        maxDimension: CGFloat
    ) async throws -> FilmAnalysis
    func sampleNeutralWhiteBalance(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        sampleRadius: Double,
        maxDimension: CGFloat
    ) async throws -> NeutralWhiteBalance
    func sampleDensityReference(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?,
        sampleRadius: Double,
        maxDimension: CGFloat
    ) async throws -> DensityReference
    func sampleLinearPatches(
        for asset: FilmAsset,
        at centers: [NormalizedPoint],
        matching analysisSource: PreviewSourceIdentity,
        flatFieldProfile: FlatFieldProfile?,
        spacingFraction: Double,
        maxDimension: CGFloat
    ) async throws -> (samples: [RGBValue], flatFieldRevision: UUID?)
    /// The untouched scan, small enough to keep while the densitometer is on.
    func scanMap(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, longEdge: Int) async throws -> ScanMap
    func makeFlatFieldProfile(from url: URL) async throws -> FlatFieldProfile
    func analyzeFilmStrip(
        for asset: FilmAsset,
        batchSources: [FilmAsset],
        flatFieldProfile: FlatFieldProfile?,
        previewMaxDimension: CGFloat,
        analysisMaxDimension: Int
    ) async throws -> StudioStripPreview<StudioImage>
    func export(
        asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        to destination: URL,
        recipe: ExportRecipe,
        metadata: ExportMetadata?
    ) async throws -> Bool
    func export(
        asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        to destination: URL,
        recipe: ExportRecipe,
        metadata: ExportMetadata?,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> Bool
    func suggestHealSource(
        for asset: FilmAsset,
        spot: HealSpot,
        otherSpots: [HealSpot],
        flatFieldProfile: FlatFieldProfile?,
        allowedArea: NormalizedRect?
    ) async throws -> NormalizedPoint?
    func detectDust(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile?,
        sensitivity: Double,
        searchArea: NormalizedRect?,
        existing: [HealSpot],
        maxDimension: CGFloat
    ) async throws -> DustDetectionResult
    func mayHaveInfraredChannel(_ asset: FilmAsset) async -> Bool
    /// The whole scan at full size in linear light, evened out by the flat
    /// field and nothing else, for joining it with others. Kept in `file`.
    func stitchShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> StitchShot
    /// The most pixels a scan may have to be opened on this computer.
    var largestScan: Int? { get }
}

package enum StudioImageEngineError: Error, Equatable {
    case unsupported
}

package extension StudioImageEngine {
    func thumbnailFrame(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, maxDimension: CGFloat,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioThumbnail<StudioImage> {
        try await thumbnailFrame(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                                 rollDensityReference: rollDensityReference, maxDimension: maxDimension)
    }

    func thumbnail(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, maxDimension: CGFloat,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioImage {
        try await thumbnail(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                            rollDensityReference: rollDensityReference, maxDimension: maxDimension)
    }

    func detailRegion(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, maxDimension: CGFloat, rect: CGRect?, allowFallback: Bool,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioDetailRegion<StudioImage> {
        try await detailRegion(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                               rollDensityReference: rollDensityReference, maxDimension: maxDimension,
                               rect: rect, allowFallback: allowFallback)
    }

    func export(
        asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, to destination: URL, recipe: ExportRecipe,
        metadata: ExportMetadata?, filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> Bool {
        try await export(asset: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                         rollDensityReference: rollDensityReference, to: destination, recipe: recipe,
                         metadata: metadata)
    }

    func preview(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, maxDimension: CGFloat, forceAnalysis: Bool,
        filmEdgeSource: FilmEdgeSourceSnapshot?
    ) async throws -> StudioFrame<StudioImage> {
        try await preview(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                          rollDensityReference: rollDensityReference, maxDimension: maxDimension,
                          forceAnalysis: forceAnalysis)
    }

    func measureFilmEdgeSource(
        for asset: FilmAsset, aperture: NormalizedRect, minimumLongEdge: Int
    ) async throws -> FilmEdgeDetector.SourceMeasurement {
        throw StudioImageEngineError.unsupported
    }
}

package extension StudioImageEngine {
    var largestScan: Int? { nil }

    func page(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, maxDimension: CGFloat
    ) async throws -> StudioImage {
        try await thumbnail(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                            rollDensityReference: rollDensityReference, maxDimension: maxDimension)
    }

    func variant(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?, sourceDimension: CGFloat, maxDimension: CGFloat
    ) async throws -> StudioImage {
        try await thumbnail(for: asset, colorLook: colorLook, flatFieldProfile: flatFieldProfile,
                            rollDensityReference: rollDensityReference, maxDimension: maxDimension)
    }

    func releaseVariants() async {}
}
