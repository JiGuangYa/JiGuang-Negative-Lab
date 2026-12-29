import Foundation
import JNLCore
import Observation
import Synchronization
import Testing
@testable import JNLStudio

@MainActor
struct LibrarySelectionTests {
    /// Keep both arrays alive at once. A second filter of the library would
    /// have to allocate another array, regardless of the speed of the runner.
    private func sharesStorage(_ a: [FilmAsset], _ b: [FilmAsset]) -> Bool {
        !a.isEmpty && a.count == b.count && a.withUnsafeBufferPointer { first in
            b.withUnsafeBufferPointer { $0.baseAddress == first.baseAddress }
        }
    }

    @Test func commandChecksReuseTheGridSelection() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        let visible = store.filteredAssets
        await store.selectAsset(visible[2].id)
        let single = store.selectedAssets
        _ = store.commands.filter { store.canPerform($0) }
        #expect(sharesStorage(single, store.selectedAssets))
        await store.selectAsset(visible[0].id, mode: .range)
        let range = store.selectedAssets
        #expect(range.map(\.id) == visible.prefix(3).map(\.id))
        #expect(sharesStorage(range, store.selectedAssets))
        store.selectAllVisible()
        #expect(sharesStorage(store.filteredAssets, store.selectedAssets))
    }

    @Test func selectionFollowsMembershipOrderAndHiddenPreview() async throws {
        let library = try await DarkroomLibrary(["B.png", "A.png", "C.png"]) { photos in
            for i in photos.indices { photos[i].rating = 4 }
        }
        defer { library.close() }
        let store = library.store, ids = store.filteredAssets.map(\.id)
        func check(_ expected: [UUID]) {
            #expect(store.effectiveSelectionIDs == Set(expected))
            #expect(store.selectedAssets.map(\.id) == expected)
        }

        await store.selectAsset(ids[0])
        await store.selectAsset(ids[2], mode: .range)
        check(ids)
        store.sortOrder = .filenameDescending
        check(Array(ids.reversed()))
        store.libraryFilter.minimumRating = 3
        store.mutateAsset(ids[2]) { $0.rating = 0 }
        check([ids[1], ids[0]])
        store.mutateAsset(ids[0]) { $0.rating = 0 }
        store.mutateAsset(ids[1]) { $0.rating = 0 }
        // Lowering all ratings hides the selection but keeps the preview actionable.
        check([ids[2]])
        store.searchText = "nothing"
        check([])
        store.libraryFilter.minimumRating = 0
        store.searchText = "B.png"
        check([ids[1]])
        store.searchText = ""
        await store.createPhotoAlbum(named: "Order", photos: [ids[2], ids[0], ids[1]])
        store.selectAllVisible()
        check([ids[2], ids[0], ids[1]])
        store.sort(by: .filenameAscending)
        check(ids)
        store.sort(by: nil)
        check([ids[2], ids[0], ids[1]])
        await store.selectAsset(ids[0])
        store.moveSelectionToTrash()
        #expect(!store.selectedAssets.contains { $0.id == ids[0] })
        await store.selectSection(.trash)
        check([ids[0]])
        store.restoreSelectionFromTrash()
        check([])
    }

    @Test func cachedReadsRemainObservable() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, ids = store.filteredAssets.map(\.id)
        func check(_ change: () -> Void) {
            _ = store.selectedAssets
            let changed = Mutex(false)
            withObservationTracking { _ = store.selectedAssets } onChange: { changed.withLock { $0 = true } }
            change()
            let notified = changed.withLock(\.self)
            #expect(notified)
        }
        check { store.selectedAssetIDs.insert(ids[1]) }
        #expect(store.selectedAssets.count == 2)
        check { store.selectedAssetID = ids[1] }
        check { store.selectedAssetIDs = [] }
        #expect(store.selectedAssets.map(\.id) == [ids[1]])
        let original = try #require(store.selectedAssets.first)
        check { store.setExposure(0.45) }
        #expect(store.selectedAssets.first?.adjustments.exposure == 0.45)
        library.undo()
        #expect(store.selectedAssets.map(\.id) == [original.id])
        #expect(store.selectedAssets.first?.adjustments.exposure == original.adjustments.exposure)
        store.perform(.redo)
        #expect(store.selectedAssets.first?.adjustments.exposure == 0.45)
    }

    @Test func movingAnOriginalAndReopeningKeepsTheSelectionCurrent() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, old = try #require(store.selectedAssets.first)
        let folder = library.root.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let new = folder.appendingPathComponent(old.filename)
        try FileManager.default.moveItem(at: old.url, to: new)
        store.refreshSourceAvailability(of: [old])
        await store.selectSection(.missingOriginals)
        #expect(store.selectedAssets.map(\.url) == [old.url])
        await store.relinkRoll(store.rolls[0].id, to: folder)
        #expect(store.filteredAssets.isEmpty)
        await store.selectSection(.allPhotos)
        #expect(store.selectedAssets.map(\.url) == [new])
        #expect(store.flushPendingSave())
        let reopened = try await DarkroomLibrary(root: library.root)
        defer { reopened.close() }
        #expect(reopened.store.selectedAssets.map(\.id) == [old.id])
        #expect(reopened.store.selectedAssets.map(\.url) == [new])
    }
}
