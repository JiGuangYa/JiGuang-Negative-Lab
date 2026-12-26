import Foundation
@testable import JNLStudio
import Testing
@testable import JNLStudioBridge

@MainActor
struct PhotoAlbumBridgeTests {
    @Test func thePageSeesTheAlbumsAndArrangesThem() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let second = session.root.appendingPathComponent("Negative 02.png")
        try Data([2]).write(to: second)
        try await session.send("command", ["type": "import", "paths": [second.path]])
        await store.selectSection(.allPhotos)
        store.selectAllVisible()
        let ids = store.filteredAssets.map(\.id)
        #expect(session.bridge.snapshot().photoAlbums.isEmpty && session.bridge.snapshot().albumOrder == nil)
        await store.createPhotoAlbum(named: "Portfolio", photos: ids)
        let id = try #require(store.photoAlbums.first?.id)
        store.selectAllVisible()
        var state = session.bridge.snapshot()
        #expect(state.photoAlbums.map(\.name) == ["Portfolio"] && state.photoAlbums[0].holds && state.albumOrder == true)
        #expect(state.filteredAssets == ids)

        try await session.send("command", ["type": "photoAlbum", "action": "place", "photo": ids[0].uuidString, "target": ids[1].uuidString, "after": true])
        // Both are selected, so both are carried and nothing changes.
        #expect(store.photoAlbums[0].photos == ids)
        await store.selectAsset(ids[0])
        try await session.send("command", ["type": "photoAlbum", "action": "arrange", "step": "later"])
        #expect(session.bridge.snapshot().filteredAssets == ids.reversed())
        try await session.send("command", ["type": "browse", "values": ["sortOrder": "filenameAscending"]])
        #expect(session.bridge.snapshot().albumOrder != true && session.bridge.snapshot().filteredAssets == ids)
        try await session.send("command", ["type": "browse", "values": ["albumOrder": true]])
        #expect(session.bridge.snapshot().filteredAssets == ids.reversed())
        try await session.send("command", ["type": "photoAlbum", "action": "remove"])
        state = session.bridge.snapshot()
        #expect(state.filteredAssets == [ids[1]])
        try await session.send("command", ["type": "photoAlbum", "action": "add", "photo": ids[0].uuidString, "id": id.uuidString])
        #expect(store.photoAlbums[0].photos == [ids[1], ids[0]])
        await store.selectAsset(ids[0])
        try await session.send("command", ["type": "photoAlbum", "action": "place", "photo": ids[0].uuidString, "target": ids[1].uuidString, "after": false])
        #expect(store.photoAlbums[0].photos == ids)
    }
}
