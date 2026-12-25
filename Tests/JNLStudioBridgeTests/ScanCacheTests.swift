import Foundation
import JNLCore
import JNLRender
import JNLStudio
import Synchronization
import Testing
@testable import JNLStudioBridge

private final class RecordingDecoder: ScanHeaderReader {
    let limits = Mutex<[Int?]>([])
    func metadata(for url: URL) -> ImageMetadata {
        ImageMetadata(pixelWidth: 6000, pixelHeight: 4000)
    }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        limits.withLock { $0.append(maxDimension) }
        // Give scaled and native samples deliberately different values so
        // a measurement from a display decode cannot accidentally pass.
        let ramp: Float = maxDimension == nil ? 0.8 : 0.1
        let pixels = (0..<6144).map { i -> SIMD4<Float> in
            let v = ramp * Float(1 + i % 96) / 96
            return SIMD4(v, v * 0.6, v * 0.4, 1)
        }
        let image = try LinearImage(width: 96, height: 64, pixels: pixels)
        return .init(image, metadata: metadata(for: url), input: StudioGeometry.isRAW(url)
            ? .raw(lensCorrection: false, preview: true) : .scan)
    }
}

struct ScanCacheTests {
    @Test func previewAndDraftShareOneDecodeButDetailAndExportRequireNative() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dng")
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = RecordingDecoder()
        let engine = PortableEngine(decoder: decoder, encoder: PortableTIFF())
        let asset = FilmAsset(url: url, rawSourceOrientation: .sensor)
        _ = await engine.importSources([url])
        #expect(decoder.limits.withLock { $0.isEmpty })
        _ = try await engine.request(asset, nil, nil, nil, .preview(longEdge: 1800))
        _ = try await engine.interactive(asset, nil, nil, nil)
        _ = try await engine.thumbnail(for: asset, colorLook: nil, flatFieldProfile: nil,
                                       rollDensityReference: nil, maxDimension: 240)
        _ = try await engine.request(asset, nil, nil, nil, .preview(longEdge: 1800))
        _ = try await engine.request(asset, nil, nil, nil, .preview(longEdge: 3600))
        _ = try await engine.request(asset, nil, nil, nil, .detail(longEdge: 6000, rect: nil))
        _ = try await engine.request(asset, nil, nil, nil, .export(.archivalTIFF))
        #expect(decoder.limits.withLock { $0 } == [1800, 240, 3600, nil])
        try Data([2, 3]).write(to: url)
        _ = try await engine.request(asset, nil, nil, nil, .detail(longEdge: 6000, rect: nil))
        #expect(decoder.limits.withLock { $0.count } == 5)
    }

    @Test func rawMeasurementsScaleTheVirtualFrameBeforePictureEdits() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dng")
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = RecordingDecoder()
        let engine = PortableEngine(decoder: decoder, encoder: PortableTIFF())
        var asset = FilmAsset(url: url, isConverted: true, rawSourceOrientation: .sensor)
        asset.adjustments.crop = FrameCrop(rect: NormalizedRect(x: 0, y: 0, width: 0.5, height: 0.5))
        asset.adjustments.straightenDegrees = 4
        _ = try await engine.densityAnalysis(for: asset, flatFieldProfile: nil, maxDimension: 240)
        asset.sourceCrop = NormalizedRect(x: 0, y: 0, width: 0.25, height: 0.25)
        _ = try await engine.densityAnalysis(for: asset, flatFieldProfile: nil, maxDimension: 240)
        _ = try await engine.request(asset, nil, nil, nil, .preview(longEdge: 1800))
        #expect(decoder.limits.withLock { $0 } == [240, 960, nil])
    }

    @Test func virtualFramesAndScannerMeasurements() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tif")
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = RecordingDecoder()
        let engine = PortableEngine(decoder: decoder, encoder: PortableTIFF())
        var asset = FilmAsset(url: url, isConverted: true,
                              sourceCrop: NormalizedRect(x: 0, y: 0, width: 0.25, height: 0.25))
        let native = try await engine.densityAnalysis(for: asset, flatFieldProfile: nil, maxDimension: 240)
        let tile = try await engine.thumbnailFrame(for: asset, colorLook: nil, flatFieldProfile: nil,
                                                   rollDensityReference: nil, maxDimension: 240)
        var analysis = try #require(tile.analysis)
        analysis.analyzedAt = native.analyzedAt
        #expect(analysis == native)
        asset.filmAnalysis = native
        let frame = try await engine.preview(for: asset, colorLook: nil, flatFieldProfile: nil,
                                              rollDensityReference: nil, maxDimension: 900, forceAnalysis: false)
        #expect(frame.analysis == native)
        #expect(decoder.limits.withLock { $0 } == [nil, nil, 960, 3600])
        let refreshed = try await engine.preview(for: asset, colorLook: nil, flatFieldProfile: nil,
            rollDensityReference: nil, maxDimension: 900, forceAnalysis: true)
        analysis = try #require(refreshed.analysis)
        analysis.analyzedAt = native.analyzedAt
        #expect(analysis == native)
        #expect(decoder.limits.withLock { $0.suffix(2) } == [nil, 3600])
    }

    @Test func severalDevelopmentsShareTheOpenScan() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tif")
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = RecordingDecoder()
        let engine = PortableEngine(decoder: decoder, encoder: PortableTIFF())
        var asset = FilmAsset(url: url, isConverted: true)
        let frame = try await engine.preview(for: asset, colorLook: nil, flatFieldProfile: nil,
                                             rollDensityReference: nil, maxDimension: 1800, forceAnalysis: false)
        let decodes = decoder.limits.withLock { $0.count }
        func variant(_ edge: CGFloat = 720) async throws -> StudioImage {
            try await engine.variant(for: asset, colorLook: nil, flatFieldProfile: nil, rollDensityReference: nil,
                                     sourceDimension: 1800, maxDimension: edge)
        }
        // Also while the photo has no measurement of its own yet.
        _ = try await variant()
        asset.filmAnalysis = frame.analysis
        for exposure in stride(from: -1.0, through: 1, by: 0.25) {
            asset.adjustments.exposure = exposure
            _ = try await variant()
        }
        // A scan is measured in full once, and read again for the picture.
        #expect(decoder.limits.withLock { $0.count } <= decodes + 2)
        let image = try await variant(48)
        #expect(max(image.width, image.height) <= 48)
        await engine.releaseVariants()
    }
}
