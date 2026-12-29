import Foundation
import JNLCore
import JNLStudio
@testable import JNLStudioBridge
import Testing

@MainActor
struct LiveStorageBridgeTests {
    @Test func aMissingPickerPathWithoutATrailingSlashCannotDisappearFromAnImport() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let selected = try await session.load()
        let offline = session.root.appendingPathComponent("Scans", isDirectory: true)
        let other = session.root.appendingPathComponent("Other.png")
        try Data([2]).write(to: other)
        try await session.send("command", ["type": "import", "paths": [offline.path, other.path]])
        session.bridge.publish()
        #expect(session.bridge.snapshot().selectedAssetID == selected)
        let errors = session.messages.filter { $0["event"] as? String == "studio.error" }
        let payload = errors.last?["payload"] as? [String: Any]
        let details = payload?["details"] as? [[String: Any]]
        #expect(details?.first?["key"] as? String == "studio.importUnavailable")
        #expect(details?.first?["arguments"] as? [String] == ["Scans"])
    }

    @Test func lostDestinationKeepsTheDraftAndOffersAnotherFolder() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let bridge = session.bridge
        try await session.send("command", ["type": "convert"])
        await bridge.store.awaitPreview()
        try await session.send("command", ["type": "prepareExport"])
        let folder = session.root.appendingPathComponent("Drive", isDirectory: true)
        let recipe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.standardJPEG))
        let export: [String: Any] = ["type": "export", "ids": [id.uuidString], "recipe": recipe, "folder": folder.path]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await session.send("command", ["type": "checkExport", "recipe": recipe, "folder": folder.path])
        try FileManager.default.removeItem(at: folder)
        try await session.send("command", export)
        bridge.publish()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(bridge.snapshot().exportDraftIDs == [id] && bridge.snapshot().exportJobs.isEmpty)
        let errors = session.messages.filter { $0["event"] as? String == "studio.error" }
        let payload = errors.last?["payload"] as? [String: Any]
        let details = payload?["details"] as? [[String: Any]]
        #expect(details?.first?["key"] as? String == "studio.reviewFolder")
        guard bridge.snapshot().exportJobs.isEmpty else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await session.send("command", export)
        #expect(bridge.snapshot().exportDraftIDs == nil && bridge.snapshot().exportJobs.count == 1)
        let deadline = ContinuousClock.now + .seconds(20)
        while bridge.store.pendingExportCount > 0, ContinuousClock.now < deadline { await Task.yield() }
        #expect(bridge.store.exportJobs.first?.status == .completed)
    }
}
