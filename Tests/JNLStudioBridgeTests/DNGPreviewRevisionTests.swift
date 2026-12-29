import Foundation
import JNLCore
import JNLRender
import JNLStudio
import Testing
@testable import JNLStudioBridge

private struct PreviewWindowDecoder: ScanHeaderReader {
    func metadata(for url: URL) -> ImageMetadata {
        ImageMetadata(pixelWidth: 128, pixelHeight: 96, sourceOrientation: 6)
    }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        throw RenderError.invalidSettings
    }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?,
                legacyDNGPreview: Bool) throws -> DecodedScan {
        let sample: Float = maxDimension == nil ? 1 : legacyDNGPreview ? 0.25 : 0.75
        let image = try LinearImage(width: 1, height: 1, pixels: [SIMD4(sample, sample, sample, 1)])
        return DecodedScan(image, metadata: metadata(for: url), input: .raw(lensCorrection: false, preview: true))
    }
}

struct DNGPreviewRevisionTests {
    @Test func oldAndNewImportsDoNotSharePreviewPixels() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).DNG")
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = PortableEngine(decoder: PreviewWindowDecoder(), encoder: PortableTIFF())
        let renamed = url.appendingPathExtension("nef")
        let imports = await engine.importSources([url, renamed])
        let fresh = try #require(imports.first)
        #expect(fresh.dngPreviewRevision == 1 && imports.last?.dngPreviewRevision == nil)
        #expect(fresh.virtualCopy(index: 1, filename: "copy").dngPreviewRevision == 1)

        var old = FilmAsset(url: url, isConverted: true, filmAnalysis: .fallback,
                            rawSourceOrientation: .sensor, rawEXIFOrientation: 6)
        old.filmAnalysis?.rawDecodeRevision = .extendedHighlights
        old.adjustments.exposure = -0.75
        old.isLocked = true
        let jobs = [old, fresh].map { ExportJob(asset: $0, destinationURL: url.appendingPathExtension("tif"),
                                                recipe: .archivalTIFF) }
        let data = try JSONEncoder().encode(ExportQueueDocument(jobs: jobs))
        let saved = try JSONDecoder().decode(ExportQueueDocument.self, from: data).jobs.map(\.asset)
        #expect(saved[0].dngPreviewRevision == nil && saved[0].adjustments.exposure == -0.75)
        #expect(saved[0].isLocked == true && saved[0].filmAnalysis?.rawDecodeRevision == .extendedHighlights)
        #expect(saved[1].dngPreviewRevision == 1)
        for index in [0, 1, 0] {
            let request = try await engine.request(saved[index], nil, nil, nil, .preview(longEdge: 56))
            #expect(request.source.pixels[0].x == (index == 0 ? 0.25 : 0.75))
            #expect(request.rawSourceOrientation == .sensor && request.rawOrientationFlag == 6)
        }
        for asset in saved {
            let request = try await engine.request(asset, nil, nil, nil, .export(.archivalTIFF))
            #expect(request.source.pixels[0].x == 1)
            #expect(request.analysis == asset.filmAnalysis)
        }
        // A renamed original keeps its decoder revision, even if the extension changed.
        try FileManager.default.moveItem(at: url, to: renamed)
        defer { try? FileManager.default.removeItem(at: renamed) }
        old.relink(to: renamed, info: nil)
        let request = try await engine.request(old, nil, nil, nil, .preview(longEdge: 56))
        #expect(request.source.pixels[0].x == 0.25)
    }
}
