import Foundation
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

/// The portable Studio has no Mac language bundle. Test the JSON a page receives.
@MainActor
struct EditHistoryBridgeTests {
    @Test func actionNamesSurviveTheWireAndTheUndoBoundary() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        try await session.send("command", ["type": "convert"])
        try await session.send("command", ["type": "adjust", "id": id.uuidString, "values": ["exposure": 0.5]])
        let result = try #require(try await session.send("state")?["result"] as? [String: Any])
        let steps = try #require(result["editHistory"] as? [[String: Any]])
        #expect(steps.compactMap { $0["name"] as? String } == ["导入胶片", "去色罩", "曝光"])
        let keys = steps.compactMap { ($0["nameParts"] as? [[String: Any]])?.first?["key"] as? String }
        #expect(keys.count == steps.count)
        #expect(keys.last == "inspector.exposure")
        try await session.send("command", ["type": "undo"])
        let notice = session.bridge.store.statusNotice
        #expect(notice.parts.first?.key == "studio.undone")
        #expect(notice.parts.last?.key == "inspector.exposure")
        let undone = try #require(try await session.send("state")?["result"] as? [String: Any])
        #expect((undone["redoTarget"] as? [[String: Any]])?.first?["key"] as? String == "inspector.exposure")
        try await session.send("command", ["type": "redo"])
        #expect(session.bridge.store.statusNotice.parts.last?.key == "inspector.exposure")
    }

    @Test func newAlbumSuggestionIsLocalizableAndRenameIsLiteral() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        func prompt() async throws -> Prompt {
            let payload = try #require(session.messages.last { $0["event"] as? String == "studio.prompt" }?["payload"])
            return try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        await store.createPhotoAlbum(named: "Album 1")
        try await session.send("command", ["type": "photoAlbum", "action": "create", "stem": "Album"])
        let first = try await prompt()
        #expect(first.initialText?.first?.key == "studio.photoAlbumName")
        #expect(first.initialText?.last?.arguments == [" 2"])
        let text = "studio.photoAlbumName “%@” · \u{0024}1"
        try await session.send("respond", ["id": first.id.uuidString, "text": text])
        let deadline = ContinuousClock.now + .seconds(5)
        while store.photoAlbums.count < 2 && ContinuousClock.now < deadline { await Task.yield() }
        let album = try #require(store.selectedPhotoAlbum)
        #expect(album.name == text)
        try await session.send("command", ["type": "photoAlbum", "action": "rename", "id": album.id.uuidString])
        let rename = try await prompt()
        #expect(rename.initialText?.first?.key == "studio.literal")
        #expect(rename.initialText?.first?.arguments == [text])
    }
}

extension EditHistoryBridgeTests {
    @Test func studioCommandsPreserveSmartAlbumNamesAndRejectAStalePrompt() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let bridge = session.bridge, store = bridge.store
        func send(_ command: [String: Any]) async throws {
            let response = try await session.send("command", command)
            try #require(response?["ok"] as? Bool == true)
        }
        func prompt() throws -> Prompt {
            let json = try #require(session.messages.last { $0["event"] as? String == "studio.prompt" }?["payload"])
            return try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: json))
        }
        try await send(["type": "mark", "value": ["rating": 5]])
        try await send(["type": "album", "action": "new"])
        let initial = "command.restoreFade", edited = "还原褪色%@ · $&"
        try await send(["type": "album", "action": "save", "name": initial])
        let original = try #require(store.selectedAlbum)
        let first = try #require(bridge.snapshot().editHistory?.last)
        #expect(first.nameParts.first?.key == "history.newSmartAlbum")
        #expect(first.nameParts.last?.arguments == [" · " + initial])
        try await send(["type": "album", "action": "edit", "id": original.id.uuidString])
        var changed = original
        changed.name = edited
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(changed))
        try await send(["type": "album", "action": "change", "album": json])
        try await send(["type": "album", "action": "save"])
        #expect(bridge.snapshot().undoTarget?.first?.key == "history.renameSmartAlbum")
        #expect(bridge.snapshot().undoTarget?.last?.arguments == [" · " + edited])
        let delete = ["type": "album", "action": "delete", "id": original.id.uuidString]
        try await send(delete)
        let stale = try prompt()
        try await send(["type": "undo"])
        try await session.send("respond", ["id": stale.id.uuidString, "text": ""])
        // A completion for a different revision cannot delete the current album.
        try await send(["type": "album", "action": "edit", "id": original.id.uuidString])
        #expect(bridge.snapshot().albumDraft?.album == original)
        try await send(["type": "album", "action": "cancel"])
        try await send(["type": "redo"])
        try await send(delete)
        let live = try prompt()
        try await session.send("respond", ["id": live.id.uuidString, "text": ""])
        let deadline = ContinuousClock.now + .seconds(20)
        while !store.smartAlbums.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        try #require(store.smartAlbums.isEmpty)
        let removed = try #require(bridge.snapshot().editHistory?.last)
        #expect(removed.position == first.position + 2 && removed.nameParts.first?.key == "history.deleteSmartAlbum")
        try await send(["type": "jumpToStep", "id": first.id.uuidString])
        #expect(bridge.snapshot().smartAlbums == [original] && bridge.snapshot().canRedo)
        try await send(["type": "jumpToStep", "id": removed.id.uuidString])
        #expect(bridge.snapshot().smartAlbums.isEmpty && !bridge.snapshot().canRedo)
        try await send(["type": "undo"])
        #expect(bridge.snapshot().smartAlbums == [changed] && bridge.snapshot().redoTarget == removed.nameParts)
    }
}
