import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct ExportRecoveryTests {
    #if DEBUG
    @Test func fullDiskPausesAtNineAndSurvivesReload() async throws {
        let library = try await DarkroomLibrary((1...36).map { "\($0).png" })
        defer { library.close() }
        let store = library.store
        var attempts = 0
        store.beforeExportCommit = { _ in
            attempts += 1
            if attempts == 9 { throw POSIXError(.ENOSPC) }
        }
        store.beginExport(store.filteredAssets)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(attempts == 9 && store.finishedExportCount == 8 && store.pendingExportCount == 28)
        #expect(store.failedExportCount == 0 && store.exportNotice == .queue)
        store.exportPause = nil
        store.loadExportQueue()
        store.startExportQueueIfNeeded()
        #expect(store.isExportQueuePaused && !store.blocksUpdateRestart && store.exportQueueTask == nil)
        store.resumeExportQueue()
        await store.exportQueueTask?.value
        #expect(attempts == 37 && store.exportJobs.allSatisfy { $0.status == .completed })
        #expect(Set(store.exportJobs.map(\.destinationURL)).count == 36)
    }

    @Test func movePausedBatchRechecksNamesAndKeepsPlans() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.selectExportPlan(store.exportPlans.plans[0].id, true)
        store.beforeExportCommit = { _ in throw NSError(domain: "Win32", code: 5) }
        store.beginExport(store.filteredAssets)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(store.exportPause?.reason == .permission)
        store.beforeExportCommit = nil
        library.platform.urls = [library.root]
        try Data().write(to: library.root.appendingPathComponent("A-JNL.jpg"))
        store.moveWaitingExports()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.filename) == ["A-JNL-2.jpg", "A-JNL.tif"])
        #expect(store.exportJobs.last?.destinationURL.deletingLastPathComponent().lastPathComponent == "TIFF 16-bit")
        #expect(store.exportJobs.allSatisfy { $0.status == .completed })
    }
    #endif

    @Test func missingPhotoFailsAlone() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.beginExport(store.filteredAssets)
        store.enqueueExportDraft()
        try FileManager.default.removeItem(at: store.exportJobs[0].asset.url)
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.failed, .completed])
    }
}
