import Foundation
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct ToolSummaryTests {
    /// Check the wire representation. A native string alone leaves the page
    /// with no way to select the language chosen in Windows.
    private func check<T: Encodable>(_ panel: T?, native: String, key: String, arguments: [String] = []) throws {
        let data = try JSONEncoder().encode(#require(panel))
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(!native.isEmpty && payload["summary"] as? String == native)
        let parts = payload["summaryParts"] as? [[String: Any]]
        #expect(parts?.first?["key"] as? String == key)
        #expect(parts?.first?["arguments"] as? [String] == arguments)
    }

    @Test func toolsProvideKeysBeforeAndAfterMeasurement() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let bridge = session.bridge, store = bridge.store
        store.perform(.convert)
        await store.awaitPreview()
        store.beginGreyPair()
        try check(bridge.snapshot().greyPair, native: store.greyPairSummary, key: "grey.first")
        store.discardGreyPair()

        store.beginFade()
        try check(bridge.snapshot().fade, native: store.fadeSummary, key: "fade.measuring")
        store.discardFade()

        store.beginWhiteSource()
        try check(bridge.snapshot().whiteSource, native: store.whiteSourceSummary, key: "whiteSource.searching")
        await store.whiteSourceTask?.value
        try check(bridge.snapshot().whiteSource, native: store.whiteSourceSummary, key: "whiteSource.empty")
        store.endWhiteSource()

        let more = try (2...4).map { index -> URL in
            let file = session.root.appendingPathComponent("scan-\(index).png")
            try Data([UInt8(index)]).write(to: file)
            return file
        }
        let roll = try #require(store.rolls.first?.id)
        await store.importURLs(more, into: roll)
        store.beginFixedDust(ofRoll: roll)
        try check(bridge.snapshot().fixedDust, native: store.fixedDustSummary, key: "fixedDust.looking", arguments: ["1", "4"])
        store.endFixedDust()
        await store.awaitPreview()
    }
}
