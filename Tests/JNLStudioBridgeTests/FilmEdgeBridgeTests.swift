import Foundation
import JNLCore
@testable import JNLStudio
import Testing
@testable import JNLStudioBridge

@MainActor
struct FilmEdgeBridgeTests {
    private func edge(of asset: UUID) -> FilmEdgeSourceSnapshot {
        let size = FilmEdgePixelSize(width: 3600, height: 2400)
        func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [NormalizedPoint] {
            [.init(x: x, y: y), .init(x: x + w, y: y), .init(x: x + w, y: y + h), .init(x: x, y: y + h)]
        }
        let holes = [0.2, 0.7].flatMap { x in [0.02, 0.9].map { FilmEdgeHole(contour: box(x, $0, 0.05, 0.08), pixelSize: size) } }
        return FilmEdgeSourceSnapshot(assetID: asset, fingerprint: "", corners: box(0.15, 0.15, 0.7, 0.7), sourceSize: size, matte: .init(size: size, holes: holes))
    }

    @Test func thePageGetsTheOutlineAndColoursOfTheFilmAroundThePicture() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        await store.awaitPreview()
        let asset = try #require(store.selectedAsset), roll = try #require(store.selectedAssetRoll)
        #expect(session.bridge.snapshot().filmEdgeMount == nil && session.bridge.snapshot().filmEdge?.candidates == [])
        #expect(store.setFilmEdgeSource(edge(of: asset.id), ofRoll: roll.id))
        store.mutateAsset(asset.id) { $0.isConverted = true }
        try await session.send("command", ["type": "filmEdge", "action": "setChoice", "choice": "roll"])
        await store.awaitPreview()
        let state = session.bridge.snapshot()
        let mount = try #require(state.filmEdgeMount), picture = try #require(store.previewImage)
        #expect(state.filmEdge?.sourceAssetID == asset.id && state.filmEdge?.candidates == [asset.id])
        #expect(abs(mount.pictureFrame.width * Double(mount.canvas.width) - Double(picture.width)) < 0.01)
        #expect(mount.holes.components(separatedBy: "M").count == 5 && mount.holes.hasSuffix("Z"))
        // The colours of the export, encoded for the screen.
        #expect(mount.film == "rgb(34 31 29)")
        #expect(mount.paper == "rgb(247 243 236)")
        try await session.send("command", ["type": "filmEdge", "action": "clearSource"])
        #expect(session.bridge.snapshot().filmEdgeMount == nil)
        try await session.send("command", ["type": "undo"])
        #expect(session.bridge.snapshot().filmEdgeMount?.holes == mount.holes)
    }
}
