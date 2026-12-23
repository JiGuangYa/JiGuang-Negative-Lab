import Foundation
import Testing
import JNLCore
import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct DarkroomTests {
    @Test func clippingToggleAndMeasuredShareReachTheClient() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        await session.bridge.store.awaitPreview()
        #expect(session.bridge.snapshot().preferences.showClipping == false)
        try await session.send("command", ["type": "preferences", "values": ["showClipping": true, "showHistogram": true]])
        let state = session.bridge.snapshot()
        #expect(state.preferences.showClipping == true && session.bridge.store.showsClippingOverlay)
        #expect(state.histogram?.clipping != nil)
        try await session.send("command", ["type": "preferences", "values": ["showClipping": true]])
        #expect(session.bridge.store.showsClippingOverlay)
        #expect(session.bridge.store.routeShortcut("j"))
        #expect(!session.bridge.store.showsClippingOverlay)
    }
}
