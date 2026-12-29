import Foundation
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct CopyCheckBridgeTests {
    @Test func damagedScanIsNotEvidence() async throws {
        let session = try Session()
        defer { session.cleanup() }
        try await session.send("state")
        let file = session.root.appendingPathComponent("broken.tif")
        try Data([0]).write(to: file)
        try await session.send("command", ["type": "import", "paths": [file.path]])
        await session.bridge.store.awaitPreview()
        try await session.send("command", ["type": "copyCheck", "action": "open"])
        try await session.send("command", ["type": "copyCheck", "action": "focus"])
        await session.bridge.store.copyCheckTask?.value
        let check = try #require(session.bridge.snapshot().copyCheck)
        #expect(check.result == "copyCheck.unreadable" && check.unreadable == 1 && check.locations.isEmpty)
    }

    @Test func commandsExposeOnlyTheRequestedCheck() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let bridge = session.bridge
        #expect(bridge.snapshot().copyCheck == nil)
        func send(_ action: String) async throws {
            try await session.send("command", ["type": "copyCheck", "action": action])
        }
        try await send("open")
        #expect(bridge.snapshot().copyCheck?.filename == "Negative 01.png")
        try await send("focus")
        await bridge.store.copyCheckTask?.value
        #expect(bridge.snapshot().copyCheck?.result != nil)
        try await send("blank")
        await bridge.store.copyCheckTask?.value
        #expect(bridge.snapshot().copyCheck?.result != nil)
        try await send("close")
        #expect(bridge.snapshot().copyCheck == nil)
    }
}
