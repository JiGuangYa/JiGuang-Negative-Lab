import Foundation
import Testing
import JNLCore
@testable import JNLStudio

@MainActor
struct PerspectiveCropTests {
    private let quad = [NormalizedPoint(x: 0.26, y: 0.27), .init(x: 0.72, y: 0.27),
                        .init(x: 0.72, y: 0.75), .init(x: 0.26, y: 0.75)]

    @Test(arguments: [0, 1, 2, 3], [false, true])
    func recoversBothKeystonesAndAngle(turns: Int, flipped: Bool) throws {
        var asset = FilmAsset(url: URL(fileURLWithPath: "/tmp/test.png"), isConverted: true)
        asset.adjustments.geometryOrder = .scanFirst
        asset.adjustments.preserveSprockets = false
        asset.adjustments.rotationQuarterTurns = turns
        asset.adjustments.isHorizontallyFlipped = flipped
        let initial = asset.adjustments
        asset.adjustments.straightenDegrees = 7
        asset.adjustments.keystoneVertical = 0.43
        asset.adjustments.keystoneHorizontal = -0.32
        let mapper = asset.displayMapper(aspect: 1.5)
        let points = quad.map(mapper.unclampedSourcePoint(forDisplayPoint:))
        let result = try #require(PerspectiveCrop.solve(scan: points, aspect: 1.5, adjustments: initial, analysis: nil))
        #expect(abs(result.resolvedStraightenDegrees - 7) < 0.0001)
        #expect(abs(result.resolvedKeystoneVertical - 0.43) < 0.0001)
        #expect(abs(result.resolvedKeystoneHorizontal + 0.32) < 0.0001)
        let rect = try #require(result.crop?.rect)
        #expect(abs(rect.x - 0.26) < 1e-5 && abs(rect.y - 0.27) < 1e-5)
        #expect(abs(rect.maxX - 0.72) < 1e-5 && abs(rect.maxY - 0.75) < 1e-5)
    }

    @Test func impossibleQuadMakesNoEditAndSuccessUndoesOnce() async throws {
        let library = try await DarkroomLibrary { assets in
            assets[0].adjustments.rotationQuarterTurns = 1
            assets[0].adjustments.isHorizontallyFlipped = true
        }
        defer { library.close() }
        let store = library.store
        store.beginCropEditing()
        try await library.settle()
        let before = library.asset.adjustments
        var impossible = quad
        impossible[0].x = 0.69
        #expect(!store.applyPerspective(impossible))
        #expect(store.statusMessage.contains("范围"))
        #expect(library.asset.adjustments == before)
        var corners = quad
        corners[0].x += 0.02
        corners[1].x -= 0.02
        #expect(store.applyPerspective(corners))
        #expect(library.asset.adjustments.crop != nil && library.asset.adjustments.hasGeometryCorrection)
        library.undo()
        #expect(library.asset.adjustments == before)
    }
}
