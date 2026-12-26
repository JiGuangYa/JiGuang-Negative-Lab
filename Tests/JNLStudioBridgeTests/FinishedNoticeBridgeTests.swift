import Foundation
import JNLCore
@testable import JNLStudio
@testable import JNLStudioBridge
import Testing

@Suite("System notifications through the bridge")
struct FinishedNoticeBridgeTests {
    @MainActor
    @Test func aClickBringsTheQueueToTheWindow() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        var clock: TimeInterval = 0, shown: [StudioMessage] = []
        store.uptime = { clock }
        session.platform.isActive = { false }
        session.platform.showNotice = { shown.append($0); return true }
        clock = 30
        store.exportFinished(since: 0, completed: 34, failed: 2)
        #expect(shown.map(\.text) == ["34 张已导出，2 张失败"] && shown[0].parts.map(\.key) == ["shell.exported", "shell.alsofailed"])
        session.bridge.noticeOpened()
        #expect(session.messages.contains { $0["event"] as? String == "studio.opened" && ($0["payload"] as? [String: Any])?["queue"] as? Bool == true })
        #expect(!store.isShowingExportQueue)

        #expect(session.bridge.snapshot().preferences.notifies == nil)
        try await session.send("command", ["type": "preferences", "values": ["notifies": false]])
        #expect(session.bridge.snapshot().preferences.notifies == false)
        store.exportFinished(since: 0, completed: 1, failed: 0)
        #expect(shown.count == 1)
    }
}
