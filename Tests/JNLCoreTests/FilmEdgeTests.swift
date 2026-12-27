import Foundation
import Testing
@testable import JNLCore

@Suite("Film edge model")
struct FilmEdgeTests {
    @Test func oldAdjustmentDecodesAsOwnWithoutNewField() throws {
        let json = #"{"exposure":0,"contrast":0,"highlights":0,"shadows":0,"whites":0,"blacks":0,"temperature":0,"tint":0,"saturation":0,"gamma":1,"preserveSprockets":true,"borderTone":"warmWhite"}"#
        let adjustment = try JSONDecoder().decode(FilmAdjustments.self, from: Data(json.utf8))
        #expect(adjustment.filmEdgeChoice == nil)
        #expect(adjustment.resolvedFilmEdgeChoice == .own)
        var changed = adjustment
        changed.setFilmEdgeChoice(.none)
        #expect(changed.filmEdgeChoice == FilmEdgeChoice.none && !changed.preserveSprockets)
        changed.setFilmEdgeChoice(.roll)
        #expect(changed.filmEdgeChoice == .roll && changed.preserveSprockets)
        changed.setFilmEdgeChoice(.own)
        changed.preserveSprockets = false
        #expect(changed.resolvedFilmEdgeChoice == .own)
    }

    @Test func sourceSnapshotValidatesCornersAndMatte() throws {
        let matte = FilmEdgeMatte(size: .init(width: 2, height: 2), values: Data([0, 255, 255, 0]))
        let source = FilmEdgeSourceSnapshot(
            assetID: UUID(), fingerprint: "fingerprint",
            corners: [
                .init(x: 0.1, y: 0.1), .init(x: 0.9, y: 0.1),
                .init(x: 0.88, y: 0.9), .init(x: 0.12, y: 0.9)
            ], sourceSize: .init(width: 100, height: 80), matte: matte
        )
        #expect(source.isValid)
        #expect(matte.coverage(x: 1, y: 0) == 1)
        let decoded = try JSONDecoder().decode(FilmEdgeSourceSnapshot.self, from: JSONEncoder().encode(source))
        #expect(source == decoded)
        let outlined = FilmEdgeMatte(size: .init(width: 64, height: 64), holes: [
            FilmEdgeHole(center: .center, width: 0.1, height: 0.2)
        ])
        let outlinedJSON = try JSONEncoder().encode(outlined)
        #expect(outlinedJSON.count < 1_000)
    }

    @Test func tiltedOpeningAndOddTurnUseTheSameSharedGeometry() throws {
        let geometry = try FilmEdgeGeometry(
            edgeSize: .init(width: 100, height: 80),
            corners: [
                .init(x: 0.1, y: 0.1), .init(x: 0.9, y: 0.12),
                .init(x: 0.88, y: 0.9), .init(x: 0.12, y: 0.88)
            ], pictureSize: .init(width: 30, height: 20),
            edgeOrientation: .init(quarterTurns: 1),
            pictureOrientation: .init(quarterTurns: 1, horizontallyMirrored: true)
        )
        #expect(geometry.outputSize.width > 0 && geometry.outputSize.height > 0)
        var inside = 0
        for y in 0..<geometry.outputSize.height {
            for x in 0..<geometry.outputSize.width where geometry.source(forOutputPixelX: x, yTopFirst: y).isPicture {
                inside += 1
            }
        }
        #expect(inside > 500)
        #expect(geometry.pictureCrop.width > 0 && geometry.pictureCrop.height > 0)
    }

    @Test func pixelAspectAndEightOrientationPairsKeepThePictureScale() throws {
        let corners = [
            NormalizedPoint(x: 0, y: 0.115), NormalizedPoint(x: 1, y: 0.115),
            NormalizedPoint(x: 1, y: 0.885), NormalizedPoint(x: 0, y: 0.885)
        ]
        let geometry = try FilmEdgeGeometry(
            edgeSize: .init(width: 1800, height: 1559), corners: corners,
            pictureSize: .init(width: 3000, height: 2000)
        )
        #expect(abs(geometry.pictureCrop.width - 1) < 0.001)
        #expect(abs(geometry.pictureCrop.height - 1) < 0.001)
        #expect(geometry.outputSize.width == 3000)
        for edgeTurns in 0...1 {
            for pictureTurns in 0...1 {
                for mirrored in [false, true] {
                    let pair = try FilmEdgeGeometry(
                        edgeSize: .init(width: 1800, height: 1559), corners: corners,
                        pictureSize: .init(width: 3000, height: 2000),
                        edgeOrientation: .init(quarterTurns: edgeTurns),
                        pictureOrientation: .init(quarterTurns: pictureTurns, horizontallyMirrored: mirrored)
                    )
                    #expect(pair.pictureCrop.width > 0 && pair.pictureCrop.height > 0)
                    let centre = pair.source(
                        forOutputPixelX: pair.outputSize.width / 2,
                        yTopFirst: pair.outputSize.height / 2
                    )
                    #expect(centre.isPicture)
                }
            }
        }
    }

    @Test func outlinedHoleHasOnlyTwoOrThreePixelsOfTransitionAt6000Pixels() {
        let size = FilmEdgePixelSize(width: 6000, height: 5200)
        let hole = FilmEdgeHole(
            center: .init(x: 0.5, y: 0.5), width: 1200 / 6000.0, height: 1800 / 5200.0,
            cornerRadiusPixels: 220, pixelSize: size
        )
        let matte = FilmEdgeMatte(size: size, holes: [hole])
        func transition(_ values: [Double]) -> Int { values.filter { $0 > 0.05 && $0 < 0.95 }.count }
        let straight = (-4...4).map { i in
            matte.coverage(at: .init(x: 0.5 + (600 + Double(i)) / 6000, y: 0.5), feather: 1.5)
        }
        let corner = (-4...4).map { i in
            matte.coverage(at: .init(x: 0.5 + (535.6 + Double(i)) / 6000, y: 0.5 + (835.6 + Double(i)) / 5200), feather: 1.5)
        }
        #expect(transition(straight) >= 1 && transition(straight) <= 3)
        #expect(transition(corner) >= 1 && transition(corner) <= 3)
    }
}
