import Dispatch
import Foundation
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct ThreeLightRecoveryTests {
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
