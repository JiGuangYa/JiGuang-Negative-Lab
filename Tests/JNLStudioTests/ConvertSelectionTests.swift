import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

/// One command develops whatever is selected.
@Suite(.serialized)
@MainActor
struct ConvertSelectionTests {
    /// A and B are developed, C is a slide, the rest are negatives.
    private func library(_ names: [String] = ["A.png", "B.png", "C.png", "D.png", "E.png", "F.png"]) async throws -> DarkroomLibrary {
        try await DarkroomLibrary(names) { assets in
            for index in assets.indices { assets[index].isConverted = index < 2 }
            if assets.count > 2 { assets[2].isSlide = true }
        }
    }

    private func finish(_ store: LibraryStore) async throws {
        try await waitUntil { !store.isBatchRunning && !store.statusNotice.isTransient }
    }

    private func select(_ store: LibraryStore, _ indices: [Int]) async {
        let photos = store.rolls[0].assets
        await store.selectAsset(photos[indices[0]].id)
        for index in indices.dropFirst() { await store.selectAsset(photos[index].id, mode: .toggle) }
    }

    @Test func onePhotoIsDevelopedAsBeforeAndMeasuredAgainWhenDone() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        await select(store, [3])
        #expect(store.title(for: .convert) == "去色罩")
        store.perform(.convert)
        #expect(!store.isBatchRunning && store.rolls[0].assets.map(\.isConverted) == [true, true, false, true, false, false])
        store.perform(.convert)
        #expect(store.editHistory.count == 2)
        store.perform(.undo)
        store.perform(.undo)
        #expect(!store.rolls[0].assets[3].isConverted)
        await select(store, [2])
        #expect(!store.canPerform(.convert) && store.refusal(of: .convert)?.parts.first?.key == "studio.notForSlides")
    }

    @Test func severalPhotosAreOneBatchThatLeavesFinishedOnesAlone() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        await select(store, [0, 2, 3, 4])
        let finished = store.rolls[0].assets[0]
        #expect(store.title(for: .convert) == "去色罩 2 张")
        store.perform(.convert)
        #expect(store.isBatchRunning)
        // The preview reports in between.
        try await waitUntil { store.statusNotice.parts.first?.key == "studio.converted" }
        #expect(store.rolls[0].assets.map(\.isConverted) == [true, true, false, true, true, false])
        #expect(store.rolls[0].assets[0] == finished)
        #expect(store.statusNotice.parts.map(\.key) == ["studio.converted", "studio.skippedConverted", "studio.skippedSlides"])
        #expect(store.editHistory.count == 1)
        store.perform(.undo)
        #expect(store.rolls[0].assets.map(\.isConverted) == [true, true, false, false, false, false])
    }

    @Test func finishedPhotosAreOnlyMeasuredAgainOnRequest() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        await select(store, [1, 0])
        #expect(store.title(for: .convert) == "去色罩" && store.canPerform(.convert))
        store.perform(.convert)
        #expect(!store.isBatchRunning && store.editHistory.isEmpty)
        #expect(store.statusNotice.parts.first?.key == "studio.allConverted" && store.exportNotice == .reanalyze)
        store.followExportNotice()
        #expect(store.isBatchRunning)
        try await finish(store)
        #expect(store.editHistory.map(\.name) == ["重新分析画幅与片基"])
    }

    @Test func offlinePhotosAreCountedAndNeverHiddenOnesTaken() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try FileManager.default.removeItem(at: library.root.appendingPathComponent("E.png"))
        store.refreshSourceAvailability()
        await select(store, [4, 5])
        // The previewed photo is there, the other one is not.
        #expect(store.title(for: .convert) == "去色罩 1 张")
        store.perform(.convert)
        try await finish(store)
        #expect(store.rolls[0].assets.map(\.isConverted) == [true, true, false, false, false, true])
        #expect(store.openBatchFailures.map(\.filename) == ["E.png"])
    }

    @Test func theWholeRollIgnoresTheSelectionAndSaysHowMany() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        await select(store, [0, 3])
        #expect(store.title(for: .batch) == "整卷去色罩 3 张")
        store.searchText = "F"
        #expect(store.title(for: .batch) == "全部去色罩 1 张")
        store.searchText = ""
        store.perform(.batch)
        try await finish(store)
        #expect(store.rolls[0].assets.map(\.isConverted) == [true, true, false, true, true, true])
        #expect(store.title(for: .batch) == "整卷去色罩" && !store.canPerform(.batch))
    }
}
