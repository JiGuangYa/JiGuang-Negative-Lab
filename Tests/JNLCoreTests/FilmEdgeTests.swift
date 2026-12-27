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
        #expect(geometry.outputSize == .init(width: 80, height: 100))
        var inside = 0
        for y in 0..<geometry.outputSize.height {
            for x in 0..<geometry.outputSize.width where geometry.source(forOutputPixelX: x, yTopFirst: y).isPicture {
                inside += 1
            }
        }
        #expect(inside > 2_000)
        #expect(geometry.pictureCrop.width > 0 && geometry.pictureCrop.height > 0)
    }
}
