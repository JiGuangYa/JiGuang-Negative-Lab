import Foundation
import JNLCore
import Testing
@testable import JNLRender

@Suite struct FilmEdgeCompositorTests {
    private func raster(_ width: Int, _ height: Int, _ value: SIMD4<Float>) throws -> LinearImage {
        try LinearImage(width: width, height: height, pixels: Array(repeating: value, count: width * height))
    }

    @Test func matteCompositorUsesBorderToneInsteadOfEdgePixels() throws {
        let picture = try raster(4, 3, SIMD4(1, 0, 0, 1))
        let matte = FilmEdgeMatte(size: .init(width: 2, height: 2), values: Data(repeating: 255, count: 4))
        let geometry = try FilmEdgeGeometry(
            edgeSize: .init(width: 8, height: 6),
            corners: [
                .init(x: 0.25, y: 0.25), .init(x: 0.75, y: 0.25),
                .init(x: 0.75, y: 0.75), .init(x: 0.25, y: 0.75)
            ], pictureSize: .init(width: 4, height: 3)
        )
        let result = try Renderer.compositeFilmEdge(
            picture: picture, geometry: geometry, matte: matte, borderTone: .charcoal
        )
        let paper = NegativeBorderTone.charcoal.linearPaperColor
        let outside = result.pixels[0]
        #expect(abs(Double(outside.x) - paper.red) < 0.02)
        #expect(abs(Double(outside.y) - paper.green) < 0.02)
        #expect(abs(Double(outside.z) - paper.blue) < 0.02)
        let inside = result.pixels[3 * 8 + 3]
        #expect(inside.x > 0.9 && inside.y < 0.1 && inside.z < 0.1)
    }

    @Test func contourMatteBuildsOneCoverageMaskPerDestination() throws {
        let picture = try raster(16, 12, SIMD4(1, 0, 0, 1))
        let contour = [
            NormalizedPoint(x: 0.10, y: 0.10), NormalizedPoint(x: 0.30, y: 0.10),
            NormalizedPoint(x: 0.30, y: 0.35), NormalizedPoint(x: 0.10, y: 0.35)
        ]
        let matte = FilmEdgeMatte(size: .init(width: 100, height: 80), holes: [
            FilmEdgeHole(points: contour, pixelSize: .init(width: 100, height: 80))
        ])
        let geometry = try FilmEdgeGeometry(
            edgeSize: .init(width: 100, height: 80),
            corners: [
                .init(x: 0.35, y: 0.2), .init(x: 0.65, y: 0.2),
                .init(x: 0.65, y: 0.8), .init(x: 0.35, y: 0.8)
            ], pictureSize: .init(width: 16, height: 12)
        )
        let result = try Renderer.compositeFilmEdge(
            picture: picture, geometry: geometry, matte: matte, borderTone: .warmWhite
        )
        #expect(result.pixels.count == geometry.outputSize.width * geometry.outputSize.height)
        #expect(result.pixels.contains { $0.x > 0.7 && $0.y > 0.7 })
    }
}
