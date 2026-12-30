import Foundation
import JNLCore
@testable import JNLStudio

/// Isolate each store by injecting its own JNL_* namespace. No process-wide
/// environment mutations, even when Swift Testing runs suites concurrently.
/// Collects the pages instead of printing them.
@MainActor
final class TestPrinter: PagePrinter {
    let paper: PrinterPaper
    var pages: [(picture: PrintRaster, rect: PrintRect)] = []
    var isFinished = false
    var cancels = 0
    /// Runs before every page; an error is a jam.
    var beforePage: @MainActor (Int) throws -> Void = { _ in }
    init(_ paper: PrinterPaper = .a4) { self.paper = paper }

    func print(_ picture: PrintRaster, in rect: PrintRect) async throws {
        try beforePage(pages.count)
        pages.append((picture, rect))
    }
    func finish() async throws { isFinished = true }
    func cancel() { cancels += 1 }
}

@MainActor
final class TestPlatform: StudioPlatformServices {
    let storage: LibraryStorageLocations
    let defaults: UserDefaults
    let suite: String
    let defaultExportFolder: URL?
    var answers: [String?] = []
    var prompts: [StudioPrompt.Kind] = []
    var lastPrompt: StudioPrompt?
    var urls: [URL] = []
    var revealed: URL?
    var opened: URL?
    var badge: String?
    var attentionCount = 0
    var refresh: (@MainActor @Sendable () -> Void)?
    var displays: [ConnectedDisplay] = []
    var displaysChanged: (@MainActor @Sendable () -> Void)?
    var secondDisplay: String?
    var videoEncoder: (any StudioVideoEncoder)?
    func observeDisplays(_ changed: @escaping @MainActor @Sendable () -> Void) { displaysChanged = changed }
    func showSecondDisplay(on id: String?) { secondDisplay = id }

    init(environment: [String: String]) {
        storage = LibraryStorageLocations(environment: environment)
        suite = environment["JNL_DEFAULTS_SUITE"]!
        defaults = UserDefaults(suiteName: suite)!
        defaultExportFolder = storage.exportDestination
    }

    func prompt(_ request: StudioPrompt, reply: @escaping @MainActor (String?) -> Void) {
        prompts.append(request.kind)
        lastPrompt = request
        reply(answers.isEmpty ? nil : answers.removeFirst())
    }

    var rejectsRecoveryCopies = false
    func preserveCopy(of original: URL, at destination: URL) throws {
        guard !rejectsRecoveryCopies else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.copyItem(at: original, to: destination)
    }

    /// One answer after another, then always `urls`.
    var choices: [[URL]] = []
    func choose(_ panel: StudioPanel) -> [URL] { choices.isEmpty ? urls : choices.removeFirst() }
    func reveal(_ url: URL) { revealed = url }
    func open(_ url: URL) { opened = url }
    var openedFiles: [(files: [URL], application: URL)] = []
    var refusesToOpen: String?
    func open(_ files: [URL], with application: URL, failed: @escaping @MainActor @Sendable (String) -> Void) {
        if let refusesToOpen { return failed(refusesToOpen) }
        openedFiles.append((files, application))
    }
    var activity: [Bool] = []
    func keepAwake(_ active: Bool) { activity.append(active) }
    func setExportBadge(_ label: String?) { badge = label }
    func requestAttentionIfInactive() { attentionCount += 1 }
    var isInFront = true
    var notices: [(text: String, open: @MainActor @Sendable () -> Void)] = []
    var refusesNotices = false
    func notify(_ message: StudioMessage, opened: @escaping @MainActor @Sendable () -> Void, refused: @escaping @MainActor @Sendable () -> Void) {
        if refusesNotices { refused() } else { notices.append((message.systemText, opened)) }
    }
    var sourceProbe = SourceProbe()
    var announced: [String] = []
    func announce(_ text: String) { announced.append(text) }
    var isShortOfMemory = false
    var clipboardRevision = 0
    var copied: [[URL]] = []
    var refusesPhotos = false
    func copyPhotos(_ files: [URL]) throws {
        guard !refusesPhotos else { throw CocoaError(.fileWriteUnknown) }
        clipboardRevision += 1
        copied.append(files)
    }
    /// nil is a dialog that was cancelled.
    var printer: TestPrinter?
    var printerDialogs: [Int] = []
    func beginPrinting(pages: Int) throws -> (any PagePrinter)? {
        printerDialogs.append(pages)
        return printer
    }
    var dragged: [[URL]] = []
    var dragOutcome = DragOutcome.cancelled
    var isPointerOutside = false
    func dragOut(_ files: [URL], done: @escaping @MainActor @Sendable (DragOutcome) -> Void) {
        dragged.append(files)
        done(dragOutcome)
    }
    var sharedFilesFolder: URL { storage.library.deletingLastPathComponent().appendingPathComponent("Shared", isDirectory: true) }
    var release: (@MainActor @Sendable () -> Void)?
    func observeMemoryPressure(_ release: @escaping @MainActor @Sendable () -> Void) { self.release = release }
    func observeSourceChanges(_ refresh: @escaping @MainActor @Sendable () -> Void) { self.refresh = refresh }
}

