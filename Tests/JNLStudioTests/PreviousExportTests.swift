import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct PreviousExportTests {
    @Test func firstUseMissingFolderSpaceAndReplacementNeedReview() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.perform(.exportPrevious)
        #expect(store.isShowingExportSetup && store.exportSetupReason?.parts.first?.key == "studio.firstExport")
        store.exportSameName = .replace
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        store.loadExportQueue()
        store.perform(.exportPrevious)
        #expect(store.exportSetupReason?.parts.first?.key == "studio.reviewReplace")
        store.cancelExportSetup()
        store.exportFreeSpace = { _ in 0 }
        store.perform(.exportPrevious)
        #expect(store.exportSetupReason?.parts.first?.key == "studio.reviewSpace")
        store.cancelExportSetup()
        try FileManager.default.removeItem(at: #require(store.exportDestinationFolder))
        store.perform(.exportPrevious)
        #expect(store.exportSetupReason?.parts.first?.key == "studio.reviewFolder")
        #expect(store.exportJobs.count == 1)
    }

    @Test func sameSettingsAndPlansSkipOfflineAndUndeveloped() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { $0[1].isConverted = false }
        defer { library.close() }
        let store = library.store
        store.selectExportPlan(store.exportPlans.plans[0].id, true)
        store.exportSelection()
        store.exportRecipe.maxLongEdge = 1600
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        try FileManager.default.removeItem(at: store.filteredAssets[2].url)
        store.refreshSourceAvailability()
        store.exportRecipe.maxLongEdge = 800
        store.selectAllVisible()
        store.perform(.exportPrevious)
        #expect(!store.isShowingExportSetup && !store.isShowingExportQueue)
        await store.exportQueueTask?.value
        #expect(store.exportJobs.count == 4)
        #expect(store.exportJobs.prefix(2).map(\.recipe) == store.exportJobs.suffix(2).map(\.recipe))
        #expect(store.statusNotice.parts.last?.arguments == ["2"])
    }
}
