import Foundation
import JNLCore
import Testing
@testable import JNLRender

@Suite struct FilmEdgePrototypeTests {
    private func raster(_ width: Int, _ height: Int, _ value: (Int, Int) -> SIMD4<Float>) throws -> LinearImage {
        try LinearImage(width: width, height: height, pixels: (0..<height).flatMap { y in
            (0..<width).map { x in value(x, y) }
        })
    }

    @Test func openingIsExactAndHasNoGap() throws {
        let geometry = try FilmEdgeCompositeGeometry(
            edgeSize: .init(width: 10, height: 8),
            opening: .init(x: 2, y: 2, width: 6, height: 4),
            pictureSize: .init(width: 6, height: 4)
        )
        #expect(geometry.outputSize == .init(width: 10, height: 8))
        for y in 0..<8 {
            for x in 0..<10 {
                let inside = (2..<8).contains(x) && (2..<6).contains(7 - y)
                #expect(geometry.isOpeningPixel(x, yTopFirst: y) == inside)
            }
        }
        #expect(geometry.source(forOutputPixelX: 2, yTopFirst: 5).isPicture)
        #expect(!geometry.source(forOutputPixelX: 1, yTopFirst: 5).isPicture)
    }

    @Test func rotationsAndMirrorsRemainOneToOne() throws {
        for turns in 0..<4 {
            for mirrored in [false, true] {
                let orientation = FilmEdgeOrientation(quarterTurns: turns, horizontallyMirrored: mirrored)
                for point in [(x: 0.13, y: 0.21), (x: 0.5, y: 0.5), (x: 0.87, y: 0.79)] {
                    let roundTrip = orientation.sourcePoint(for: orientation.outputPoint(for: point))
                    #expect(abs(roundTrip.x - point.x) < 1e-12)
                    #expect(abs(roundTrip.y - point.y) < 1e-12)
                }
                let geometry = try FilmEdgeCompositeGeometry(
                    edgeSize: .init(width: 7, height: 5),
                    opening: .init(x: 1, y: 1, width: 5, height: 3),
                    pictureSize: .init(width: 5, height: 3),
                    edgeOrientation: orientation,
                    pictureOrientation: orientation
                )
                let expectedSize = orientation.quarterTurns % 2 == 0
                    ? RenderSize(width: 7, height: 5) : RenderSize(width: 5, height: 7)
                #expect(geometry.outputSize == expectedSize)
                let expected = 5 * 3
                var count = 0
                for y in 0..<geometry.outputSize.height {
                    for x in 0..<geometry.outputSize.width where geometry.isOpeningPixel(x, yTopFirst: y) { count += 1 }
                }
                #expect(count == expected)
                #expect(geometry.source(forOutputPixelX: 0, yTopFirst: 0) != geometry.source(forOutputPixelX: 1, yTopFirst: 1))
            }
        }
    }

    @Test func portraitPictureIsCenterCroppedWithoutApertureGap() throws {
        let geometry = try FilmEdgeCompositeGeometry(
            edgeSize: .init(width: 12, height: 8),
            opening: .init(x: 2, y: 2, width: 8, height: 4),
            pictureSize: .init(width: 4, height: 8)
        )
        #expect(geometry.pictureCrop.width == 1)
        #expect(geometry.pictureCrop.height == 0.25)
        for y in 2..<6 {
            for x in 2..<10 {
                #expect(geometry.isOpeningPixel(x, yTopFirst: 7 - y))
            }
        }
    }

    @Test func nonSquarePatternKeepsBothScalesForAllOrientationPairs() throws {
        for edgeTurns in 0...1 {
            for pictureTurns in 0...1 {
                for mirrored in [false, true] {
                    let edgeOrientation = FilmEdgeOrientation(quarterTurns: edgeTurns)
                    let pictureOrientation = FilmEdgeOrientation(quarterTurns: pictureTurns, horizontallyMirrored: mirrored)
                    let geometry = try FilmEdgeCompositeGeometry(
                        edgeSize: .init(width: 120, height: 100),
                        opening: .init(x: 20, y: 20, width: 80, height: 60),
                        pictureSize: .init(width: 30, height: 20),
                        edgeOrientation: edgeOrientation,
                        pictureOrientation: pictureOrientation
                    )
                    func picturePoint(_ x: Double, _ y: Double) -> (Double, Double) {
                        let cropped = (
                            x: geometry.pictureCrop.x + x * geometry.pictureCrop.width,
                            y: geometry.pictureCrop.y + y * geometry.pictureCrop.height
                        )
                        return pictureOrientation.sourcePoint(for: cropped)
                    }
                    let centre = picturePoint(0.5, 0.5)
                    let horizontal = picturePoint(0.6, 0.5)
                    let vertical = picturePoint(0.5, 0.6)
                    let horizontalScale = hypot(horizontal.0 - centre.0, horizontal.1 - centre.1)
                    let verticalScale = hypot(vertical.0 - centre.0, vertical.1 - centre.1)
                    #expect(horizontalScale > 0.01)
                    #expect(verticalScale > 0.01)
                    let ratio = horizontalScale / verticalScale
                    #expect(ratio.isFinite && ratio > 0.35 && ratio < 2.8)
                }
            }
        }
    }

    @Test func compatibilityCompositorUsesExplicitRasterAndPictureInsideOpening() throws {
        let edge = try raster(4, 4) { _, _ in SIMD4(0, 0, 1, 1) }
        let picture = try raster(2, 2) { _, _ in SIMD4(1, 0, 0, 1) }
        let geometry = try FilmEdgeCompositeGeometry(
            edgeSize: .init(width: 4, height: 4), opening: .init(x: 1, y: 1, width: 2, height: 2), pictureSize: .init(width: 2, height: 2)
        )
        let result = try Renderer.compositeFilmEdge(edge: edge, picture: picture, geometry: geometry)
        for y in 0..<4 {
            for x in 0..<4 {
                let p = result.pixels[y * 4 + x]
                let inside = (1..<3).contains(x) && (1..<3).contains(3 - y)
                #expect(inside ? p.x == 1 && p.z == 0 : p.x == 0 && p.z == 1)
            }
        }
    }

    @Test func matteCompositorUsesBorderToneInsteadOfEdgePixels() throws {
        let picture = try raster(4, 3) { _, _ in SIMD4(1, 0, 0, 1) }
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

    @Test func plainPhotoRenderHasNoEdgePrototypeSideEffects() throws {
        let picture = try raster(6, 4) { x, y in SIMD4(Float(x) / 5, Float(y) / 3, 0.25, 1) }
        var request = RenderRequest(source: picture, isConverted: false, target: .export(.standardJPEG))
        request.adjustments.preserveSprockets = false
        let before = try Renderer.render(request).image.data
        let edge = try raster(8, 6) { _, _ in SIMD4(0, 1, 0, 1) }
        let geometry = try FilmEdgeCompositeGeometry(
            edgeSize: .init(width: 8, height: 6), opening: .init(x: 1, y: 1, width: 6, height: 4), pictureSize: .init(width: 6, height: 4)
        )
        _ = try Renderer.compositeFilmEdge(edge: edge, picture: picture, geometry: geometry)
        let after = try Renderer.render(request).image.data
        #expect(before == after)
    }
}
