import Foundation
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct TetherExportBridgeTests {
    @Test func autoExportSetupAndSessionUseTheSameQueue() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let source = session.root.appendingPathComponent("in", isDirectory: true)
        let output = session.root.appendingPathComponent("out", isDirectory: true)
        for folder in [source, output] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        session.platform.choosePanel = { panel in
            if case .exportFolder = panel { return [output] }
            return [source]
        }
        try await session.send("command", ["type": "tether", "action": "open"])
        let draft = try #require(session.bridge.snapshot().tether)
        #expect(!draft.autoExports && draft.exportProblem == .folder && draft.settings.autoExport == nil)
        try await session.send("command", ["type": "tether", "action": "choose"])
        try await session.send("command", ["type": "tether", "action": "destination"])
        let plan = try #require(store.exportPlans.plans.last)
        let settings: [String: Any] = [
            "converts": true, "followsNewest": false, "carriesSettings": true, "playsSound": false,
            "autoExport": true, "exportPlanID": plan.id.uuidString
        ]
        try await session.send("command", ["type": "tether", "action": "settings", "settings": settings, "sameName": "skip"])
        let ready = try #require(session.bridge.snapshot().tether)
        #expect(ready.autoExports && ready.exportProblem == nil && ready.destination == output.path)
        #expect(ready.settings.exportPlanID == plan.id && store.exportSameName == .skip)
        store.tetherInterval = .seconds(3600)
        try await session.send("command", ["type": "tether", "action": "draft", "includesExisting": true])
        try await session.send("command", ["type": "tether", "action": "start"])
        defer { store.stopTether() }
        let id = try #require(store.tether?.id)
        let url = source.appendingPathComponent("F.png")
        try Data([1]).write(to: url)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let file = WatchedFile(url: url, size: 1, modified: now)
        await store.pollTether([file], at: now, for: id)
        await store.pollTether([file], at: now + 1, for: id)
        await store.exportQueueTask?.value
        let received = try #require(session.bridge.snapshot().tether?.session)
        #expect(received.received == 1 && received.exported == 1 && received.exportFailed == 0 && received.outdated == 0)
        let latest = try #require(store.tether?.latestID)
        store.mutateAsset(latest) { $0.adjustments.exposure += 0.5 }
        #expect(session.bridge.snapshot().tether?.session?.outdated == 1)
        // Skip still applies to an explicit re-export.
        try await session.send("command", ["type": "tether", "action": "reexport"])
        #expect(store.exportJobs.count == 1)
        store.exportSameName = .rename
        try await session.send("command", ["type": "tether", "action": "reexport"])
        await store.exportQueueTask?.value
        #expect(store.exportJobs.count == 2 && session.bridge.snapshot().tether?.session?.outdated == 0)
    }
}
