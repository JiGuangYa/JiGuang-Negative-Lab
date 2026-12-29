import Foundation
import JNLCore
import JNLStudio
import Testing
@testable import JNLStudioBridge

@MainActor
struct FrameImportBridgeTests {
    @Test func pickerAndDropRequireTheReviewedRevision() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let url = session.root.appendingPathComponent("Test-track.gpx")
        try Data("""
        <gpx version="1.1"><wpt lat="0.001" lon="0.002"><time>2096-02-29T23:55:00Z</time>
        <name>試験, Test &amp; %1$@</name></wpt></gpx>
        """.utf8).write(to: url)
        #expect(FrameLog.importExtensions == ["csv", "tsv", "txt", "gpx"])
        var picked = 0
        session.platform.choosePanel = { panel in
            #expect(panel.webPicker.kind == "log")
            picked += 1
            return picked == 1 ? [] : [url]
        }
        func send(_ action: String, _ args: [String: Any] = [:]) async throws -> Bool {
            var params = args
            params["type"] = "frameLog"
            params["action"] = action
            return try await session.send("command", params)?["ok"] as? Bool == true
        }
        #expect(try await send("open"))
        #expect(try await send("set", ["id": id.uuidString, "field": "date", "text": "2096-03-01 00:55"]))
        #expect(try await send("import"))
        #expect(session.bridge.snapshot().frameLog?.preview == nil)
        #expect(try await send("import"))
        await session.bridge.store.frameImportTask?.value
        let first = try #require(session.bridge.snapshot().frameLog?.preview)
        #expect(first.changed == 0 && first.unmatched == 1)
        #expect(try await !send("reviewImport", ["offset": -841]))
        #expect(try await send("reviewImport", ["offset": 60]))
        let preview = try #require(session.bridge.snapshot().frameLog?.preview)
        #expect(preview.changed == 1 && preview.matches.first?.id == id)
        #expect(try await !send("applyImport", ["id": first.id.uuidString]))
        #expect(try await send("cancelImport"))
        #expect(session.bridge.snapshot().frameLog?.rows.first?.values[5] == "")
        try await session.send("command", ["type": "import", "paths": [url.path]])
        await session.bridge.store.frameImportTask?.value
        #expect(try await send("reviewImport", ["offset": 60]))
        #expect(try await send("reviewImport", ["id": id.uuidString]))
        #expect(session.bridge.snapshot().frameLog?.preview?.changed == 0)
        #expect(try await send("reviewImport", ["id": id.uuidString]))
        let current = try #require(session.bridge.snapshot().frameLog?.preview)
        #expect(try await send("applyImport", ["id": current.id.uuidString]))
        #expect(session.bridge.snapshot().frameLog?.rows.first?.values[5] == "試験, Test & %1$@")
        #expect(try await send("close"))
        #expect(session.bridge.store.rolls.count == 1 && picked == 2)
    }
}
