import Foundation
import JNLCore
@testable import JNLStudio
import JNLRender
import Testing
@testable import JNLStudioBridge

@MainActor
struct PreviewPageBridgeTests {
    @Test func aPhotoRenderedAheadIsSentAtOnceAndLooksLikeItsPreview() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        store.pageDelay = .milliseconds(10)
        let second = session.root.appendingPathComponent("Negative 02.png")
        try Data([2]).write(to: second)
        try await session.send("command", ["type": "import", "paths": [second.path]])
        #expect(store.filteredAssets.count == 1)
        await store.selectSection(.allPhotos)
        await store.awaitPreview()
        let photos = store.filteredAssets
        try #require(photos.count == 2)
        await store.selectAsset(photos[0].id)
        for _ in 0..<800 where store.previewPage(for: photos[1]) == nil { try await Task.sleep(for: .milliseconds(5)) }
        let page = try #require(store.previewPage(for: photos[1])?.storage as? RenderedPixels)

        store.selectAssetWithoutWaiting(photos[1].id)
        let state = session.bridge.snapshot()
        // The shape of the photo is known and its histogram is not.
        #expect(state.picture != nil && state.histogram == nil)
        let id = UUID()
        try await session.send("preview", ["assetID": photos[1].id.uuidString, "purpose": "preview", "revision": 1,
                                           "maxDimension": 3600, "original": false], id: id)
        for _ in 0..<800 where session.sizes["preview"] == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(session.sizes["preview"] == [page.width, page.height])
        await store.awaitPreview()
        let preview = try #require(store.previewImage?.storage as? RenderedPixels)
        #expect(preview.width == page.width && preview.data == page.data)
        #expect(session.bridge.snapshot().picture == state.picture && session.bridge.snapshot().histogram != nil)

        // The thumbnail bridges the time for photos that are not ready.
        try await store.loadThumbnailReportingFailure(for: photos[1])
        try await session.send("preview", ["assetID": photos[1].id.uuidString, "purpose": "previewAhead", "revision": 2, "draft": true,
                                           "maxDimension": 320, "original": false, "reference": "current"])
        for _ in 0..<800 where session.sizes["previewAhead"] == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect((session.sizes["previewAhead"]?.max() ?? 999) <= 240)
    }
}
