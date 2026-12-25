import Foundation
@testable import JNLStudio
import Testing
@testable import JNLStudioBridge

@MainActor
struct ShareBridgeTests {
    @Test func theHostGetsTheFilesToCopy() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        var written: [[URL]] = [], revision = 4
        session.platform.clipboardCount = { revision }
        session.platform.writePhotos = { files in
            written.append(files)
            revision += 1
        }
        await store.selectSection(.allPhotos)
        await store.awaitPreview()
        let id = try #require(store.selectedAssetID)
        store.mutateAsset(id) { $0.markDeveloped() }
        #expect(store.canPerform(.copyPhotos))
        try await session.send("command", ["type": "copyPhotos"])
        for _ in 0..<2000 where store.shareTask != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.statusNotice.text.hasPrefix("已拷贝 1 张"))
        #expect(written.count == 1 && written.first?.count == 1 && session.bridge.snapshot().sharing == nil)
        let file = try #require(written.first?.first)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(file.pathExtension == "jpg" && FileManager.default.fileExists(atPath: file.path))
        try await session.send("command", ["type": "cancelShare"])
    }
}
