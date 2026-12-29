import Foundation
import JNLCore
@testable import JNLStudio
@testable import JNLStudioBridge
import Testing

@MainActor
struct LiveStorageDestinationBridgeTests {
    @Test func nativePickerBindsImmediatelyAndCanExplicitlyChooseTheSamePathAgain() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let bridge = session.bridge, files = FileManager.default
        try await session.send("command", ["type": "convert"])
        await bridge.store.awaitPreview()
        try await session.send("command", ["type": "prepareExport"])
        let saved = bridge.store.exportDestinationFolder
        let chosen = session.root.appendingPathComponent("Selected", isDirectory: true)
        let removed = session.root.appendingPathComponent("Detached", isDirectory: true)
        try files.createDirectory(at: chosen, withIntermediateDirectories: false)
        var picks = 0
        session.platform.choosePanel = { panel in
            guard case .exportFolder = panel else { return [] }
            picks += 1
            return [chosen]
        }
        let recipe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.standardJPEG))
        func choose() async throws {
            try await session.send("command", ["type": "checkExport", "recipe": recipe, "chooseFolder": true,
                                                "folder": bridge.snapshot().exportDestinationFolder])
        }
        try await choose()
        let path = bridge.snapshot().exportDestinationFolder
        try #require(picks == 1 && path == chosen.standardizedFileURL.path)
        #expect(bridge.store.exportDestinationFolder == saved)
        try files.moveItem(at: chosen, to: removed)
        let confirm: [String: Any] = ["type": "export", "recipe": recipe, "ids": [id.uuidString], "folder": path]
        try await session.send("command", confirm)
        bridge.publish()
        #expect(bridge.snapshot().exportDestinationFolder == path && bridge.snapshot().exportDraftIDs == [id])
        try files.createDirectory(at: chosen, withIntermediateDirectories: false)
        try await session.send("command", confirm)
        await bridge.store.exportQueueTask?.value
        #expect(bridge.snapshot().exportDraftIDs == [id] && bridge.store.exportJobs.isEmpty)
        #expect(try files.contentsOfDirectory(atPath: chosen.path).isEmpty)
        try await choose()
        await bridge.store.exportCheckTask?.value
        #expect(picks == 2 && bridge.snapshot().exportPreflight?.files == 1)
        try await session.send("command", confirm)
        await bridge.store.exportQueueTask?.value
        #expect(bridge.store.exportJobs.map(\.status) == [.completed])
        #expect(try files.contentsOfDirectory(atPath: removed.path).isEmpty)
        #expect(try files.contentsOfDirectory(atPath: chosen.path).count == 1)
    }

    @Test(arguments: [SameNamePolicy.rename, .skip, .replace])
    func checkedFolderCannotBeReplacedBeforeConfirmation(_ policy: SameNamePolicy) async throws {
        let session = try Session()
        defer { session.cleanup() }
        let id = try await session.load()
        let bridge = session.bridge
        try await session.send("command", ["type": "convert"])
        await bridge.store.awaitPreview()
        try await session.send("command", ["type": "prepareExport"])
        let files = FileManager.default
        let folder = session.root.appendingPathComponent("Chosen", isDirectory: true)
        let disconnected = session.root.appendingPathComponent("Disconnected", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let recipe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.standardJPEG))
        var request: [String: Any] = ["type": "checkExport", "recipe": recipe, "folder": folder.path, "sameName": policy.rawValue]
        try await session.send("command", request)
        await bridge.store.exportCheckTask?.value
        try #require(bridge.snapshot().exportPreflight?.files == 1)
        try files.moveItem(at: folder, to: disconnected)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = folder.appendingPathComponent("Negative 01-JNL.jpg")
        try Data([42]).write(to: target)
        try await session.send("command", request)
        await bridge.store.exportCheckTask?.value
        #expect(bridge.snapshot().exportPreflight == nil)
        request["type"] = "export"
        request["ids"] = [id.uuidString]
        try await session.send("command", request)
        await bridge.store.exportQueueTask?.value
        bridge.publish()
        #expect(bridge.snapshot().exportJobs.isEmpty && bridge.snapshot().exportDraftIDs == [id])
        #expect(bridge.snapshot().exportSameName == policy)
        #expect(try Data(contentsOf: target) == Data([42]))
        #expect(try files.contentsOfDirectory(atPath: folder.path) == [target.lastPathComponent])
        let errors = session.messages.filter { $0["event"] as? String == "studio.error" }
        let payload = errors.last?["payload"] as? [String: Any]
        let details = payload?["details"] as? [[String: Any]]
        #expect(details?.first?["key"] as? String == "studio.exportFolderChanged")
        guard bridge.snapshot().exportDraftIDs != nil else { return }
        try files.removeItem(at: folder)
        try files.moveItem(at: disconnected, to: folder)
        try await session.send("command", request)
        await bridge.store.exportQueueTask?.value
        #expect(bridge.store.exportJobs.map(\.status) == [.completed])
        #expect(bridge.snapshot().exportDraftIDs == nil)
    }
}
