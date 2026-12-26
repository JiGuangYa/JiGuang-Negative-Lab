import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// Long jobs that end while the user is elsewhere say so once.
@Suite(.serialized)
@MainActor
struct FinishedNoticeTests {
    /// A library whose next job seems to take this many seconds, in the background.
    private func library(
        _ names: [String] = ["A.png", "B.png"], taking seconds: TimeInterval = 21, prepare: (inout [FilmAsset]) -> Void = { _ in }
    ) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(names, prepare: prepare)
        library.platform.isInFront = false
        var looks = 0
        library.store.uptime = {
            looks += 1
            return looks % 2 == 1 ? 1000 : 1000 + seconds
        }
        return library
    }

    private func export(_ store: LibraryStore) async {
        store.beginExport(store.filteredAssets)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
    }

    @Test func onlyLongJobsInTheBackgroundNotify() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, platform = library.platform
        await export(store)
        #expect(platform.notices.map(\.text) == ["2 张已导出"] && platform.attentionCount == 0)
        #expect(!platform.notices[0].text.contains("A") && !platform.notices[0].text.contains(store.rolls[0].name))
        // The click shows the files.
        platform.notices[0].open()
        #expect(platform.revealed == store.lastExportedFile && platform.revealed != nil && !store.isShowingExportQueue)
    }

    @Test(arguments: [(19.0, false, true), (20.0, false, true), (21.0, true, true), (21.0, false, false)])
    func otherwiseTheIconAsksAsBefore(seconds: Double, front: Bool, allowed: Bool) async throws {
        let library = try await library(taking: seconds)
        defer { library.close() }
        library.platform.isInFront = front
        library.store.notifiesWhenFinished = allowed
        await export(library.store)
        #expect(library.platform.notices.isEmpty && library.platform.attentionCount == 1)
        #expect(library.store.finishedExportCount == 2)
    }

    @Test func aRefusalKeepsTheOldSignal() async throws {
        let library = try await library()
        defer { library.close() }
        library.platform.refusesNotices = true
        #expect(library.store.notifiesWhenFinished)
        await export(library.store)
        #expect(library.platform.notices.isEmpty && library.platform.attentionCount == 1)
    }

    @Test func aBatchTellsWhatFailedAndACancelledOneNothing() async throws {
        let library = try await library(["A.png", "B.png", "C.png"]) { for index in $0.indices { $0[index].isConverted = false } }
        defer { library.close() }
        let store = library.store, platform = library.platform
        await library.engine.refuse(["B.png"])
        await store.selectSection(.allPhotos)
        store.selectAllVisible()
        #expect(store.perform(.convert))
        await store.batchTask?.value
        #expect(platform.notices.map(\.text) == ["2 张已去色罩，1 张失败"])
        platform.notices[0].open()
        #expect(store.isShowingBatchFailures)

        await library.engine.refuse([])
        store.retryBatch()
        #expect(store.isBatchRunning)
        store.cancelBatchOperation()
        await store.batchTask?.value
        #expect(platform.notices.count == 1 && platform.attentionCount == 0)
    }

    #if DEBUG
    @Test func failuresAndPausesOpenTheQueue() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, platform = library.platform
        struct Broken: Error {}
        var attempts = 0
        store.beforeExportCommit = { _ in
            attempts += 1
            if attempts == 2 { throw Broken() }
        }
        await export(store)
        #expect(platform.notices.last?.text == "1 张已导出，1 张失败")
        platform.notices.last?.open()
        #expect(store.isShowingExportQueue)

        // A panel that is open keeps its place.
        store.isShowingExportQueue = false
        store.beginContactSheet()
        platform.notices.last?.open()
        #expect(!store.isShowingExportQueue)
        store.endContactSheet()

        store.beforeExportCommit = { _ in throw POSIXError(.ENOSPC) }
        await export(store)
        #expect(store.isExportQueuePaused && platform.notices.last?.text == "导出已暂停，还剩 2 张")
        platform.notices.last?.open()
        #expect(store.isShowingExportQueue && platform.notices.count == 2)
    }
    #endif

    @Test func sheetsAlbumsAndPrintsHaveTheirOwnWords() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, platform = library.platform
        store.beginContactSheet()
        await store.printContactSheet(to: library.root.appendingPathComponent("Sheet.pdf"))?.value
        #expect(platform.notices.map(\.text) == ["接触印样已保存"])
        let sheet = store.contactSheet?.files.first
        store.endContactSheet()
        platform.notices[0].open()
        #expect(platform.revealed == sheet && sheet != nil)

        // The user stopped this one.
        store.beginContactSheet()
        let task = store.printContactSheet(to: library.root.appendingPathComponent("Stopped.pdf"))
        store.cancelContactSheet()
        await task?.value
        store.endContactSheet()
        #expect(platform.notices.count == 1)

        store.uptime = library.clock(21)
        #expect(store.perform(.webAlbum))
        store.webAlbumRecipe.packaging = .file
        await store.writeWebAlbum(to: library.root.appendingPathComponent("album.html"))?.value
        #expect(platform.notices.last?.text == "网页相册已保存")
        store.endWebAlbum()

        platform.printer = TestPrinter()
        store.beginPhotoPrint()
        await store.printPhotos()?.value
        #expect(platform.notices.last?.text == "1 页已送到打印机" && platform.notices.count == 3)
    }
}

@MainActor
private extension DarkroomLibrary {
    /// Starts again: a job that was stopped looks at the clock only once.
    func clock(_ seconds: TimeInterval) -> () -> TimeInterval {
        var looks = 0
        return {
            looks += 1
            return looks % 2 == 1 ? 1000 : 1000 + seconds
        }
    }
}
