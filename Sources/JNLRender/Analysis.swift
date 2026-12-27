import Foundation
import JNLCore

extension Renderer {
    public static func analyze(_ request: RenderRequest) throws -> FilmAnalysis {
        try analyze(request, scan: Scan(request), refresh: true)
    }

    /// The decoder must know whether a scanner preview needs a fresh
    /// measurement of the linear original before requesting a scaled raster.
    package static func canReuse(_ stored: FilmAnalysis?, adjustments: FilmAdjustments,
                                 revision: UUID?, reference: RollDensityReference?) -> Bool {
        let density = adjustments.resolvedNegativeConversionMethod == .densityV1
        let staleRoll =
            stored?.densityStatistics.map { stats in
                let base = reference.flatMap {
                    $0.applies(to: stats, flatFieldRevision: revision, decoder: .portable) ? $0.filmBaseLinear : nil
                }
                return stats.filmBaseSource == .frameHighlight && stats.maximumDensityBaseLinear != base
            } ?? false
        guard let stored else { return false }
        return stored.version == FilmAnalysis.currentVersion && (!density || stored.densityStatistics != nil)
            && stored.sourceFlatFieldRevision == revision && !staleRoll
    }

    static func analyze(_ request: RenderRequest, scan: Scan, refresh: Bool) throws -> FilmAnalysis {
        var stored = request.analysis
        // Pre-v2 automatic apertures used a mirrored measurement raster.
        // A manual aperture was always saved in source coordinates.
        if var old = stored, old.version >= 0 && old.version < 2 {
            old.aperture = old.aperture.verticallyFlipped()
            if old.manualAperture != nil { old.densityStatistics = nil }
            old.version = 2
            stored = old
        }
        let revision = scan.field?.revision
        let reference = request.rollReference
        if !refresh, !request.forceAnalysis, let stored,
           canReuse(stored, adjustments: request.adjustments, revision: revision, reference: reference) {
            return stored
        }
        // Measured as the photo is turned: on a tilted scan neither the frame
        // nor the densities inside it could be found.
        let framing = scan.framing(request.adjustments, stored)
        let canvas = framing.canvas
        let bytes = try scan.linearBytes(width: 128, height: 96, on: canvas)
        var result = FilmFrameAnalyzer.analyze(
            rgba8: bytes, width: 128, height: 96,
            transferFunction: .linearSRGB, rowOrder: .topToBottom)
        result.settle(on: canvas)
        let linear = try scan.resized(width: 256, height: 192, on: canvas).withUnsafeBytes {
            Array($0.bindMemory(to: Float.self))
        }
        let session = request.scanSession?.identifying
        let rawDecodeRevision = stored?.effectiveRawDecodeRevision ?? .extendedHighlights
        let base = reference.flatMap {
            $0.sourceFlatFieldRevision == revision
                && $0.scanSession == session
                && ($0.rawDecodeRevision ?? .legacy).isEquivalent(to: rawDecodeRevision, engine: .portable)
                ? $0.filmBaseLinear
                : nil
        }
        let manual = stored?.manualAperture
        result.measureDensities(rgba: linear, width: 256, height: 192, on: canvas,
                                manual: manual.map { _ in framing.aperture }, externalFilmBase: base)
        result.densityStatistics?.scanSession = session
        result.densityStatistics?.rawDecodeRevision = .extendedHighlights
        result.sourceFlatFieldRevision = revision
        result.rawDecodeRevision = .extendedHighlights
        if let manual { result.setManualAperture(manual, on: stored?.manualApertureLevel) }
        try Task.checkCancellation()
        return result
    }

