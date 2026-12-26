import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct DragOutTests {
    private func library(_ count: Int = 3) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary((0..<count).map { "Frame \($0).jpg" })
        for asset in library.store.filteredAssets { library.store.mutateAsset(asset.id) { $0.markDeveloped() } }
        return library
    }

    private func wait(_ store: LibraryStore) async throws {
        for _ in 0..<800 where store.shareTask != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.shareTask == nil)
    }

    @Test func aSelectedPhotoTakesTheSelectionAndAnyOtherGoesAlone() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, ids = store.filteredAssets.map(\.id)
        store.selectAssetWithoutWaiting(ids[0])
        store.selectAssetWithoutWaiting(ids[1], mode: .toggle)
        #expect(store.photosToDrag(from: ids[1])?.map(\.id) == [ids[0], ids[1]])
        #expect(store.photosToDrag(from: ids[2])?.map(\.id) == [ids[2]])
        #expect(store.selectedAssetIDs == [ids[0], ids[1]])
        store.mutateAsset(ids[0]) { $0.isConverted = false }
        #expect(store.photosToDrag(from: ids[1])?.map(\.id) == [ids[1]])
        #expect(store.photosToDrag(from: ids[0])?.map(\.id) == [ids[1]])
        #expect(store.photosToDrag(from: UUID()) == nil)
    }

    @Test func theFilesAreMadeOnceAndHandedOver() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, platform = library.platform, id = store.filteredAssets[0].id
        store.exportAuthor = "Studio"
        store.exportRecipe.frame = ExportFrame()
        store.exportRecipe.filenameSuffix = "-Lab"
        platform.dragOutcome = .dropped
        store.dragOut(id)
        #expect(store.readyDragFiles(store.selectedAssets) == nil)
        try await wait(store)
        let files = try #require(platform.dragged.last)
        #expect(files.map(\.lastPathComponent) == ["Frame 0-Lab.jpg"] && FileManager.default.fileExists(atPath: files[0].path))
        #expect(store.statusNotice.text == "已拖出 1 张照片" && !store.isDraggingOut)
        let recipe = try #require(await library.engine.recipes.last)
        #expect(recipe.maxLongEdge == 2048 && recipe.format == .jpeg && recipe.frame == nil && recipe.jpegQuality == 0.9)
        #expect(store.photosToDrag(from: id).flatMap(store.readyDragFiles) == files)
        store.dragOut(id)
        try await wait(store)
        #expect(platform.dragged == [files, files])
        #expect(await library.engine.recipes.count == 1)
        // Nothing of it is an export or an edit.
        #expect(store.asset(withID: id)?.lastExport == nil && store.exportJobs.isEmpty && !library.history.canUndo)
    }

    @Test func aButtonThatIsUpTooEarlyKeepsTheFilesForTheNextTry() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, id = store.filteredAssets[0].id
        await library.engine.holdExports(true)
        store.dragOut(id)
        store.releaseDragOut()
        await library.engine.holdExports(false)
        try await wait(store)
        #expect(library.platform.dragged.isEmpty && store.statusNotice.text == "照片已准备好，再拖一次即可")
        library.platform.dragOutcome = .released
        store.dragOut(id)
        try await wait(store)
        #expect(library.platform.dragged.count == 1 && store.statusNotice.text == "照片已准备好，再拖一次即可")
        library.platform.dragOutcome = .failed("0x1")
        store.dragOut(id)
        try await wait(store)
        #expect(store.statusNotice.text == "没能拖出照片：0x1")

        // Cancelled preparations answer the drag that waits for them.
        store.mutateAsset(id) { $0.adjustments.exposure = 1 }
        await library.engine.holdExports(true)
        let photos = store.selectedAssets, files = Task { await store.dragOutFiles(photos) }
        for _ in 0..<400 where store.shareTask == nil { try await Task.sleep(for: .milliseconds(5)) }
        store.cancelShare()
        #expect(await files.value == nil)
        await library.engine.holdExports(false)
    }

    @Test func theExportSettingsUseTheLastExportWhileItIsCurrent() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, id = store.filteredAssets[0].id
        store.dragOutFormat = .recipe
        #expect(LibraryStore(platform: library.platform, makeEngine: { TestEngine() }).dragOutFormat == .recipe)
        try await library.export(store.selectedAssets)
        let exported = try #require(store.asset(withID: id)?.lastExport?.url), renders = await library.engine.recipes.count
        store.dragOut(id)
        try await wait(store)
        #expect(library.platform.dragged == [[exported]])
        #expect(await library.engine.recipes.count == renders)
        // Another size, or an edit, needs a file of its own.
        store.exportRecipe.maxLongEdge = 1080
        store.dragOut(id)
        try await wait(store)
        store.exportRecipe.maxLongEdge = nil
        store.mutateAsset(id) { $0.adjustments.exposure = 1 }
        store.dragOut(id)
        try await wait(store)
        #expect(library.platform.dragged.count == 3 && library.platform.dragged.filter { $0 == [exported] }.count == 1)
        #expect(await library.engine.recipes.count == renders + 2)
    }

    @Test func ownPhotosComingBackAreNotImported() async throws {
        let library = try await library(1)
        defer { library.close() }
        let store = library.store, count = store.rolls.flatMap(\.assets).count
        library.platform.dragOutcome = .cancelled
        store.dragOut(store.filteredAssets[0].id)
        try await wait(store)
        await store.importURLs(try #require(library.platform.dragged.last))
        #expect(store.rolls.flatMap(\.assets).count == count)
        // An exported file counts only around the drag.
        let file = library.root.appendingPathComponent("Export.jpg")
        try Data("photo".utf8).write(to: file)
        store.noteDragOut([file])
        #expect(store.isDraggingOut && store.isOwnDrag(file))
        store.endDragOut(.dropped, count: 1)
        #expect(store.isOwnDrag(file))
        store.draggedOutAt = .now.addingTimeInterval(-11)
        #expect(!store.isOwnDrag(file) && !store.isDraggingOut)
    }
}
