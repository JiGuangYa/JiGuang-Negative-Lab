import Foundation
import JNLCore

/// Coordinates in the *decoded file*, from the upper left. One unit is one
/// output pixel. A small output stays small, even on a high-DPI display.
package struct ExportProofCrop: Codable, Equatable, Sendable {
    package let fullWidth: Int
    package let fullHeight: Int
    package let left: Int
    package let top: Int
    package let width: Int
    package let height: Int

    package init(width w: Int, height h: Int, x: Double, y: Double) throws {
        guard (0...1).contains(x), (0...1).contains(y), w > 0, h > 0,
              w <= ExportProofSample.pixelLimit / h else { throw ExportProofFailure.large }
        fullWidth = w
        fullHeight = h
        width = min(w, 320)
        height = min(h, 192)
        left = Int((Double(w - width) * x).rounded())
        top = Int((Double(h - height) * y).rounded())
    }
}

package struct ExportProofInfo: Codable, Equatable, Sendable {
    package let assetID: UUID
    package let bytes: Int
    package let crop: ExportProofCrop
    package let grayscale: Bool
    package let colorSpace: ExportColorSpace
}

package enum ExportProofFailure: String, Error, Codable, Sendable {
    case busy, locked, offline, changed, large, failed, analysis
}

/// Stored only for the lifetime of an open, opted-in export sheet. Additional
/// recipes use their own coarse model. Their settings and pictures may differ.
package struct ExportProofEstimate: Codable, Equatable, Sendable {
    package let files: Int
    package let skipped: Int
    package let sampleSkipped: Bool
    package let missing: Int
    package let rough: Int
    package let kilobytes: Int
}

struct ExportProjection: Sendable {
    let recipe: ExportRecipe
    let sampleID: UUID
    let sampleGray: Bool
    private var includesSample = false
    private var pixels = 0.0
    private var extra = 0.0
    private var missing = 0
    private var rough = 0

    init(recipe: ExportRecipe, sampleID: UUID, sampleGray: Bool) {
        self.recipe = recipe
        self.sampleID = sampleID
        self.sampleGray = sampleGray
    }

    /// Called only for files the existing placement pass will actually write.
    /// Count the entire replacement file. Disk preflight separately handles
    /// the storage recovered when replacing an older file.
    mutating func include(_ request: ExportRequest) {
        if request.mainOutput, request.photo == sampleID {
            includesSample = true
        } else if request.mainOutput, (request.grayscale == true) == sampleGray {
            if let size = request.pictureSize, let area = recipe.proofArea(size) { pixels += area }
            else { missing += 1 }
        } else if let estimate = request.estimatedBytes, estimate.isFinite, estimate > 0 {
            rough += 1
            extra += estimate
        } else {
            missing += 1
        }
    }

    func estimate(_ sample: ExportProofInfo, preflight: ExportPreflight) -> ExportProofEstimate? {
        guard sampleID == sample.assetID, sampleGray == sample.grayscale else { return nil }
        let area = Double(sample.crop.fullWidth) * Double(sample.crop.fullHeight)
        let bytes = Double(sample.bytes) * ((includesSample ? 1 : 0) + pixels / area) + extra
        guard let kb = Int(exactly: (bytes / 1_000).rounded(.up)) else { return nil }
        return .init(files: preflight.files, skipped: preflight.skipped, sampleSkipped: !includesSample,
                     missing: missing, rough: rough, kilobytes: kb)
    }
}

extension ExportRecipe {
    /// Allow for a sheet in both the resize and the estimate. Individual
    /// captions may wrap differently, so this remains an estimate.
    func proofArea(_ size: (width: Double, height: Double), lines: Int? = nil) -> Double? {
        let (w, h) = size
        guard (1...1_000_000).contains(w), (1...1_000_000).contains(h) else { return nil }
        let count = lines ?? (frame?.caption.isEmpty == false ? 2 : 0)
        let scale = downscaleFactor(width: w, height: h, captionLines: count)
        let width = max(1, Int((w * scale).rounded())), height = max(1, Int((h * scale).rounded()))
        guard let frame else { return Double(width) * Double(height) }
        let sheet = ExportFrameLayout(picture: width, height, frame: frame, lines: count,
            longEdge: longEdgeLimit(width: w, height: h, captionLines: count))
        return Double(sheet.width) * Double(sheet.height)
    }
}

