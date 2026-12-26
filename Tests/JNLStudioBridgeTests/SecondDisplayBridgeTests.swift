import Foundation
@testable import JNLStudio
import Testing
@testable import JNLStudioBridge

@MainActor
struct SecondDisplayBridgeTests {
    @Test func theHostPlacesTheWindowAndThePagePaintsIt() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let platform = session.bridge.platform
        var placed: [String?] = []
        platform.listDisplays = { [.init(id: "desk", name: "Desk", hasWorkspace: true), .init(id: "wall", name: "Wall", hasWorkspace: false)] }
        platform.placeSecondDisplay = { placed.append($0) }
        platform.displaysDidChange()
        #expect(session.bridge.snapshot().secondDisplay.displays.map(\.id) == ["wall"])

        try await session.send("command", ["type": "secondDisplay", "action": "content", "content": "lightbox"])
        let state = session.bridge.snapshot().secondDisplay
        let id = try #require(session.bridge.store.selectedAssetID)
        #expect(state.isOpen && !state.isLocked && state.photos == [id] && state.displayID == "wall" && state.details != nil)
        #expect(placed == ["wall"])

        // The original beside the photo the workspace shows.
        for (slot, reference) in ["original", "current"].enumerated() {
            try await session.send("preview", ["assetID": id.uuidString, "purpose": "second\(slot)", "revision": slot + 1,
                                               "maxDimension": 1600, "original": false, "reference": reference])
            for _ in 0..<800 where session.sizes["second\(slot)"] == nil { try await Task.sleep(for: .milliseconds(2)) }
            #expect(session.sizes["second\(slot)"] != nil)
        }
        try await session.send("command", ["type": "secondDisplay", "action": "lock"])
        #expect(session.bridge.snapshot().secondDisplay.isLocked)
        try await session.send("command", ["type": "secondDisplay", "action": "close"])
        #expect(!session.bridge.snapshot().secondDisplay.isOpen && placed == ["wall", nil])
    }
}
