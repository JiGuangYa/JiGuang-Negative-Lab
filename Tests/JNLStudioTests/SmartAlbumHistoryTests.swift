import Foundation
import Testing
@testable import JNLStudio

@MainActor
struct SmartAlbumHistoryTests {
    @Test func createChangeAndDeleteAreDistinctReversibleSteps() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        let first = try #require(store.selectedAssetID)
        store.newAlbum(rules: [.init(.filename, .contains, "A")])
        let name = "studio.photoAlbumName"
        try #require(await store.saveAlbumDraft(name: name))
        let original = try #require(store.selectedAlbum)
        #expect(store.editPosition == 1 && library.history.canUndo)
        store.editAlbum(original.id)
        var changed = original
        changed.name = "还原褪色 “%@” $1"
        changed.matchesAll = false
        changed.rules = [.init(.filename, .contains, "B"), .init(.rating, .atLeast, "5")]
        store.updateAlbumDraft(changed)
        try #require(await store.saveAlbumDraft())
        let second = try #require(store.selectedAssetID)
        #expect(first != second && store.selectedAlbum == changed)
        #expect(store.editPosition == 2)
        await store.deleteAlbum(changed.id)
        #expect(store.smartAlbums.isEmpty && store.selectedSection == .allPhotos)
        #expect(store.editPosition == 3)
        library.undo()
        #expect(store.smartAlbums == [changed])
        library.undo()
        #expect(store.selectedAlbum == original && store.selectedAssetID == first)
        library.undo()
        #expect(store.smartAlbums.isEmpty && store.selectedSection == .roll && store.selectedAssetID == first)
        #expect(!library.history.canUndo && library.history.canRedo)
        store.perform(.redo)
        #expect(store.selectedAlbum == original)
        store.perform(.redo)
        #expect(store.selectedAlbum == changed && store.selectedAssetID == second)
        store.perform(.redo)
        #expect(store.smartAlbums.isEmpty && !library.history.canRedo)
    }
}

