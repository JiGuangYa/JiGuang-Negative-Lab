import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct ExportScopeTests {
    /// A is ready, B and C are negatives, D has lost its file.
    private func mixed() async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"]) { assets in
            assets[1].isConverted = false
            assets[2].isConverted = false
        }
        try FileManager.default.removeItem(at: library.photo(3).url)
        library.store.refreshSourceAvailability()
        return library
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<800 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    private func names(_ library: DarkroomLibrary, _ ids: [UUID]) -> [String] {
        ids.compactMap { library.store.asset(withID: $0)?.filename }
    }

    @Test func aMixedSelectionExportsWhatIsReadyAndNamesTheRest() async throws {
        let library = try await mixed()
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        #expect(store.perform(.exportSelection) && store.isShowingExportSetup && store.alert == nil)
        #expect(store.exportDraftAssets.map(\.filename) == ["A.png"])
        #expect(names(library, store.exportDraftSkipped.undeveloped) == ["B.png", "C.png"])
        #expect(names(library, store.exportDraftSkipped.offline) == ["D.png"])
        #expect(store.exportDraftSkipped.summary.contains("3"))
        store.cancelExportSetup()
        #expect(store.exportDraftSkipped.ids.isEmpty)

        // The whole roll gives the same answer.
        let roll = try #require(store.rolls.first)
        await store.exportRoll(roll.id)
        #expect(store.exportDraftAssets.map(\.filename) == ["A.png"] && store.exportDraftSkipped.ids.count == 3)
        #expect(store.selectedAssets.map(\.filename) == ["A.png"])

        await store.selectSkippedExports()
        #expect(!store.isShowingExportSetup)
        #expect(Set(store.selectedAssets.map(\.filename)) == ["B.png", "C.png", "D.png"])
    }

    @Test func skippedPhotosAreFoundBehindAFilterAndASearch() async throws {
        let library = try await mixed()
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        store.perform(.exportSelection)
        store.libraryFilter.exportState = .current
        store.searchText = "nothing"
        await store.selectSkippedExports()
        #expect(store.selectedAssets.count == 3 && !store.libraryFilter.isActive)
    }

    @Test func convertingFirstComesBackWithAllPhotos() async throws {
        let library = try await mixed()
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        store.perform(.exportSelection)
        store.convertSkippedForExport()
        #expect(!store.isShowingExportSetup && store.isBatchRunning)
        try await waitFor { store.isShowingExportSetup }
        #expect(store.exportDraftAssets.map(\.filename) == ["A.png", "B.png", "C.png"])
        #expect(names(library, store.exportDraftSkipped.ids) == ["D.png"])
        store.cancelExportSetup()
        // One step to undo.
        library.undo()
        #expect(store.allAssets.map(\.isConverted) == [true, false, false, true])
    }

    @Test func aCancelledConversionDoesNotOpenThePanel() async throws {
        let library = try await mixed()
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        store.perform(.exportSelection)
        store.convertSkippedForExport()
        store.cancelBatchOperation()
        try await waitFor { !store.isBatchRunning }
        #expect(!store.isShowingExportSetup)
    }

    @Test func aSelectionWithNothingReadyAsks() async throws {
        let library = try await mixed()
        defer { library.close() }
        let store = library.store
        await store.selectAsset(library.photo(1).id)
        // No answer: nothing happens. The shortcut does the same as the menu.
        #expect(store.perform(.exportSelection, source: .keyboard))
        #expect(library.platform.prompts == [.convertForExport] && !store.isShowingExportSetup && !store.isBatchRunning)
        library.platform.answers = [""]
        #expect(store.perform(.exportSelection, source: .photo(library.photo(1).id)))
        try await waitFor { store.isShowingExportSetup }
        #expect(store.exportDraftAssets.map(\.filename) == ["B.png"] && store.exportDraftSkipped.ids.isEmpty)
        #expect(library.platform.prompts.count == 2)
        store.cancelExportSetup()

        await store.selectAsset(library.photo(3).id)
        #expect(store.perform(.exportSelection) && !store.isShowingExportSetup)
        #expect(store.alert?.parts.first?.key == "studio.exportOffline")
        #expect(library.platform.prompts.count == 2)
    }

    @Test func aRefusedShortcutSaysWhy() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        #expect(store.perform(.reexportChanged, source: .keyboard))
        #expect(store.statusNotice.parts.first?.key == "studio.nothingChanged")
        store.moveSelectionToTrash()
        await store.selectSection(.trash)
        #expect(!store.canPerform(.exportSelection) && store.perform(.exportSelection, source: .keyboard))
        #expect(store.statusNotice.parts.first?.key == "studio.restoreFirst")
    }
}
