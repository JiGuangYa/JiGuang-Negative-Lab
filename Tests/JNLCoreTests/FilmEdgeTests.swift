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
        #expect(changed.filmEdgeChoice == nil && !changed.preserveSprockets)
        var toggled = adjustment
        toggled.setFilmEdgeChoice(.none)
        toggled.setFilmEdgeChoice(.own)
        #expect(toggled == adjustment)
        let originalJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(adjustment)) as? NSDictionary
        let toggledJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(toggled)) as? NSDictionary
        #expect(originalJSON == toggledJSON)
        changed.setFilmEdgeChoice(.roll)
        #expect(changed.filmEdgeChoice == FilmEdgeChoice.roll && !changed.preserveSprockets)
        changed.filmEdgeChoice = FilmEdgeChoice.none
        #expect(!changed.preserveSprockets && changed.resolvedFilmEdgeChoice == .none)
        changed.setFilmEdgeChoice(.own)
        changed.preserveSprockets = false
        #expect(changed.filmEdgeChoice == nil && changed.resolvedFilmEdgeChoice == FilmEdgeChoice.none)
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

    @Test func tracedContoursKeepBellHowellEndsAndRepairDust() throws {
        let width = 256, height = 192
        var rgba = [Float](repeating: 0.02, count: width * height * 4)
        func set(_ x: Int, _ y: Int, _ value: Float) {
            let i = (y * width + x) * 4
            rgba[i] = value; rgba[i + 1] = value * 0.35; rgba[i + 2] = value * 0.1; rgba[i + 3] = 1
        }
        for y in 8..<184 { for x in 20..<236 { set(x, y, 0.22) } }
        for row in [28, 164] {
            for centre in stride(from: 48, through: 198, by: 30) {
                for y in -8...8 {
                    let ay = abs(y)
                    let half = ay <= 5 ? 5 : Int(round(5 - 2 * Double(ay - 5) * Double(ay - 5) / 9))
                    for x in -half...half where centre + x >= 0 && centre + x < width { set(centre + x, row + y, 1) }
                }
            }
        }
        // A dark hair reaching one hole's side must not turn into a notch.
        set(48, 28, 0.02)
        let outline = try #require(FilmEdgeDetector.outlines(
            rgba: rgba, width: width, height: height,
            aperture: .init(x: 0.08, y: 0.08, width: 0.84, height: 0.84), minimumLongEdge: 0
        ))
        #expect(outline.holes.count >= 8)
        let bell = try #require(outline.holes.first)
        #expect(bell.contour.count >= 4)
        #expect(bell.bounds.width > 0.025 && bell.bounds.height > 0.045)
        #expect(outline.frameContour == nil || outline.frameContour!.count >= 4)
    }

    @Test func clippedContourAtImageEdgeRemainsRenderable() {
        let hole = FilmEdgeHole(points: [
            .init(x: 0, y: 0.42), .init(x: 0.035, y: 0.42),
            .init(x: 0.035, y: 0.58), .init(x: 0, y: 0.58)
        ], pixelSize: .init(width: 3000, height: 2000))
        #expect(hole.isValid)
        #expect(hole.coverage(at: .init(x: 0.01, y: 0.5)) == 1)
    }

    @Test func hairsAndFreeSpecksDoNotMakeContourNotches() throws {
        let width = 256, height = 192
        func scan(hairWidth: Int, hairLength: Int) -> [Float] {
            var rgba = [Float](repeating: 0.02, count: width * height * 4)
            func set(_ x: Int, _ y: Int, _ value: Float) {
                guard x >= 0, x < width, y >= 0, y < height else { return }
                let i = (y * width + x) * 4
                rgba[i] = value; rgba[i + 1] = value * 0.35; rgba[i + 2] = value * 0.1; rgba[i + 3] = 1
            }
            for y in 8..<184 { for x in 20..<236 { set(x, y, 0.22) } }
            for row in [28, 164] {
                for centre in stride(from: 48, through: 198, by: 30) {
                    for y in -8...8 {
                        let ay = abs(y), half = ay <= 5 ? 5 : Int(round(5 - 2 * Double(ay - 5) * Double(ay - 5) / 9))
                        for x in -half...half { set(centre + x, row + y, 1) }
                    }
                }
            }
            for y in 28..<(28 + hairLength) { for x in 48 - hairWidth..<48 { set(x, y, 0.02) } }
            set(110, 28, 0.02)
            return rgba
        }
        for (hairWidth, hairLength) in [(2, 12), (4, 12), (8, 14), (3, 40)] {
            let result = try #require(FilmEdgeDetector.outlines(
                rgba: scan(hairWidth: hairWidth, hairLength: hairLength), width: width, height: height,
                aperture: .init(x: 0.08, y: 0.08, width: 0.84, height: 0.84), minimumLongEdge: 0
            ))
            #expect(result.holes.count >= 8)
            let first = try #require(result.holes.first)
            #expect(first.bounds.width > 0.025)
        }
    }

    @Test func contourFeatherUsesSourcePixelsInBothDirections() {
        let size = FilmEdgePixelSize(width: 300, height: 200)
        let hole = FilmEdgeHole(points: [
            .init(x: 0.2, y: 0.3), .init(x: 0.8, y: 0.3),
            .init(x: 0.8, y: 0.7), .init(x: 0.2, y: 0.7)
        ], pixelSize: size)
        let x = hole.coverage(at: .init(x: 0.8 + 1 / 300.0, y: 0.5), featherPixels: 2)
        let y = hole.coverage(at: .init(x: 0.5, y: 0.7 + 1 / 200.0), featherPixels: 2)
        #expect(abs(x - y) < 0.02)
    }

    @Test func allFilmEdgeChoiceTransitionsRestoreStoredState() throws {
        let base = FilmAdjustments()
        for start in FilmEdgeChoice.allCases {
            for end in FilmEdgeChoice.allCases where start != end {
                var value = base
                value.setFilmEdgeChoice(start)
                let before = value
                value.setFilmEdgeChoice(end)
                value.setFilmEdgeChoice(start)
                #expect(value == before)
                let beforeJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(before)) as? NSDictionary
                let afterJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSDictionary
                #expect(beforeJSON == afterJSON)
            }
        }
    }
}
