import Foundation
import JNLCore

extension Renderer {
    public static func analyze(_ request: RenderRequest) throws -> FilmAnalysis {
        try analyze(request, scan: Scan(request), refresh: true)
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
        let density = request.adjustments.resolvedNegativeConversionMethod == .densityV1
        let staleRoll = stored?.densityStatistics.map { stats in
            let base = reference.flatMap { $0.applies(to: stats,flatFieldRevision: revision) ? $0.filmBaseLinear : nil }
            return stats.filmBaseSource == .frameHighlight && stats.maximumDensityBaseLinear != base
        } ?? false
        if !refresh, !request.forceAnalysis, let stored, stored.version == FilmAnalysis.currentVersion,
           !density || stored.densityStatistics != nil, stored.sourceFlatFieldRevision == revision, !staleRoll {
            return stored
        }
        let raster = try scan.resized(width: 128,height: 96)
        let bytes = raster.withUnsafeBytes { data in
            data.bindMemory(to: Float.self).map { UInt8((255*min(1,max(0,$0))).rounded(.toNearestOrEven)) }
        }
        var result = FilmFrameAnalyzer.analyze(rgba8: bytes, width: 128, height: 96,
                                               transferFunction: .linearSRGB, rowOrder: .topToBottom)
        let linear = try scan.resized(width: 256,height: 192).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let session = request.scanSession?.identifying
        let base = reference.flatMap {
            $0.sourceFlatFieldRevision == revision && $0.scanSession == session ? $0.filmBaseLinear : nil
        }
        let manual = stored?.manualAperture
        result.densityStatistics = LinearDensityAnalyzer.analyze(
            rgba: linear, width: 256, height: 192, aperture: manual ?? result.aperture,
            rowOrder: .topToBottom, searchesFilmBorder: manual != nil || result.hasDetectedAperture,
            externalFilmBase: base)
        result.densityStatistics?.scanSession = session
        result.sourceFlatFieldRevision = revision
        if let manual { result.setManualAperture(manual) }
        try Task.checkCancellation()
        return result
    }

    public static func makeFlatFieldProfile(_ blank: RenderRequest, filename: String) throws -> FlatFieldProfile {
        var request = blank
        request.flatField = nil
        request.sourceCrop = nil
        if case .raw(let lens,_) = request.healInput {
            guard !lens, request.rawSourceOrientation == .sensor,
                  request.rawOrientationFlag == request.captureSignature?.sourceOrientation
            else { throw RenderError.incompatibleFlatField }
        }
        let scan = try Scan(request)
        let scale = min(1,768/Double(max(scan.width,scan.height)))
        let w = max(32,Int((Double(scan.width)*scale).rounded()))
        let h = max(24,Int((Double(scan.height)*scale).rounded()))
        let rgba = try scan.resized(width: w,height: h).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        return try FlatFieldCalibrator.build(linearRGBA: rgba, width: w, height: h, sourceFilename: filename,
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
            let sample = try Scan(source).resized(width: 96,height: 96)
            guard sample.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            else { throw RenderError.incompatibleFlatField }
        }
    }
}
