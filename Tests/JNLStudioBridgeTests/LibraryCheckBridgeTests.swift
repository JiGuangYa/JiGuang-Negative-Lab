import Foundation
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor struct LibraryCheckBridgeTests {
    @Test func reportIsReadOnlyAndConsentIsBoundToTheReport() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let url = session.root.appendingPathComponent("Frame.bmp")
        try Data([1, 2, 3]).write(to: url)
        let roll = FilmRoll(name: "Test", sourceFolder: session.root, assets: [FilmAsset(url: url, filename: "")])
        let library = session.platform.storage.library
        try JSONEncoder().encode([roll]).write(to: library)
        _ = try await session.send("state")
        let studio = session.bridge.store
        _ = studio.flushPendingSave()
        let before = try Data(contentsOf: library)
        func check() async throws -> [String: Any] {
            let started = try await session.send("command", ["type": "libraryCheck", "action": "start",
                "rollID": roll.id.uuidString, "checksums": true])
            try #require(started?["ok"] as? Bool == true)
            await studio.libraryCheckTask?.value
            let result = try await session.send("state")?["result"] as? [String: Any]
            let report = try #require(result?["libraryCheck"] as? [String: Any])
            try #require(report["phase"] as? String == "ready")
            return report
        }
        let first = try await check()
        let current = try await check()
        let rows = try #require(current["items"] as? [[String: Any]])
        #expect(rows.contains { $0["change"] as? String == "filename" })
        func consent(_ report: [String: Any]) async throws -> Bool {
            let token = try #require(report["id"] as? String)
            let response = try await session.send("command", ["type": "libraryCheck", "action": "apply",
                "id": token, "change": "filename"])
            return response?["ok"] as? Bool == true
        }
        #expect(try await !consent(first))
        #expect(try Data(contentsOf: library) == before)
        #expect(try await consent(current))
        await studio.libraryCheckTask?.value
        #expect(studio.rolls[0].assets[0].filename == "Frame.bmp")
        #expect(try await !consent(current))
        try await session.send("command", ["type": "undo"])
        #expect(studio.rolls[0].assets[0].filename.isEmpty)
    }
}
