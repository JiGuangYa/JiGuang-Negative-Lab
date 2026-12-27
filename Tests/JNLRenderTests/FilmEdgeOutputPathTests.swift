import Foundation
import Testing
@testable import JNLCore
@testable import JNLRender

@Suite("Roll film edge output paths")
struct FilmEdgeOutputPathTests {
    private func source() throws -> LinearImage {
        try LinearImage(width: 96, height: 64, pixels: (0..<96 * 64).map { i in
            let x = Float(i % 96) / 96, y = Float(i / 96) / 64
            return SIMD4<Float>(x, y, 0.25, 1)
        })
    }

    private func request(_ target: RenderTarget, snapshot: FilmEdgeSourceSnapshot?) throws -> RenderRequest {
        var adjustments = FilmAdjustments()
        adjustments.negativeConversionMethod = .densityV1
        adjustments.preserveSprockets = true
        adjustments.filmEdgeChoice = .roll
        return RenderRequest(source: try source(), adjustments: adjustments, isConverted: true,
                             analysis: .fallback, target: target, filmEdgeSource: snapshot)
    }

    private func snapshot() -> FilmEdgeSourceSnapshot {
        let size = FilmEdgePixelSize(width: 96, height: 64)
        let matte = FilmEdgeMatte(size: size, values: Data(repeating: 255, count: size.width * size.height))
        return FilmEdgeSourceSnapshot(
            assetID: UUID(), fingerprint: "test", corners: [.init(x: 0.2, y: 0.2), .init(x: 0.8, y: 0.2), .init(x: 0.8, y: 0.8), .init(x: 0.2, y: 0.8)], sourceSize: size,
            matte: matte
        )
    }

    @Test func previewThumbnailAndExportUseTheSameSnapshot() throws {
        let snapshot = snapshot()
        let plain = try Renderer.render(request(.preview(longEdge: 96), snapshot: nil)).image
        let preview = try Renderer.render(request(.preview(longEdge: 96), snapshot: snapshot)).image
        #expect(preview.width == plain.width && preview.height == plain.height)
        #expect(preview.data != plain.data)

        let thumb = try Renderer.render(request(.thumbnail(longEdge: 48), snapshot: snapshot)).image
        #expect(thumb.width > 0 && thumb.height > 0)

        let export = try Renderer.render(request(.export(.standardJPEG), snapshot: snapshot)).image
        #expect(export.width > 0 && export.height > 0)
    }

    @Test func taskLocalContextSuppliesSnapshotToRenderRequest() throws {
        let snapshot = snapshot()
        let request = try FilmEdgeRenderContext.$source.withValue(snapshot) {
            RenderRequest(source: try source(), adjustments: .neutral, isConverted: true, analysis: .fallback)
        }
        #expect(request.filmEdgeSource == snapshot)
    }
}
