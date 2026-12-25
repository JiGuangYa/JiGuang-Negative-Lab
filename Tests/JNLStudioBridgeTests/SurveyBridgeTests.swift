import Foundation
@testable import JNLStudio
import Testing
@testable import JNLStudioBridge

@MainActor
struct SurveyBridgeTests {
    @Test func theSurveyTellsTheSizeOfEachPhotoAndSendsItsDetail() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        let second = session.root.appendingPathComponent("Negative 02.png")
        try Data([2]).write(to: second)
        try await session.send("command", ["type": "import", "paths": [second.path]])
        await store.selectSection(.allPhotos)
        await store.awaitPreview()
        store.selectAllVisible()
        try await session.send("command", ["type": "lightbox", "action": "survey"])
        await store.awaitPreview()
        let state = try #require(session.bridge.snapshot().lightbox)
        #expect(state.survey == store.lightboxPhotos && state.surveySizes?.count == 2)
        let selected = try #require(store.selectedAssetID.flatMap(store.lightboxPhotos.firstIndex))
        let size = try #require(state.surveySizes?[selected]), picture = try #require(session.bridge.snapshot().picture)
        #expect(size.width == picture.width && size.height == picture.height && size.width > 0)

        for (slot, id) in store.lightboxPhotos.enumerated() {
            try await session.send("preview", [
                "assetID": id.uuidString, "purpose": "surveyDetail\(slot)", "revision": slot + 1, "maxDimension": size.width,
                "original": false, "reference": "current", "region": ["x": 0.25, "y": 0.25, "width": 0.5, "height": 0.5],
            ])
        }
        for slot in 0..<2 {
            for _ in 0..<800 where session.sizes["surveyDetail\(slot)"] == nil { try await Task.sleep(for: .milliseconds(2)) }
            #expect(session.sizes["surveyDetail\(slot)"] != nil)
        }
        try await session.send("command", ["type": "lightbox", "action": "close"])
        #expect(session.bridge.snapshot().lightbox == nil)
    }
}
