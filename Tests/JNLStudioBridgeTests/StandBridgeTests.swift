import Foundation
import Testing
import JNLCore
import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct StandBridgeTests {
    @Test func copyStandSelectionSurvivesClosingThePanel() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        try await session.send("command", ["type": "scanRigs", "action": "open"])
        try await session.send("command", ["type": "scanRigs", "action": "save", "name": "Table"])
        let rig = try #require(session.bridge.snapshot().scanRigs?.items.first)
        try await session.send("command", ["type": "scanRigs", "action": "choose", "id": rig.id.uuidString])
        try await session.send("command", ["type": "scanRigs", "action": "close"])
        #expect(session.bridge.snapshot().scanRigs == nil)
        #expect(session.bridge.snapshot().defaultRigName == "Table")
    }
}