extension SmartAlbumHistoryTests {
    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() && ContinuousClock.now < deadline { await Task.yield() }
        try #require(condition())
    }

    @Test func aFailedSaveKeepsTheDraftAndFutureAndAReplayCanBeFlushedAgain() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, url = library.platform.storage.smartAlbums, files = FileManager.default
        store.setRating(5)
        library.undo()
        store.newAlbum()
        let draft = store.albumDraft
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        #expect(await !store.saveAlbumDraft(name: "Failed"))
        #expect(store.albumDraft == draft && store.smartAlbums.isEmpty)
        #expect(store.editPosition == 0 && library.history.canRedo)
        try files.removeItem(at: url)
        store.alert = nil
        try #require(await store.saveAlbumDraft(name: "OK"))
        #expect(!library.history.canRedo && store.editPosition == 1)
        let saved = store.smartAlbums
        func disk() throws -> [SmartAlbum] { try JSONDecoder().decode(SmartAlbumDocument.self, from: Data(contentsOf: url)).albums }
        #expect(try disk() == saved)
        let copy = library.root.appendingPathComponent("saved.json")
        try files.moveItem(at: url, to: copy)
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        await store.deleteAlbum(saved[0].id)
        #expect(store.smartAlbums == saved && store.editPosition == 1)
        library.undo()
        #expect(store.smartAlbums.isEmpty && store.editPosition == 0 && library.history.canRedo)
        #expect(!store.flushPendingSave() && store.unwrittenSideFiles.contains(.albums))
        #expect(store.alert?.parts.first?.key == "studio.albumSave")
        try files.removeItem(at: url)
        try files.moveItem(at: copy, to: url)
        #expect(store.flushPendingSave())
        #expect(try disk().isEmpty)
        store.perform(.redo)
        #expect(try disk() == saved)
    }

    @Test func aDeletedDraftCannotRecreateAnAlbumOrStealRedo() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.newAlbum()
        try #require(await store.saveAlbumDraft(name: "First"))
        let album = try #require(store.selectedAlbum)
        store.editAlbum(album.id)
        await store.deleteAlbum(album.id)
        #expect(await !store.saveAlbumDraft())
        #expect(store.smartAlbums.isEmpty)
        library.undo()
        #expect(store.smartAlbums == [album] && library.history.canRedo)
        store.editAlbum(album.id)
        #expect(await store.saveAlbumDraft())
        #expect(store.editPosition == 1 && library.history.canRedo)
    }

    @Test func lateAlbumThumbnailsCannotBringBackAnUndoneSave() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, gate = RenderPause()
        let first = store.selectedAssetID
        store.newAlbum(rules: [.init(.filename, .contains, "B")])
        // The startup loader may already have current thumbnails. Remove the
        // cache so this explicit load is guaranteed to cross the renderer gate.
        store.thumbnails.removeAll()
        let loading = Task { @MainActor in
            await TestEngine.$beforeThumbnail.withValue({ _ in await gate.pause() }) {
                await store.loadThumbnails()
            }
        }
        defer { gate.resume() }
        try await waitFor { gate.isWaiting }
        let writing = Task { @MainActor in await store.saveAlbumDraft(name: "Second") }
        try await waitFor { library.history.canUndo }
        #expect(await writing.value)
        library.undo()
        gate.resume()
        await loading.value
        #expect(store.smartAlbums.isEmpty && store.selectedSection == .roll && store.selectedAssetID == first)
        #expect(store.statusNotice.parts.first?.key == "studio.undone")
        #expect(library.history.canRedo)
    }

    @Test func anAlbumStepInABatchTouchesNoPicturesOrQueuedJobs() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[0].isConverted = false; $0[1].isLocked = true }
        defer { library.close() }
        let store = library.store, gate = RenderPause(), exporting = RenderPause()
        defer {
            gate.resume()
            exporting.resume()
        }
        TestEngine.$beforeExport.withValue({ await exporting.pause() }) {
            store.beginExport([store.allAssets[1]])
            store.enqueueExportDraft()
        }
        try await waitFor { exporting.isWaiting }
        let queued = store.exportJobs
        TestEngine.$beforeThumbnail.withValue({ asset in
            if asset.isConverted && store.asset(id: asset.id)?.isConverted == false { await gate.pause() }
        }) { store.startBatchConversion() }
        try await waitFor { gate.isWaiting }
        let batch = try #require(store.editHistory.last)
        store.newAlbum(rules: [.init(.filename, .contains, "png")])
        try #require(await store.saveAlbumDraft(name: "Both"))
        #expect(store.editPosition == batch.position + 1)
        store.jumpToStep(batch.id)
        #expect(store.selectedAlbum?.name == "Both")
        library.undo()
        #expect(store.smartAlbums.isEmpty && store.isBatchRunning)
        gate.resume()
        try await waitFor { !store.isBatchRunning && store.batchTask == nil }
        let completed = store.rolls
        #expect(store.allAssets.allSatisfy(\.isConverted) && store.allAssets[1].isLocked == true)
        store.perform(.redo)
        #expect(store.selectedAlbum?.name == "Both" && store.rolls == completed)
        library.undo()
        #expect(store.smartAlbums.isEmpty && store.rolls == completed)
        #expect(store.exportJobs == queued && !queued.isEmpty)
        exporting.resume()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed)
        #expect(store.exportJobs.first?.id == queued.first?.id && store.allAssets[1].lastExport != nil)
    }
}

