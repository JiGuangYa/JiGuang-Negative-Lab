import Foundation
import JNLCore
import JNLRender
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct MeasuredFilmEdgeBridgeTests {
    /// The preview deliberately has no edges. Only a request for the
    /// original can prove the presence of the rebate.
    private struct Negative: ScanHeaderReader {
        func metadata(for url: URL) throws -> ImageMetadata { .init(pixelWidth: 1024, pixelHeight: 1024) }
        func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
            let side = maxDimension == nil ? 1024 : 96
            var pixels = [SIMD4<Float>](repeating: SIMD4(0.74, 0.41, 0.20, 1), count: side * side)
            if maxDimension == nil {
                for y in 52..<972 {
                    for x in 52..<972 {
                        pixels[y * side + x] = SIMD4(0.18 + Float(x) / 3000, 0.1 + Float(y) / 5000, 0.09, 1)
                    }
                }
            }
            return DecodedScan(try LinearImage(width: side, height: side, pixels: pixels),
                               metadata: .init(pixelWidth: 1024, pixelHeight: 1024))
        }
    }

    @Test func explicit120IsMeasuredOnceAndReachesTheStageAndPrint() async throws {
        let session = try Session()
        defer { session.cleanup() }
        session.bridge = StudioBridge(platform: session.platform, version: "1.0",
            makeEngine: { PortableEngine(decoder: Negative(), encoder: PortableTIFF()) },
            post: { _ in }, pixels: { _, _ in })
        let id = try await session.load()
        let store = session.bridge.store
        await store.awaitPreview()
        store.mutateAsset(id) {
            $0.isConverted = true
            var analysis = FilmAnalysis.fallback
            analysis.manualAperture = .init(x: 0.05, y: 0.05, width: 0.90, height: 0.9)
            $0.filmAnalysis = analysis
        }
        try await session.send("command", ["type": "filmEdge", "action": "setChoice", "choice": "roll"])
        await store.awaitPreview()
        let read = ["type": "filmEdge", "action": "chooseSource", "sourceID": id.uuidString]
        try await session.send("command", read)
        await store.filmEdgeMeasurementTask?.value
        #expect(store.filmEdgeMeasurement.reason == "noWholeHolesOnBothSides")
        try await session.send("command", read.merging(["format": "unperforated120"]) { _, new in new })
        await store.filmEdgeMeasurementTask?.value
        #expect(store.filmEdgeMeasurement.phase == .ready && store.filmEdgeMeasurement.progress == 1)
        let asset = try #require(store.selectedAsset)
        let edge = try #require(store.filmEdge(around: asset))
        let state = session.bridge.snapshot()
        #expect(edge.matte == nil && edge.filmBounds == .wholeFrame)
        #expect(state.filmEdge?.sourceFormat == .unperforated120)
        let stage = try #require(state.filmEdgeMount)
        #expect(stage.holes.isEmpty && abs(stage.pictureFrame.width - 920 / 1024.0) < 0.02)
        let render = try #require(store.comparisonRender(nil, for: asset))
        let bare = try await store.comparisonImage(render, maxDimension: 256)
        let print = try await store.contactPicture(render, maxDimension: 256)
        #expect(print.width > bare.width && print.height > bare.height)
        let size = store.filmEdgeCanvas(around: asset, picture: bare.size)
        #expect(Int(size.width) == print.width && Int(size.height) == print.height)
        store.beginPhotoPrint()
        defer { store.endPhotoPrint() }
        func previewWidth() async throws -> Int {
            _ = try await store.photoPrintPreview(.init(), page: 0, maxDimension: 256)
            return try #require(store.photoPrintPicture?.raster.width)
        }
        #expect(try await previewWidth() == print.width)
        try await session.send("command", ["type": "filmEdge", "action": "clearSource"])
        #expect(session.bridge.snapshot().filmEdgeMount == nil)
        #expect(try await previewWidth() == bare.width)
        try await session.send("command", ["type": "undo"])
        #expect(session.bridge.snapshot().filmEdgeMount?.holes.isEmpty == true)
        #expect(try await previewWidth() == print.width)
    }
}
