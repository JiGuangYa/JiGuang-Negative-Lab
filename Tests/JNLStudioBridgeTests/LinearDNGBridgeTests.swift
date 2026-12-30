import Foundation
import JNLCore
@testable import JNLStudio
@testable import JNLStudioBridge
import Testing

@MainActor
struct LinearDNGBridgeTests {
    @Test func selectedNegativeUsesRealQueueAndDismissedDraftCannotRepeat() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let store = session.bridge.store
        store.mutateSelectedAsset {
            $0.isConverted = true
            $0.adjustments.preserveSprockets = false
            $0.adjustments.rotationQuarterTurns = 1
        }
        let draft = ExportRecipe(maxLongEdge: 256, embedsMetadata: false, linearDNG: true)
        let recipe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft))
        let folder = session.root.appendingPathComponent("DNG")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let command: [String: Any] = ["type": "export", "recipe": recipe, "folder": folder.path, "ids": [id.uuidString]]
        try await session.send("command", ["type": "prepareExport"])
        try #require(session.bridge.snapshot().exportDraftIDs == [id])
        try await session.send("command", ["type": "checkExport", "recipe": recipe, "folder": folder.path])
        await store.exportCheckTask?.value
        #expect(store.exportPreflight?.files == 1)
        let accepted = try await session.send("command", command)
        try #require(accepted?["ok"] as? Bool == true)
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        try #require(job.status == .completed && job.recipe == draft.normalized)
        #expect(job.filename == "Negative 01-negative.dng")
        let data = try Data(contentsOf: job.destinationURL)
        #expect(data.starts(with: [73, 73, 42, 0]))
        #expect(data.range(of: Data("JNL Linear Negative".utf8)) != nil)
        #expect(data.range(of: Data("Negative 01".utf8)) == nil)
        let stale = try await session.send("command", command)
        #expect(stale?["ok"] as? Bool == false)
        #expect(store.exportJobs.count == 1 && store.exportRecipe == draft)
    }
}
