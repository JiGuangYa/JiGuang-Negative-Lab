import Dispatch
import Foundation
import JNLCore
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

/// Simulate a second writer swapping a staged TIFF while Studio reads its
/// header. A valid header and matching extent alone cannot confer ownership.
private struct ReplacingLightDecoder: ScanHeaderReader {
    func metadata(for url: URL) throws -> ImageMetadata {
        if url.pathExtension == "tif", url.deletingLastPathComponent().lastPathComponent.hasPrefix(".jnl-rgb-") {
            let bytes = try Data(contentsOf: url)
            try (bytes + Data("other writer".utf8)).write(to: url, options: .atomic)
        }
        return .init(pixelWidth: 240, pixelHeight: 160)
    }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        try StitchBridgeTests.part(url)
    }
}

@MainActor
struct ThreeLightRecoveryTests {
    @Test func rejectsReplacedStagedOutputWithoutDeletingTheReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let disk = FileManager.default
        try disk.createDirectory(at: root, withIntermediateDirectories: false)
        let folder = root.appendingPathComponent("originals", isDirectory: true)
        try disk.createDirectory(at: folder, withIntermediateDirectories: false)
        let platform = WebPlatform(environment: [:], root: root, defaults: UserDefaults(suiteName: root.lastPathComponent)!,
            choose: { _ in [] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
        let bridge = StudioBridge(platform: platform, version: "test",
            makeEngine: { PortableEngine(decoder: ReplacingLightDecoder(), encoder: PortableTIFF()) },
            post: { _ in }, pixels: { _, _ in })
        let store = bridge.store
        defer {
            bridge.disconnect()
            _ = store.flushPendingSave()
            platform.defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? disk.removeItem(at: root)
        }
        await store.startup?.value
        let urls = (1...3).map { folder.appendingPathComponent("part-0-\($0).png") }
        for (i, file) in urls.enumerated() { try Data([UInt8(i)]).write(to: file) }
        await store.importURLs(urls, into: nil)
        store.selectedAssetIDs = Set(store.rolls.flatMap(\.assets).map(\.id))
        let steps = store.editHistory.count
        try #require(store.perform(.threeLight))
        let draft = try #require(store.threeLightDraft)
        try #require(store.combineThreeLight(draft.id, orders: ["RGB"], gains: [1, 1, 1]))
        await store.shareTask?.value
        #expect(store.alert?.parts.first?.key == "rgb.changed")
        #expect(store.rolls.flatMap(\.assets).count == 3 && store.editHistory.count == steps)
        let contents = try disk.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(!contents.contains { $0.lastPathComponent.hasPrefix("RGB-") })
        let hidden = try #require(contents.first { $0.lastPathComponent.hasPrefix(".jnl-rgb-") })
        let replacement = try #require(disk.contentsOfDirectory(at: hidden, includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: replacement).suffix(12) == Data("other writer".utf8))
    }

    @Test func reviewInvalidationDuplicateLowSpaceAndCancellationAreRecoverable() async throws {
        let session = try Session()
        defer { session.cleanup() }
        session.bridge.stateDebounce = .seconds(3600) // Inspect errors before publication consumes them.
        try await session.send("state")
        let files = (0...2).map { session.root.appendingPathComponent("part-\($0).png") }
        for (n, file) in files.enumerated() { try Data([UInt8(n)]).write(to: file) }
        try await session.send("command", ["type": "import", "paths": files.map(\.path)])
        let store = session.bridge.store
        let photos = try #require(store.rolls.first).assets
        store.selectedAssetIDs = Set(photos.map(\.id))
        let steps = store.editHistory.count
        let freeSpace = store.exportFreeSpace
        func review() throws -> UUID {
            try #require(store.perform(.threeLight))
            return try #require(session.bridge.snapshot().threeLightDraft?.id)
        }
        func confirm(_ id: UUID) -> Bool { store.combineThreeLight(id, orders: ["RGB"], gains: [1, 1, 1]) }
        func unchanged() throws {
            #expect(store.shareTask == nil && store.sharePreparation == nil)
            #expect(store.rolls[0].assets.count == 3 && store.editHistory.count == steps)
            let names = try FileManager.default.contentsOfDirectory(atPath: session.root.path)
            #expect(!names.contains { $0.hasPrefix(".jnl-rgb-") || $0.hasPrefix("RGB-") })
        }
        let stale = try review()
        try Data([44]).write(to: files[1], options: .atomic)
        #expect(!confirm(stale))
        try unchanged()
        store.closeThreeLight()
        store.alert = nil
        // An explicit relink/import would likewise accept new file identities.
        func refresh() {
            for photo in photos {
                store.mutateAsset(photo.id) { $0.originalFileInfo = $0.originalFileInfo?.dated(as: photo.url) }
            }
        }
        try Data([0]).write(to: files[1])
        refresh()
        #expect(try confirm(review()))
        await store.shareTask?.value
        #expect(store.alert?.parts.first?.key == "rgb.duplicate")
        try unchanged()
        store.alert = nil
        try Data([1]).write(to: files[1])
        refresh()
        store.exportFreeSpace = { _ in 0 }
        #expect(try confirm(review()))
        await store.shareTask?.value
        #expect(store.alert?.parts.first?.key == "rgb.space")
        try unchanged()
        store.alert = nil
        // Stop after the file checks, while the job is already off the
        // main actor. Replacing an original must invalidate that job too.
        let (visits, entered) = AsyncStream.makeStream(of: Void.self)
        let leave = DispatchSemaphore(value: 0)
        store.exportFreeSpace = { _ in
            entered.yield(())
            if leave.wait(timeout: .now() + 90) == .timedOut { return 0 }
            return Int.max
        }
        let started = try review()
        #expect(confirm(started))
        let running = try #require(store.shareTask)
        let watch = Task {
            await running.value
            entered.finish()
        }
        for await _ in visits { break }
        try Data([8]).write(to: files[2], options: .atomic)
        leave.signal()
        await watch.value
        #expect(store.alert?.parts.first?.key == "rgb.changed")
        try unchanged()
        store.alert = nil
        refresh()
        store.exportFreeSpace = freeSpace
        let id = try review()
        #expect(confirm(id))
        #expect(!confirm(id))
        #expect(store.sharePreparation?.threeLight == 1)
        store.cancelShare()
        await store.shareTask?.value
        #expect(store.alert == nil)
        try unchanged()
        #expect(store.canPerform(.threeLight))
    }
}
