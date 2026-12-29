import Foundation
import JNLCore

/// Persist only the inputs needed to reconstruct a frame.
/// Large calibration resources stay in their catalogues. If any revision is
/// no longer available, the whole job fails instead of substituting a look.
struct SequenceSource: Codable, Hashable, Sendable {
    let asset: FilmAsset
    let revision: SourceFileRevision
    let lookDate: Date?
    let flatRevision: UUID?
    let reference: RollDensityReference?
    let edgeID: String?
    let size: FilmEdgePixelSize
}

struct SequenceSnapshot: Codable, Hashable, Sendable {
    let sources: [SequenceSource]
    let settings: FrameSequenceSettings

    var layout: FrameSequenceLayout? {
        guard FrameSequenceSettings.counts.contains(sources.count),
              Set(sources.map(\.asset.id)).count == sources.count else { return nil }
        return FrameSequenceLayout(sources.map(\.size), settings: settings)
    }
}

enum SequenceFailure: StudioMessageError {
    case unavailable, changed, tooLarge

    var notice: StudioMessage {
        switch self {
        case .unavailable: StudioMessage("sequence.unavailable", "请先显影所有照片并连接原片。")
        case .changed: StudioMessage("sequence.changed", "原片或校正资料已变更，请重新拼图。")
        case .tooLarge: StudioMessage("sequence.large", "图片尺寸超出限制，请缩小长边或选择较小的原片。")
        }
    }
    var errorDescription: String? {
        let key = notice.parts[0].key
        return L10n.message(key) ?? key
    }
}

package struct SequenceInput: Sendable {
    package let asset: FilmAsset
    package let look: ColorLook?
    package let flat: FlatFieldProfile?
    package let reference: RollDensityReference?
    package let edge: FilmEdgeSourceSnapshot?

    struct Header: Sendable {
        let metadata: ImageMetadata
        let revision: SourceFileRevision
        let info: OriginalFileInfo
    }

    /// Reading file attributes can block on a sleeping volume. Do this
    /// alongside the header probe off the UI executor.
    @concurrent func header(_ engine: any StudioImageEngine) async throws -> Header {
        try Task.checkCancellation()
        guard let revision = SourceFileRevision(asset.url), revision.size > 0 else { throw SequenceFailure.unavailable }
        if let known = asset.originalFileInfo,
           !FrameSequenceSettings.accepts(width: known.width, height: known.height, budget: engine.largestScan) {
            throw SequenceFailure.tooLarge
        }
        let tags = await engine.metadata(for: asset.url)
        try Task.checkCancellation()
        guard let info = OriginalFileInfo(url: asset.url, metadata: tags) else { throw SequenceFailure.unavailable }
        guard FrameSequenceSettings.accepts(width: info.width, height: info.height, budget: engine.largestScan) else {
            throw SequenceFailure.tooLarge
        }
        guard !info.differs(from: asset.originalFileInfo), asset.adjustments.colorLookID == nil || look != nil else {
            throw SequenceFailure.changed
        }
        return Header(metadata: tags, revision: revision, info: info)
    }
}

/// Only the native development and encoder are platform-specific. A
/// composition never passes a source URL to a file metadata writer.
package protocol SequenceEngine: StudioImageEngine {
    func sequenceFrame(_ input: SequenceInput, recipe: ExportRecipe) async throws -> SequencePixels
    func sequenceColor(_ srgb: RGBValue, in space: ExportColorSpace) throws -> RGBValue
    func writeSequence(_ pixels: SequencePixels, to file: URL, recipe: ExportRecipe) async throws
}

struct FrameSequenceOutput: Sendable {
    let engine: any SequenceEngine
    let snapshot: SequenceSnapshot
    let inputs: [SequenceInput]

    func validate() throws {
        try Task.checkCancellation()
        for frame in snapshot.sources {
            guard let revision = SourceFileRevision(frame.asset.url) else { throw SequenceFailure.unavailable }
            guard revision == frame.revision else { throw SequenceFailure.changed }
        }
    }

    /// Preview uses small cached renditions. Printing and the queue always
    /// develop anew from full-resolution input, one frame at a time.
    @concurrent private func compose(printEdge: Int? = nil, progress: @MainActor @Sendable (Int) -> Void) async throws -> SequencePixels {
        let settings = snapshot.settings
        guard let layout = FrameSequenceLayout(snapshot.sources.map(\.size), settings: settings, limit: printEdge),
              inputs.count == layout.cells.count else { throw SequenceFailure.tooLarge }
        try validate()
        let recipe = printEdge == nil ? settings.recipe : ExportRecipe.standardJPEG
        let background = try engine.sequenceColor(settings.background.paper, in: recipe.colorSpace)
        var result = try SequencePixels(layout, depth: recipe.bitDepth, background: background)
        for (i, input) in inputs.enumerated() {
            try Task.checkCancellation()
            let cell = layout.cells[i]
            var part = recipe
            part.maxLongEdge = cell.longEdge
            let tile = try await engine.mounting(input.edge) {
                try await engine.sequenceFrame(input, recipe: part)
            }
            // Never stretch a stale aperture or a fallback-size decode to
            // fill the old rectangle. Allow whole-pixel rounding at edges.
            let scale = min(1, Double(max(ExportRecipe.longEdgeRange.lowerBound, cell.longEdge)) / Double(max(tile.width, tile.height)))
            let ratio = Double(cell.longEdge) / Double(max(tile.width, tile.height))
            guard ratio <= 1 + 2 / Double(cell.longEdge), scale >= 0.98,
                  abs(Double(tile.width) * ratio - Double(cell.width)) <= 2,
                  abs(Double(tile.height) * ratio - Double(cell.height)) <= 2 else { throw SequenceFailure.changed }
            try result.draw(tile, in: cell)
            await progress(i + 1)
        }
        try validate()
        return result
    }

    @concurrent func write(_ file: URL, progress: @MainActor @Sendable (Int) -> Void) async throws {
        let pixels = try await compose(progress: progress)
        try await engine.writeSequence(pixels, to: file, recipe: snapshot.settings.recipe)
        try validate()
    }

    @concurrent func page(paper: PrinterPaper, settings: PhotoPrintSettings,
                          progress: @MainActor @Sendable (Int) -> Void) async throws -> (PrintRaster, PrintRect) {
        guard let layout = snapshot.layout else { throw SequenceFailure.tooLarge }
        let w = Double(layout.width), h = Double(layout.height)
        let placement = PrintPlacement.photo(width: w, height: h, on: paper, settings)
        let needed = placement.longEdge(width: w, height: h, pixelsPerInch: PrintJob.pixelsPerInch)
        guard needed.isFinite, needed > 0 else { throw PrintJob.Failure() }
        let edge = Int(min(max(w, h), needed.rounded(.up)))
        let pixels = try await compose(printEdge: edge, progress: progress)
        guard let raster = PrintRaster(width: pixels.width, height: pixels.height, rgba: Array(pixels.data)) else {
            throw ImagePipelineError.renderFailed
        }
        try Task.checkCancellation()
        return (placement.picture(raster), placement.rect)
    }
}