    public static func makeFlatFieldProfile(_ blank: RenderRequest, filename: String) throws -> FlatFieldProfile {
        var request = blank
        request.flatField = nil
        request.sourceCrop = nil
        if case .raw(let lens, _) = request.healInput {
            guard !lens, request.rawSourceOrientation == .sensor,
                request.rawOrientationFlag == request.captureSignature?.sourceOrientation
            else { throw RenderError.incompatibleFlatField }
        }
        let scan = try Scan(request)
        let scale = min(1, 768 / Double(max(scan.width, scan.height)))
        let w = max(32, Int((Double(scan.width) * scale).rounded()))
        let h = max(24, Int((Double(scan.height) * scale).rounded()))
        let rgba = try scan.resized(width: w, height: h).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        return try FlatFieldCalibrator.build(
            linearRGBA: rgba, width: w, height: h, sourceFilename: filename,
            sourcePixelWidth: request.nativeWidth, sourcePixelHeight: request.nativeHeight,
            decodeClass: request.decodeClass, rawSourceOrientation: request.rawSourceOrientation,
            captureSignature: request.captureSignature, rowOrder: .topToBottom)
    }

    public static func validateFlatFieldProfile(_ profile: FlatFieldProfile, for sources: [RenderRequest]) throws {
        guard profile.isValid && profile.isEnabled else { throw RenderError.invalidFlatField }
        guard !sources.isEmpty else { throw RenderError.incompatibleFlatField }
        for var source in sources {
            source.flatField = profile
            source.sourceCrop = nil
            let sample = try Scan(source).resized(width: 96, height: 96)
            guard sample.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            else { throw RenderError.incompatibleFlatField }
        }
    }
}

public struct FilmStripPreview: Sendable {
    public let image: RenderedPixels
    public let segmentation: FilmStripSegmentation
    public let rawCoordinates: FilmStripRAWCoordinates?
}

extension RenderRequest {
    /// Resolve independently for each linked original in a batch split.
    public func filmStripCoordinates() throws -> FilmStripRAWCoordinates? {
        guard raw else { return nil }
        if rawSourceOrientation == .sensor { return .sensor }
        guard let flag = rawOrientationFlag, (1...8).contains(flag) else { throw RenderError.invalidImage }
        return flag == 6 || flag == 8 ? .sensorRotated180 : .sensor
    }
}

extension Renderer {
    /// Analyze the whole linked original. Child-frame edits and repairs
    /// must not influence the placement of neighbouring frames.
    public static func analyzeFilmStrip(
        _ source: RenderRequest, previewLongEdge: Int = 1600,
        analysisLongEdge: Int = 1000
    ) throws -> FilmStripPreview {
        let coordinates = try source.filmStripCoordinates()
        var original = source
        original.sourceCrop = nil
        original.colorLook = nil
        original.isConverted = false
        original.isSlide = false
        original.adjustments = .neutral
        original.target = .thumbnail(longEdge: previewLongEdge)
        let image = try render(original).image
        let scan = try Scan(original)
        let longest = Double(max(scan.width, scan.height))
        let shortest = Double(min(scan.width, scan.height))
        // Keep 96 samples across very long strips within the 8192 px limit.
        let scale = min(8192 / longest, max(Double(analysisLongEdge) / longest, 96 / shortest))
        let width = max(1, Int((Double(scan.width) * scale).rounded()))
        let height = max(1, Int((Double(scan.height) * scale).rounded()))
        let pixels = try scan.linearBytes(width: width, height: height)
        let segmentation = FilmStripAnalyzer.analyze(
            rgba8: pixels, width: width, height: height,
            transferFunction: .linearSRGB, rowOrder: .topToBottom)
        try Task.checkCancellation()
        return FilmStripPreview(image: image, segmentation: segmentation, rawCoordinates: coordinates)
    }
}

extension Scan {
    func linearBytes(width: Int, height: Int, on canvas: ScanCanvas? = nil) throws -> [UInt8] {
        let raster = try resized(width: width, height: height, on: canvas)
        return raster.withUnsafeBytes { data in
            data.bindMemory(to: Float.self).map { UInt8((255 * min(1, max(0, $0))).rounded(.toNearestOrEven)) }
        }
    }
}