/// Value snapshot of the same inputs the queue hands to the export engine.
/// There is deliberately no destination, queue job, or persistence here.
package struct ExportProofInput: Sendable, Equatable {
    package let asset: FilmAsset
    package let look: ColorLook?
    package let flat: FlatFieldProfile?
    package let reference: RollDensityReference?
    package let edge: FilmEdgeSourceSnapshot?
    package let recipe: ExportRecipe
    package let metadata: ExportMetadata

    package init(asset: FilmAsset, look: ColorLook? = nil, flat: FlatFieldProfile? = nil,
                 reference: RollDensityReference? = nil, edge: FilmEdgeSourceSnapshot? = nil,
                 recipe: ExportRecipe, metadata: ExportMetadata) {
        self.asset = asset
        self.look = look
        self.flat = flat
        self.reference = reference
        self.edge = edge
        self.recipe = recipe.normalized.forOutput(asset.adjustments, isConverted: asset.isConverted, hasColorLook: look != nil)
        self.metadata = metadata
    }
}

/// One compressed JPEG, never a full-size reopened raster. Panning only
/// decodes the requested tile. The file is gone before decoding even begins.
package struct ExportProofSample: Sendable {
    static let pixelLimit = 100_000_000
    static let byteLimit = 128 * 1024 * 1024
    let input: ExportProofInput
    let source: PreviewSourceIdentity
    let jpeg: Data

    @concurrent
    package static func encode(_ input: ExportProofInput, engine: any StudioImageEngine,
                               expected: PreviewSourceIdentity?, temporary: URL = FileManager.default.temporaryDirectory) async throws -> Self {
        try Task.checkCancellation()
        let asset = input.asset
        guard input.recipe.format == .jpeg else { throw ExportProofFailure.failed }
        guard let source = PreviewSourceIdentity(asset) else { throw ExportProofFailure.offline }
        guard expected == nil || expected == source else { throw ExportProofFailure.changed }
        let header = await engine.metadata(for: asset.url)
        try Task.checkCancellation()
        guard header.pixelWidth > 0, header.pixelHeight > 0 else { throw ExportProofFailure.failed }
        guard header.pixelWidth <= min(pixelLimit, engine.largestScan ?? pixelLimit) / header.pixelHeight else {
            throw ExportProofFailure.large
        }
        if let old = asset.originalFileInfo, old.dated(as: asset.url).differs(from: old) { throw ExportProofFailure.changed }
        let size = StudioGeometry.detailPixelSize(metadata: header.oriented(for: asset), asset: asset)
        let mount = FilmEdgeMount(input.edge, for: asset.adjustments, isNegative: true,
                                  picture: .init(width: Int(size.width.rounded()), height: Int(size.height.rounded())))
        let picture = (Double(mount?.canvas.width ?? Int(size.width)), Double(mount?.canvas.height ?? Int(size.height)))
        guard let area = input.recipe.proofArea(picture, lines: input.recipe.captionLines(input.metadata).count),
              area <= Double(pixelLimit) else { throw ExportProofFailure.large }

        let manager = FileManager.default
        let folder = temporary.appendingPathComponent("JNL-Proof-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sample.jpg")
        try Data().write(to: file, options: .withoutOverwriting)
        try Task.checkCancellation()
        let written = try await engine.mounting(input.edge) {
            try await engine.export(asset: asset, colorLook: input.look, flatFieldProfile: input.flat,
                                    rollDensityReference: input.reference, to: file, recipe: input.recipe, metadata: input.metadata)
        }
        try Task.checkCancellation()
        guard written, let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw ExportProofFailure.failed
        }
        guard bytes <= byteLimit else { throw ExportProofFailure.large }
        let jpeg = try Data(contentsOf: file)
        guard jpeg.count == bytes, PreviewSourceIdentity(asset) == source else { throw ExportProofFailure.changed }
        return Self(input: input, source: source, jpeg: jpeg)
    }

    @concurrent
    package func detail(_ engine: any StudioImageEngine, x: Double, y: Double) async throws -> (ExportProofInfo, StudioImage) {
        try Task.checkCancellation()
        guard PreviewSourceIdentity(input.asset) == source else { throw ExportProofFailure.changed }
        let (crop, image) = try await engine.readExportProof(jpeg, x: x, y: y)
        try Task.checkCancellation()
        guard image.width == crop.width, image.height == crop.height else { throw ExportProofFailure.failed }
        guard PreviewSourceIdentity(input.asset) == source else { throw ExportProofFailure.changed }
        return (.init(assetID: input.asset.id, bytes: jpeg.count, crop: crop, grayscale: input.recipe.grayscale == true,
                      colorSpace: input.recipe.colorSpace), image)
    }
}