/// Keep input time far from the system clock so mixing them is observable.
@MainActor
final class TestInputClock {
    private var instant = ContinuousClock.now + .seconds(3_600)
    init(_ store: LibraryStore) { store.inputTime = { self.instant } }
    func advance(_ duration: Duration) { instant += duration }
}

/// Hold a fake renderer at the same boundary where the native diagnostics
/// interrupt Core Image. Resuming a cancelled task is intentional because
/// late results must still be rejected by the store.
@MainActor
final class RenderPause {
    var isWaiting: Bool { continuation != nil }
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var wasCancelled = false

    func pause() async {
        guard !released, continuation == nil else { return }
        await withCheckedContinuation { continuation = $0 }
        wasCancelled = Task.isCancelled
    }

    func resume() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

/// Small deterministic frames exercise store ordering and geometry without a
/// native decoder. Pixel quality is covered by the real pipeline diagnostics.
actor TestEngine: StudioImageEngine {
    @TaskLocal static var beforeExport: (@MainActor @Sendable () async -> Void)?
    @TaskLocal static var beforeDust: (@MainActor @Sendable () async -> Void)?
    @TaskLocal static var beforeThumbnail: (@MainActor @Sendable (FilmAsset) async -> Void)?
    @TaskLocal static var beforePreview: (@MainActor @Sendable () async -> Void)?
    @TaskLocal static var stripAnalysis: (@MainActor @Sendable (FilmAsset) throws -> FilmStripSegmentation)?
    @TaskLocal static var beforeMetadata: (@MainActor @Sendable (URL) async -> Void)?
    @TaskLocal static var omitFlatField = false

    nonisolated var typesetter: (any TextRasterizer)? { nil }
    nonisolated func raster(_ image: StudioImage) throws -> PrintRaster {
        if let raster = image.storage as? PrintRaster { return raster }
        return PrintRaster(width: image.width, height: image.height, color: RGBValue(red: 0.2, green: 0.4, blue: 0.6))
    }
    nonisolated func image(_ raster: PrintRaster) throws -> StudioImage {
        StudioImage(width: raster.width, height: raster.height, storage: raster)
    }
    /// The frame header of a real file with this size, without a picture.
    nonisolated func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data {
        let size = [UInt8(raster.height >> 8), UInt8(raster.height & 255), UInt8(raster.width >> 8), UInt8(raster.width & 255)]
        return Data([0xff, 0xd8, 0xff, 0xc0, 0, 11, 8] + size + [1, 1, 0x11, 0, 0xff, 0xda, 0, 2, 0xff, 0xd9])
    }

    /// Files that are there and cannot be decoded.
    private var unreadable: Set<String> = []
    func refuse(_ names: Set<String>) { unreadable = names }

    /// The film edge a file shows. Others show none.
    private var edges: [String: FilmEdgeSourceSnapshot] = [:]
    func record(edge: FilmEdgeSourceSnapshot, forFile name: String) { edges[name] = edge }
    @TaskLocal static var beforeEdge: (@MainActor @Sendable () async -> Void)?
    func measureFilmEdgeSource(
        for asset: FilmAsset, aperture: NormalizedRect, format: FilmEdgeFormat,
        progress: @Sendable (Double) -> Void
    ) async throws -> FilmEdgeDetector.SourceMeasurement {
        progress(0.6)
        await Self.beforeEdge?()
        guard let edge = edges[asset.sourceFilename] else { throw FilmEdgeDetector.SourceFailure.noWholeHolesOnBothSides }
        return .init(snapshot: edge, reliable: edge.frameContour != nil)
    }
    /// Thumbnails drawn, and the film edge around each.
    private(set) var thumbnails: [(name: String, edge: UUID?)] = []
    func forgetThumbnails() { thumbnails = [] }

    /// What a camera saw, for joining shots: linear sRGB per pixel.
    private var shots: [String: @Sendable (Int, Int) -> SIMD3<Float>] = [:]
    private(set) var shotFlatFields: [UUID?] = []
    @TaskLocal static var beforeBracketShot: (@MainActor @Sendable (FilmAsset) async -> Void)?
    func record(shot: @escaping @Sendable (Int, Int) -> SIMD3<Float>, forFile name: String) { shots[name] = shot }
    func stitchShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> StitchShot {
        guard let shot = shots[asset.url.lastPathComponent] else { throw StitchProblem.unreadable }
        shotFlatFields.append(flatFieldProfile?.effectiveRenderRevision)
        let width = 240, height = 160
        let writer = try StitchShotWriter(width: width, height: height, file: file)
        var pixels: [Float] = []
        for y in 0..<height { for x in 0..<width { let c = shot(x, y); pixels += [c.x, c.y, c.z, 1] } }
        try pixels.withUnsafeBufferPointer { try writer.append($0) }
        return try writer.finish()
    }
    func exposureBracketShot(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, in file: URL) async throws -> ExposureBracketShot {
        await Self.beforeBracketShot?(asset)
        guard let shot = shots[asset.url.lastPathComponent] else { throw ExposureBracketProblem.partial }
        shotFlatFields.append(flatFieldProfile?.effectiveRenderRevision)
        let width = 160, height = 128
        let writer = try ExposureBracketShotWriter(width: width, height: height, file: file)
        var pixels: [Float] = []
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height { for x in 0..<width { let c = shot(x, y); pixels += [c.x, c.y, c.z, 1] } }
        try pixels.withUnsafeBufferPointer { try writer.append($0) }
        return try writer.finish()
    }

    var scans: [String: DensityStatistics] = [:]
    private(set) var scanMaps = 0
    private var maps: [String: ScanMap] = [:]
    func record(_ map: ScanMap, forFile name: String) { maps[name] = map }
    /// The frame that is found once the scan is upright.
    private var uprightFrame: NormalizedRect?
    func record(uprightFrame: NormalizedRect) { self.uprightFrame = uprightFrame }
    /// What a measurement of the file finds.
    func record(_ value: DensityStatistics, forFile name: String) { scans[name] = value }
    /// What developing a file measures.
    func record(developed value: DensityStatistics, forFile name: String) { developments[name] = value }
    private var developments: [String: DensityStatistics] = [:]
    private(set) var measurements: [String] = []

    var tags: [URL: ImageMetadata] = [:]
    func record(_ value: ImageMetadata, for url: URL) { tags[url.standardizedFileURL] = value }
    func metadata(for url: URL) async -> ImageMetadata {
        await Self.beforeMetadata?(url)
        return stored(url)
    }
    private func stored(_ url: URL) -> ImageMetadata {
        tags[url.standardizedFileURL] ?? ImageMetadata(pixelWidth: 96, pixelHeight: 64)
    }

    func validateFlatFieldProfile(
        _ profile: FlatFieldProfile, for sources: Set<FlatFieldSource>, materializationDimension: CGFloat
    ) throws {
        for source in sources {
            let tags = stored(source.url)
            guard profile.isCompatible(
                pixelWidth: tags.pixelWidth, pixelHeight: tags.pixelHeight, decodeClass: profile.decodeClass,
                rawSourceOrientation: source.rawSourceOrientation, captureSignature: tags.flatFieldCaptureSignature
            ) else { throw ImagePipelineError.incompatibleFlatFieldReference }
        }
    }

    private func image(_ width: Int = 96, _ height: Int = 64) -> StudioImage {
        StudioImage(width: width, height: height, storage: Data([12, 34, 56, 255]))
    }

    private func measured(_ asset: FilmAsset, reference: RollDensityReference?) -> FilmAnalysis {
        if let stored = asset.filmAnalysis, stored.version != FilmAnalysis.pendingSourceVersion, let statistics = stored.densityStatistics,
           statistics.filmBaseSource == .filmBorder || statistics.maximumDensityBaseLinear == reference?.filmBaseLinear {
            return stored
        }
        var analysis = FilmAnalysis.fallback
        analysis.aperture = NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        // A new analysis must keep the user's aperture override even when
        // density statistics need refreshing for a different roll reference.
        analysis.manualAperture = asset.filmAnalysis?.manualAperture
        analysis.manualApertureLevel = asset.filmAnalysis?.manualApertureLevel
        if let level = asset.adjustments.scanLevel(aspect: 1.5) {
            analysis.aperture = uprightFrame ?? ScanCanvas.place(analysis.aperture, from: nil, on: level)
            analysis.apertureLevel = level
        }
        analysis.densityStatistics = DensityStatistics(
            filmBaseLinear: RGBValue(red: 0.35, green: 0.2, blue: 0.12),
            maximumDensityLinear: RGBValue(red: 0.02, green: 0.012, blue: 0.008),
            apertureSampleCount: 1_000, filmBaseSampleCount: 0, filmBaseSource: .frameHighlight
        )
        if let own = developments[asset.sourceFilename] { analysis.densityStatistics = own }
        // Like both real engines: a new analysis names the decoder that made it.
        analysis.rawDecodeRevision = .extendedHighlights
        analysis.densityStatistics?.rawDecodeRevision = .extendedHighlights
        return analysis
    }

    func thumbnail(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat
    ) async throws -> StudioImage {
        return image()
    }

    /// Photos rendered ahead and previews that ran to the end, by file name.
    private(set) var pages: [String] = []
    private(set) var previews: [String] = []
    func page(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat
    ) async throws -> StudioImage {
        pages.append(asset.sourceFilename)
        return image()
    }

    /// What `variant` draws for a file. Others are a flat colour.
    private var pictures: [String: @Sendable (FilmAdjustments) -> PrintRaster] = [:]
    func record(picture: @escaping @Sendable (FilmAdjustments) -> PrintRaster, forFile name: String) { pictures[name] = picture }
    private(set) var variants = 0
    func variant(
        for asset: FilmAsset, colorLook: ColorLook?, flatFieldProfile: FlatFieldProfile?, rollDensityReference: RollDensityReference?,
        sourceDimension: CGFloat, maxDimension: CGFloat
    ) throws -> StudioImage {
        guard !unreadable.contains(asset.sourceFilename) else { throw ImagePipelineError.unsupportedImage(asset.url) }
        variants += 1
        return try pictures[asset.sourceFilename].map { try image($0(asset.adjustments)) } ?? image()
    }

    /// What `preview` draws for a file, with the settings it was asked for.
    private var drawnPreviews: [String: @Sendable (FilmAdjustments) -> PrintRaster] = [:]
    func record(preview: @escaping @Sendable (FilmAdjustments) -> PrintRaster, forFile name: String) { drawnPreviews[name] = preview }

    func thumbnailFrame(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat
    ) async throws -> StudioThumbnail<StudioImage> {
        thumbnails.append((asset.sourceFilename, FilmEdgeRenderContext.source?.assetID))
        try await Task.sleep(for: .milliseconds(8))
        await Self.beforeThumbnail?(asset)
        guard !unreadable.contains(asset.sourceFilename), FileManager.default.fileExists(atPath: asset.url.path) else { throw ImagePipelineError.unsupportedImage(asset.url) }
        return .init(image: image(), analysis: asset.isConverted ? measured(asset, reference: rollDensityReference) : nil)
    }

    func preview(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        forceAnalysis: Bool
    ) async throws -> StudioFrame<StudioImage> {
        try await Task.sleep(for: .milliseconds(3))
        guard !unreadable.contains(asset.sourceFilename), FileManager.default.fileExists(atPath: asset.url.path) else { throw ImagePipelineError.unsupportedImage(asset.url) }
        previews.append(asset.sourceFilename)
        await Self.beforePreview?()
        var analysis = asset.isConverted ? measured(asset, reference: rollDensityReference) : nil
        let missing = Self.omitFlatField && flatFieldProfile?.effectiveRenderRevision != nil
        if !missing, let revision = flatFieldProfile?.effectiveRenderRevision {
            analysis?.sourceFlatFieldRevision = revision
        }
        let tags = stored(asset.url).oriented(for: asset)
        var variant = asset
        variant.filmAnalysis = analysis
        let size = StudioGeometry.detailPixelSize(metadata: tags, asset: variant)
        let aspect = Double(tags.orientedPixelWidth) / Double(tags.orientedPixelHeight)
        let crop = asset.adjustments.preserveSprockets ? nil : asset.adjustments.effectiveCrop(frameAspect: aspect)
        let picture = try drawnPreviews[asset.sourceFilename].map { try image($0(asset.adjustments)) } ?? image(Int(size.width), Int(size.height))
        return .init(image: picture, thumbnail: image(), histogram: .empty,
                     filmBase: .fallback, analysis: analysis, sourceIdentity: PreviewSourceIdentity(asset),
                     missingStep: missing ? "平场校正" : nil, crop: crop)
    }

    func detailPreview(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        allowFallback: Bool
    ) async throws -> StudioImage {
        return image()
    }

    /// The photos whose detail was asked for, in order.
    private(set) var details: [String] = []
    private var holdsDetails = false
    func holdDetails(_ value: Bool) { holdsDetails = value }

    func detailRegion(
        for asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        maxDimension: CGFloat,
        rect: CGRect?,
        allowFallback: Bool
    ) async throws -> StudioDetailRegion<StudioImage> {
        details.append(asset.filename)
        while holdsDetails { try await Task.sleep(for: .milliseconds(5)) }
        return .init(image: image(), rect: rect ?? studioRect(x: 0, y: 0, width: 1, height: 1),
                     fullSize: image().size, targetLongEdge: maxDimension, sourceIdentity: PreviewSourceIdentity(asset))
    }

    func densityAnalysis(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile?,
        maxDimension: CGFloat
    ) async throws -> FilmAnalysis {
        measurements.append(asset.url.lastPathComponent)
        var result = measured(asset, reference: nil)
        if let scan = scans[asset.url.lastPathComponent] { result.densityStatistics = scan }
        result.densityStatistics?.scanSession = stored(asset.url).densityScanSession
        return result
    }

    func sampleNeutralWhiteBalance(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        sampleRadius: Double,
        maxDimension: CGFloat
    ) async throws -> NeutralWhiteBalance {
        let gray = RGBValue(red: 0.5, green: 0.5, blue: 0.5)
        return NeutralWhiteBalance(point: point, sampledColor: gray, gains: RGBValue(red: 1, green: 1, blue: 1),
                                   sampleRadius: sampleRadius, sourceFlatFieldRevision: flatFieldProfile?.effectiveRenderRevision)
    }

    func sampleDensityReference(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile?,
        sampleRadius: Double,
        maxDimension: CGFloat
    ) async throws -> DensityReference {
        try await Task.sleep(for: .milliseconds(3))
        return DensityReference(linearRGB: .init(red: 0.8, green: 0.5, blue: 0.3), point: point, sourceAssetID: asset.id,
                                sourceFlatFieldRevision: flatFieldProfile?.effectiveRenderRevision)
    }

    func sampleLinearPatches(
        for asset: FilmAsset,
        at centers: [NormalizedPoint],
        matching analysisSource: PreviewSourceIdentity,
        flatFieldProfile: FlatFieldProfile?,
        spacingFraction: Double,
        maxDimension: CGFloat
    ) async throws -> (samples: [RGBValue], flatFieldRevision: UUID?) {
        guard PreviewSourceIdentity(asset) == analysisSource else { throw ImagePipelineError.colorCheckerPreviewChanged }
        return (Array(ColorChecker.referenceLinear.prefix(centers.count)), flatFieldProfile?.effectiveRenderRevision)
    }

    /// A horizon in the middle of the scan, turned clockwise by so many
    /// degrees; nil is a scan without any lines.
    func tilt(_ degrees: Double?, forFile name: String) { tilts[name] = .some(degrees) }
    private var tilts: [String: Double?] = [:]

    /// Exactly this scan.
    func scan(_ map: ScanMap, forFile name: String) { scanFiles[name] = map }
    private var scanFiles: [String: ScanMap] = [:]

    /// A frame with clear film around it, turned clockwise by so many degrees
    /// about the middle of the scan.
    func film(_ frame: NormalizedRect, tilt: Double, forFile name: String) { films[name] = (frame, tilt) }
    private var films: [String: (frame: NormalizedRect, tilt: Double)] = [:]

    private static func filmMap(_ frame: NormalizedRect, tilt: Double) -> ScanMap {
        let width = 480, height = 320, angle = tilt * .pi / 180
        var pixels = [Float]()
        for y in 0..<height {
            for x in 0..<width {
                var density = 0.0
                for (sx, sy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                    let dx = Double(x) + sx - 240, dy = Double(y) + sy - 160
                    let u = (240 + dx * cos(angle) + dy * sin(angle)) / 480, v = 1 - (160 - dx * sin(angle) + dy * cos(angle)) / 320
                    density += u > frame.x && u < frame.maxX && v > frame.y && v < frame.maxY ? 0.7 + 0.7 * v : 0.3
                }
                let light = Float(0.8 * pow(10, -density / 4))
                pixels += [light, light * 0.6, light * 0.4, 1]
            }
        }
        return ScanMap(width: width, height: height, rgba: pixels)!
    }

    /// The film base in the lower half and a tenth of its light above.
    func scanMap(for asset: FilmAsset, flatFieldProfile: FlatFieldProfile?, longEdge: Int) async throws -> ScanMap {
        scanMaps += 1
        if let scan = scanFiles[asset.sourceFilename] { return scan }
        if let map = maps[asset.sourceFilename] { return map }
        if let film = films[asset.sourceFilename] { return Self.filmMap(film.frame, tilt: film.tilt) }
        if let tilt = tilts[asset.sourceFilename] {
            let width = 300, height = 200
            var pixels = [Float]()
            for y in 0..<height {
                for x in 0..<width {
                    let edge = 100 + tan((tilt ?? 0) * .pi / 180) * (Double(x) - 149.5)
                    // How much of the pixel lies below the edge.
                    let share = tilt == nil ? 1 : min(1, max(0, Double(y) + 1 - edge))
                    let light = Float(0.04 + 0.3 * share)
                    pixels += [light, light * 0.6, light * 0.4, 1]
                }
            }
            return ScanMap(width: width, height: height, rgba: pixels)!
        }
        var rows = [Float]()
        for step in [0.1, 0.1, 0.1, 1, 1, 1] as [Float] {
            for _ in 0..<4 { rows += [0.35 * step, 0.2 * step, 0.12 * step, 1] }
        }
        return ScanMap(width: 4, height: 6, rgba: rows)!
    }

    func makeFlatFieldProfile(from url: URL) async throws -> FlatFieldProfile {
        let tags = stored(url)
        return try FlatFieldCalibrator.build(
            linearRGBA: Array(repeating: 0.3, count: 96 * 64 * 4), width: 96, height: 64,
            sourceFilename: url.lastPathComponent, sourcePixelWidth: tags.pixelWidth,
            sourcePixelHeight: tags.pixelHeight, captureSignature: tags.flatFieldCaptureSignature
        )
    }

    func analyzeFilmStrip(
        for asset: FilmAsset,
        batchSources: [FilmAsset],
        flatFieldProfile: FlatFieldProfile?,
        previewMaxDimension: CGFloat,
        analysisMaxDimension: Int
    ) async throws -> StudioStripPreview<StudioImage> {
        if let analyze = Self.stripAnalysis {
            return .init(image: image(), segmentation: try await analyze(asset), rawCoordinates: [:])
        }
        let frames = FilmStripLayout.equalFrames(axis: .horizontal, count: 4)
        return .init(image: image(), segmentation: .init(axis: .horizontal, frames: frames, confidence: 0.9),
                     rawCoordinates: [:])
    }

    /// The settings of every export, in order.
    private(set) var recipes: [ExportRecipe] = []
    private var holdsExports = false
    func holdExports(_ value: Bool) { holdsExports = value }

    func export(
        asset: FilmAsset,
        colorLook: ColorLook?,
        flatFieldProfile: FlatFieldProfile?,
        rollDensityReference: RollDensityReference?,
        to destination: URL,
        recipe: ExportRecipe,
        metadata: ExportMetadata?
    ) async throws -> Bool {
        recipes.append(recipe)
        try await Task.sleep(for: .milliseconds(5))
        while holdsExports { try await Task.sleep(for: .milliseconds(5)) }
        await Self.beforeExport?()
        try Task.checkCancellation()
        let data = try Data(contentsOf: asset.url)
        try data.write(to: destination)
        return true
    }

    func suggestHealSource(
        for asset: FilmAsset,
        spot: HealSpot,
        otherSpots: [HealSpot],
        flatFieldProfile: FlatFieldProfile?,
        allowedArea: NormalizedRect?
    ) async throws -> NormalizedPoint? {
        try await Task.sleep(for: .milliseconds(4))
        return NormalizedPoint(x: spot.anchor.x + 0.05, y: spot.anchor.y)
    }

    func detectDust(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile?,
        sensitivity: Double,
        searchArea: NormalizedRect?,
        existing: [HealSpot],
        maxDimension: CGFloat
    ) async throws -> DustDetectionResult {
        let candidate = HealSpot(points: [.center], origin: .automatic, isEnabled: false)
        await Self.beforeDust?()
        return DustDetectionResult(spots: [candidate], channel: .visible)
    }

    func mayHaveInfraredChannel(_ asset: FilmAsset) async -> Bool {
        return stored(asset.url).mayHaveInfraredChannel
    }
}
