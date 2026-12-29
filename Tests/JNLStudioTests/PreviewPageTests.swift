import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<800 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

@Suite(.serialized) @MainActor
struct PreviewPageTests {
    /// Six photos that are measured, so that nothing changes behind the pages.
    private func library() async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(["A", "B", "C", "D", "E", "F"].map { $0 + ".png" })
        let store = library.store
        store.pageDelay = .milliseconds(20)
        try await waitUntil { store.filteredAssets.allSatisfy { $0.filmAnalysis != nil && store.thumbnailIsCurrent(for: $0) } }
        store.renderPagesAhead()
        return library
    }
    /// Which came first. A page that was interrupted is asked for again.
    private func order(_ pages: some Sequence<String>) -> [String] {
        pages.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func ready(_ store: LibraryStore) -> String {
        store.filteredAssets.filter { store.previewPage(for: $0) != nil }.map { String($0.filename.prefix(1)) }.joined()
    }

    @Test func theNextPhotoIsThereAtOnceAndTheOrderFollowsTheDirection() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await waitUntil { ready(store) == "BC" }
        #expect(order(await library.engine.pages) == ["B.png", "C.png"])

        // The step is a hit. What was measured on the photo before is not shown.
        store.noteStep()
        store.selectAssetWithoutWaiting(store.filteredAssets[1].id)
        let page = try #require(store.pictureInAdvance)
        #expect(store.stagePicture === page && store.previewAssetID != store.selectedAssetID)
        #expect(store.shownHistogram == .empty && !store.previewShowsSelectedPhoto)
        // Its shape is known, too.
        #expect(store.pictureMap(whole: false) != nil)
        try await waitUntil { store.previewShowsSelectedPhoto && store.previewTask == nil }
        #expect(store.pictureInAdvance == nil && store.stagePicture === store.previewImage && store.previewShowsSelectedPhoto)
        try await waitUntil { ready(store) == "ACD" }

        await store.selectAsset(store.filteredAssets[4].id)
        try await waitUntil { ready(store) == "DF" }
        let before = await library.engine.pages.count
        await store.selectAsset(store.filteredAssets[3].id)
        #expect(store.pageDirection == -1)
        try await waitUntil { ready(store) == "BCE" }
        #expect(order(await library.engine.pages.dropFirst(before)) == ["C.png", "B.png"])
        #expect(store.previewPages.count == 3)
    }

    @Test func aChangedPhotoIsRenderedAgain() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await waitUntil { ready(store) == "BC" }
        store.mutateAsset(store.filteredAssets[1].id) { $0.adjustments.exposure = 1 }
        #expect(ready(store) == "C")
        // Another preview size makes every page useless.
        store.platform.defaults.set(PreviewQuality.allCases.first { $0 != .current(in: store.platform.defaults) }!.rawValue, forKey: PreviewQuality.defaultsKey)
        #expect(ready(store) == "")
    }

    @Test func aHeldArrowKeyRendersOnlyWhereItStops() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await waitUntil { ready(store) == "BC" }
        let before = await library.engine.previews.count
        // The test keeps the time, so that a busy machine cannot end the run.
        var now = ContinuousClock.now
        var rests: [(length: Duration, end: CheckedContinuation<Void, Never>)] = []
        store.stepTime = { now }
        store.restAfterRun = { length in await withCheckedContinuation { rests.append((length, $0)) } }
        for step in 1...5 {
            now += .milliseconds(149)
            Task { await store.selectAdjacentAsset(offset: 1) }
            // Every step after the first one rests before it renders.
            try await waitUntil { store.selectedAsset?.id == store.filteredAssets[step].id && rests.count == step - 1 }
        }
        #expect(store.selectedAsset?.filename == "F.png" && store.isRunningThroughPhotos)
        // Its own thumbnail and not the photo the run began with.
        #expect(store.stagePicture === store.thumbnails[store.selectedAssetID!])
        #expect(rests.allSatisfy { $0.length == .milliseconds(150) })
        #expect(await !library.engine.previews.dropFirst(before).contains("F.png"))
        rests.forEach { $0.end.resume() }
        try await waitUntil { store.previewShowsSelectedPhoto && store.previewTask == nil }
        let rendered = await Array(library.engine.previews.dropFirst(before))
        // The first step is an ordinary one and may have started.
        #expect(rendered.last == "F.png" && rendered.count <= 2, "\(rendered)")
        #expect(!store.isRunningThroughPhotos && store.previewShowsSelectedPhoto)
        try await waitUntil { ready(store) == "E" || ready(store) == "DE" }
        // A step that takes its time is an ordinary one.
        now += .milliseconds(150)
        store.noteStep()
        #expect(!store.isRunningThroughPhotos)
    }

    @Test func toolsBatchesAndMemoryComeFirst() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await waitUntil { ready(store) == "BC" }
        store.dropPages()
        // A tool, a detail or another view needs the machine for itself.
        store.pagePauses += 1
        store.renderPagesAhead()
        #expect(store.pageTask == nil)
        store.resumePages()
        #expect(store.pageTask != nil)
        #expect(store.perform(.crop))
        #expect(store.pageTask == nil || store.pageTask!.isCancelled)
        store.finishSpatialEditing()
        await store.awaitPreview()
        try await waitUntil { ready(store) == "BC" }
        store.openLightbox()
        #expect(ready(store) == "BC")
        store.closeLightbox()

        library.platform.isShortOfMemory = true
        library.platform.release?()
        #expect(store.previewPages.isEmpty)
        store.renderPagesAhead()
        try await Task.sleep(for: .milliseconds(80))
        #expect(store.previewPages.isEmpty)
    }
}
