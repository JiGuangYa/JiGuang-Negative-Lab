import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

/// A batch says which photos it left behind and why, and tries them again.
@Suite(.serialized)
@MainActor
struct BatchFailureTests {
    private let names = ["A.png", "B.png", "C.png", "D.png", "E.png"]

    /// Five negatives. B and D cannot be read.
    private func library() async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(names) { assets in
            for index in assets.indices { assets[index].isConverted = false }
        }
        await library.engine.refuse(["B.png", "D.png"])
        return library
    }

    private func finish(_ store: LibraryStore) async throws {
        try await waitUntil { !store.isBatchRunning && !store.statusNotice.isTransient }
    }

    @Test func theFailedPhotosAreNamedSelectedAndTriedAgain() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        library.platform.announced = []
        store.startBatchConversion()
        try await finish(store)
        try await waitUntil { store.exportNotice == .failures }
        #expect(store.statusNotice.parts.first?.key == "studio.batchFailures" && store.statusNotice.parts.first?.arguments == ["2"])
        #expect(store.openBatchFailures.map(\.filename) == ["B.png", "D.png"])
        #expect(store.openBatchFailures.allSatisfy { $0.reason.parts.first?.key == "studio.unsupported" })
        #expect(library.platform.attentionCount == 1)
        #expect(library.platform.announced.filter { $0.contains("失败") }.count == 1)
        #expect(!library.platform.announced.contains { $0.hasSuffix("…") })
        #expect(store.rolls[0].assets.map(\.isConverted) == [true, false, true, false, true])

        store.followExportNotice()
        #expect(store.isShowingBatchFailures)
        #expect(Set(store.selectedAssets.map(\.filename)) == ["B.png", "D.png"])
        // The list says why. No alert on top of it.
        await store.awaitPreview()
        #expect(store.alert == nil)

        // One comes back. The other stays on the list.
        await library.engine.refuse(["D.png"])
        store.retryBatch()
        #expect(!store.isShowingBatchFailures && store.isBatchRunning)
        try await finish(store)
        try await waitUntil { store.exportNotice == .failures }
        #expect(store.openBatchFailures.map(\.filename) == ["D.png"])
        #expect(store.rolls[0].assets[1].isConverted && library.platform.attentionCount == 2)

        await library.engine.refuse([])
        store.showBatchFailures()
        store.retryBatch()
        try await finish(store)
        try await waitUntil { store.statusNotice.parts.first?.key == "studio.converted" }
        #expect(store.batchFailures == nil && store.exportNotice == nil && !store.canRetryBatch)
    }

    @Test func aHiddenPhotoIsBroughtIntoView() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.startBatchConversion()
        try await finish(store)
        store.libraryFilter.favoritesOnly = true
        store.showBatchFailures()
        #expect(Set(store.selectedAssets.map(\.filename)) == ["B.png", "D.png"] && !store.libraryFilter.isActive)
        #expect(Set(store.filteredAssets.map(\.filename)).isSuperset(of: ["B.png", "D.png"]))
    }

    @Test func offlinePhotosAreNamedToo() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        await library.engine.refuse([])
        try FileManager.default.removeItem(at: library.root.appendingPathComponent("E.png"))
        store.refreshSourceAvailability()
        try await waitUntil { store.isSourceMissing(store.rolls[0].assets[4]) }
        store.startBatchConversion()
        try await finish(store)
        try await waitUntil { store.exportNotice == .failures }
        #expect(store.openBatchFailures.map(\.filename) == ["E.png"])
        #expect(store.openBatchFailures.first?.reason.parts.first?.key == "studio.relinkFirst")
        #expect(store.rolls[0].assets.filter(\.isConverted).count == 4)
    }

    @Test func aPhotoThatIsDoneLeavesTheList() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.startBatchConversion()
        try await finish(store)
        store.showBatchFailures()
        store.treatSelection(asSlide: true)
        #expect(store.openBatchFailures.isEmpty && !store.canRetryBatch)
    }

    @Test func cancellingAsksForNoAttention() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        await TestEngine.$beforeThumbnail.withValue({ @MainActor asset in
            if asset.filename == "C.png" { store.cancelBatchOperation() }
        }) {
            store.startBatchConversion()
            for _ in 0..<1000 where store.isBatchRunning { try? await Task.sleep(for: .milliseconds(5)) }
        }
        try await finish(store)
        try await waitUntil { store.statusNotice.parts.first?.key == "studio.cancelled" }
        #expect(library.platform.attentionCount == 0)
        #expect(store.openBatchFailures.map(\.filename) == ["B.png"] && store.exportNotice == .failures)
    }

    @Test func framesThatAreNotFoundAreListed() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        await library.engine.film(NormalizedRect(x: 0.15, y: 0.15, width: 0.7, height: 0.7), tilt: 1.5, forFile: "A.png")
        await library.engine.tilt(nil, forFile: "B.png")
        store.perform(.selectAll)
        await store.fitFrame()?.value
        #expect(store.statusNotice.parts.first?.key == "studio.fittedSome" && store.exportNotice == .failures)
        #expect(store.batchFailures?.work == .framing && store.openBatchFailures.map(\.filename) == ["B.png"])
        #expect(store.openBatchFailures.first?.reason.parts.first?.key == "studio.frameUnclear")
        store.followExportNotice()
        #expect(store.selectedAssets.map(\.filename) == ["B.png"])
    }
}
