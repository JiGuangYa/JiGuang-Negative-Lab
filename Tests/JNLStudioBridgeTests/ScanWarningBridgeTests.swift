import Foundation
@testable import JNLStudio
import Testing
@testable import JNLStudioBridge

@MainActor
struct ScanWarningBridgeTests {
    @Test func thePageHearsOfWarningsOnlyWhenThereAreSome() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        await store.selectSection(.allPhotos)
        let photo = try #require(store.filteredAssets.first)
        #expect(session.bridge.snapshot().scanWarnings == nil)
        store.scanWarnings[photo.familyID] = [.underexposed, .soft]
        #expect(session.bridge.snapshot().scanWarnings == [photo.id.uuidString: [.underexposed, .soft]])
    }
}
