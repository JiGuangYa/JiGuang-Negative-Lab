import Foundation
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct ImportReviewBridgeTests {
    private func prompt(_ session: Session) async throws -> Prompt {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if let payload = session.messages.last(where: { $0["event"] as? String == "studio.prompt" })?["payload"] {
                return try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: payload))
            }
            await Task.yield()
        }
        throw CocoaError(.fileReadUnknown)
    }

    /// Each Session owns a distinct real bridge. Point only the first writer
    /// at the next session's temporary library and release it before opening.
    private func interrupted(in session: Session, files: [URL]) async throws {
        let closed = try await stopWriter(session, files: files)
        let deadline = ContinuousClock.now + .seconds(20)
        while !closed(), ContinuousClock.now < deadline { await Task.yield() }
        try #require(closed(), "The prior Studio must release the writer")
    }

    private func stopWriter(_ session: Session, files: [URL]) async throws -> @MainActor () -> Bool {
        let first = try Session()
        first.platform = session.platform
        defer { first.cleanup() }
        try await first.send("state")
        first.bridge.store.stopImportAt = { $0 == .prepared }
        try await first.send("command", ["type": "import", "paths": files.map(\.path)])
        #expect(first.bridge.store.rolls.count == 1)
        #expect(FileManager.default.fileExists(atPath: first.platform.storage.importRequest.path))
        return { [weak writer = first.bridge.store.libraryWriter] in writer == nil }
    }

    @Test(arguments: ["skip", "include", "cancel", "discard", "changed"])
    func reopeningRequiresAnAnswerAndRechecksCopies(_ choice: String) async throws {
        let session = try Session()
        defer { session.cleanup() }
        let folder = session.root
        let original = folder.appendingPathComponent("Original.tif")
        let renamed = folder.appendingPathComponent("Renamed.tif")
        let fresh = folder.appendingPathComponent("New.tif")
        let bytes = Data(repeating: 1, count: 31 * 65536)
        try bytes.write(to: original)
        try bytes.write(to: renamed)
        var other = bytes
        other[65536] = 9
        try other.write(to: fresh)
        let roll = FilmRoll(name: "Originals", assets: [FilmAsset(url: original)])
        try JSONEncoder().encode([roll]).write(to: session.platform.storage.library)
        try await interrupted(in: session, files: [original, renamed, fresh])
        let initial = try await session.send("state")
        let state = initial?["result"] as? [String: Any]
        let request = try #require(state?["interruptedImport"] as? [String: Any])
        let attempt = try #require(request["id"] as? String)
        let store = session.bridge.store
        #expect(request["count"] as? Int == 3 && store.rolls.count == 1)
        let wrong = try await session.send("command", ["type": "resolveImport", "id": UUID().uuidString, "discard": true])
        #expect(wrong?["ok"] as? Bool == false && store.interruptedImport != nil)
        let running = Task { @MainActor () -> Void in
            _ = try await session.send("command", ["type": "resolveImport", "id": attempt, "discard": choice == "discard"])
        }
        if choice != "discard" {
            let asked = try await prompt(session)
            #expect(asked.title.first?.arguments == ["2"])
            #expect(asked.candidates == [original.path, renamed.path + "\n↔ " + original.path])
            #expect(store.rolls.count == 1 && !store.canPerform(.undo))
            if choice == "changed" { try other.write(to: renamed) }
            if choice == "cancel" { try await session.send("command", ["type": "cancelImport"]) }
            var answer: [String: Any] = ["id": asked.id.uuidString]
            if choice == "include" || choice == "cancel" { answer["text"] = "" }
            try await session.send("respond", answer)
        }
        try await running.value
        #expect(!store.isImporting && store.interruptedImport == nil)
        #expect(!FileManager.default.fileExists(atPath: session.platform.storage.importRequest.path))
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try Data(contentsOf: renamed) == (choice == "changed" ? other : bytes))
        if choice == "skip" || choice == "include" {
            #expect(store.rolls.count == 2 && store.rolls.last?.assets.count == (choice == "include" ? 3 : 1))
            #expect(store.rolls.last?.assets.first?.url == fresh)
            try await session.send("command", ["type": "undo"])
        }
        #expect(store.rolls.count == 1 && !store.canPerform(.undo))
        let replay = try await session.send("command", ["type": "resolveImport", "id": attempt, "discard": false])
        #expect(replay?["ok"] as? Bool == false)
    }
}

extension ImportReviewBridgeTests {
    @Test func disconnectIsNotAnAnswerAndExplicitCancellationNeedsNoReply() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let first = try await session.load()
        let store = session.bridge.store
        let original = try #require(store.asset(withID: first)?.url)
        let fresh = session.root.appendingPathComponent("Another.png")
        try Data([9]).write(to: fresh)
        let running = Task { @MainActor () -> Void in
            _ = try await session.send("command", ["type": "import", "paths": [original.path, fresh.path]])
        }
        _ = try await prompt(session)
        session.bridge.disconnect()
        try await running.value
        session.messages.removeAll()
        try await session.send("state")
        let retry = try #require(session.bridge.snapshot().interruptedImport)
        #expect(store.rolls.count == 1 && store.selectedAssetID == first)
        let resuming = Task { @MainActor () -> Void in
            _ = try await session.send("command", ["type": "resolveImport", "id": retry.id.uuidString, "discard": false])
        }
        let question = try await prompt(session)
        try await session.send("command", ["type": "cancelImport"])
        let deadline = ContinuousClock.now + .seconds(15)
        while store.isImporting, ContinuousClock.now < deadline { await Task.yield() }
        #expect(!store.isImporting)
        let stale = try await session.send("respond", ["id": question.id.uuidString, "text": ""])
        try await resuming.value
        #expect(stale?["ok"] as? Bool == false)
        #expect(store.interruptedImport == nil && !FileManager.default.fileExists(atPath: store.storage.importRequest.path))
        #expect(store.rolls.count == 1 && store.selectedAssetID == first)
    }
}