extension SmartAlbumHistoryTests {
    @Test func aReadOnlyReaderAndAProtectedCatalogCannotCreateHistory() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.newAlbum(rules: [.init(.filename, .contains, "A")])
        try #require(await store.saveAlbumDraft(name: "Studio"))
        try #require(store.flushPendingSave())
        let id = try #require(store.selectedAlbum?.id)
        let url = library.platform.storage.smartAlbums, saved = try Data(contentsOf: url)
        let reader = LibraryStore(platform: library.platform, makeEngine: { TestEngine() })
        let history = StudioUndoHistory()
        reader.undoManager = history
        await reader.startup?.value
        try #require(reader.isLibraryWriteProtected)
        #expect(!reader.perform(.newAlbum) && !reader.perform(.editAlbum, source: .album(id)))
        #expect(!reader.perform(.deleteAlbum, source: .album(id)))
        await reader.deleteAlbum(id)
        #expect(reader.smartAlbums == store.smartAlbums && !history.canUndo && reader.editHistory.isEmpty)
        store.editAlbum(id)
        var draft = try #require(store.albumDraft?.album)
        draft.name = "Unsaved"
        store.updateAlbumDraft(draft)
        store.protectedSideFiles[url] = .literal("Protected")
        #expect(!store.canSaveAlbumDraft)
        #expect(await !store.saveAlbumDraft())
        #expect(store.albumDraft?.album == draft && store.editPosition == 1)
        #expect(try Data(contentsOf: url) == saved)
        store.protectedSideFiles[url] = nil
        try #require(await store.saveAlbumDraft())
        #expect(store.editPosition == 2 && store.selectedAlbum?.name == draft.name)
        library.undo()
        #expect(store.selectedAlbum?.name == "Studio")
    }

    @Test func liveFilterAndMultiselectionSurviveRemovalAndRepeatedJumps() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { $0[1].rating = 5; $0[2].rating = 5 }
        defer { library.close() }
        let store = library.store
        store.newAlbum(rules: [.init(.filename, .contains, "png")])
        try #require(await store.saveAlbumDraft(name: "All"))
        let album = try #require(store.selectedAlbum)
        let first = try #require(store.editHistory.last)
        store.libraryFilter.minimumRating = 4
        store.searchText = "rating:5"
        store.selectAllVisible()
        let selection = store.selectedAssetIDs, primary = store.selectedAssetID
        try #require(selection.count == 2)
        await store.deleteAlbum(album.id)
        let last = try #require(store.editHistory.last)
        #expect(store.selectedSection == .allPhotos && store.selectedAlbumID == nil)
        for target in [first, last, first] {
            store.jumpToStep(target.id)
            #expect(store.selectedSection == .allPhotos && store.selectedAlbumID == nil)
            #expect(store.selectedAssetIDs == selection && store.selectedAssetID == primary)
            #expect(store.searchText == "rating:5" && store.libraryFilter.minimumRating == 4)
            let expected = target.id == first.id ? [album] : []
            let saved = try JSONDecoder().decode(SmartAlbumDocument.self, from: Data(contentsOf: library.platform.storage.smartAlbums))
            #expect(store.smartAlbums == expected && saved.albums == expected)
        }
        store.setRating(3)
        #expect(!library.history.canRedo && store.editHistory.last?.id != last.id)
        store.jumpToStep(last.id)
        #expect(store.smartAlbums == [album])
    }

    @Test func jumpingAcrossRollMovesAndAlbumEditsKeepsOriginalsAndExports() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        let photos = store.allAssets, urls = photos.map(\.url)
        let contents = try urls.map { try Data(contentsOf: $0) }
        store.setRating(4)
        let first = try #require(store.editHistory.last)
        try #require(store.perform(.moveToRoll))
        let name = "studio.photoAlbumName “%@”"
        store.updateMove(to: nil, name: name)
        await store.applyMove()
        let moved = try #require(store.editHistory.last)
        #expect(moved.name.hasSuffix(name))
        let rollIDs = store.rolls.map(\.id)
        try #require(rollIDs.count == 2)
        store.newAlbum(rules: [.init(.filename, .contains, "png")])
        try #require(await store.saveAlbumDraft(name: "command.undo"))
        let created = try #require(store.editHistory.last)
        store.setExposure(0.5)
        let edited = try #require(store.editHistory.last)
        try await library.export(store.allAssets)
        let jobs = store.exportJobs
        try #require(jobs.count == 3 && jobs.allSatisfy { $0.status == .completed })
        let queue = try Data(contentsOf: library.platform.storage.exportQueue)
        for target in [first, created, moved, edited] {
            store.jumpToStep(target.id)
            #expect(store.editPosition == target.position)
            #expect(store.rolls.map(\.id) == (target.id == first.id ? [rollIDs[0]] : rollIDs))
            #expect(store.smartAlbums.map(\.name) == (target.position >= created.position ? ["command.undo"] : []))
            #expect(store.exportJobs == jobs && store.allAssets.allSatisfy { $0.lastExport != nil })
            #expect(try Data(contentsOf: library.platform.storage.exportQueue) == queue)
            #expect(try urls.map { try Data(contentsOf: $0) } == contents)
        }
        #expect(store.selectedAsset?.adjustments.exposure == 0.5)
        #expect(store.flushPendingSave())
    }
}
