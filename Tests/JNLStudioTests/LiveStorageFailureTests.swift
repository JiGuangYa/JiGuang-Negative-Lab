import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// Move only test-owned files, at the same boundaries as a disconnect.
@MainActor
struct LiveStorageFailureTests {
    private let files = FileManager.default

    @Test(arguments: [false, true])
    func lossDuringMetadataLeavesSelectionAndEditsIntact(card: Bool) async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        let input = library.root.appendingPathComponent(card ? "Card/DCIM/Scans" : "Scans", isDirectory: true)
        try files.createDirectory(at: input, withIntermediateDirectories: true)
        let first = input.appendingPathComponent("1.png")
        try Data([1]).write(to: first)
        try Data([2]).write(to: input.appendingPathComponent("2.png"))
        let moved = library.root.appendingPathComponent("Detached", isDirectory: true)
        let location = library.root.appendingPathComponent("Scans", isDirectory: true)
        library.platform.urls = [library.root]
        if card { library.platform.answers = ["", ""] }
        let selected = store.filteredAssets[1].id
        await TestEngine.$beforeMetadata.withValue({ url in
            guard url.lastPathComponent == "2.png" else { return }
            await store.selectAsset(selected)
            store.setRating(4)
            do { try files.moveItem(at: location, to: moved) } catch { Issue.record(error) }
        }) {
            await store.importURLs([input])
        }
        #expect(!store.isImporting && store.importProgress == nil)
        #expect(store.rolls.count == 1 && store.selectedAssetID == selected)
        #expect(store.alert?.parts.first?.key == (card ? "card.failed" : "studio.importUnavailable"))
        #expect(!store.statusNotice.parts.contains { $0.key == "studio.import" || $0.key == "card.verified" })
        #expect(try library.saved().map(\.rating) == [0, 4])
        #expect(!files.fileExists(atPath: location.path))
        #expect(try Data(contentsOf: moved.appendingPathComponent("1.png")) == Data([1]))
        if card { #expect(try Data(contentsOf: first) == Data([1])) }
        try files.moveItem(at: moved, to: location)
        store.alert = nil
        if card { library.platform.answers = ["", "", ""] }
        await store.importURLs([input])
        #expect(store.rolls.count == 2 && store.selectedRoll?.assets.map(\.filename) == ["1.png", "2.png"])
        #expect(try files.contentsOfDirectory(atPath: location.path).sorted() == ["1.png", "2.png"])
        if card { #expect(store.statusNotice.parts.last?.key == "card.verified") }
        library.undo()
        #expect(store.rolls.count == 1 && store.asset(id: selected)?.rating == 4)
    }

    @Test func missingFolderDoesNotSilentlyImportOnlyOtherFolders() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let folder = library.root.appendingPathComponent("Disconnected", isDirectory: true)
        let scan = library.root.appendingPathComponent("Other.png")
        try Data([2]).write(to: scan)
        await store.importURLs([folder, scan])
        #expect(store.rolls.count == 1 && !store.isImporting)
        #expect(store.alert?.parts.first?.key == "studio.importUnavailable")
        #expect(store.alert?.text.contains(folder.lastPathComponent) == true)
    }

    @Test func missingOriginalDuringPreviewOffersRelinkAfterAnEarlierPositiveProbe() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, photo = library.asset
        #expect(!store.isSourceMissing(photo))
        let moved = library.root.appendingPathComponent("Moved", isDirectory: true)
        try files.createDirectory(at: moved, withIntermediateDirectories: false)
        try files.moveItem(at: photo.url, to: moved.appendingPathComponent(photo.filename))
        await store.renderSelectedPreview()
        #expect(store.previewImage == nil && store.isSourceMissing(photo))
        #expect(store.missingOriginalCount == 1 && !store.canDevelopSelection)
        store.alert = nil
        await store.relinkRoll(try #require(store.selectedRollID), to: moved)
        #expect(!store.isSourceMissing(library.asset) && store.previewShowsSelectedPhoto)
        #expect(library.asset.id == photo.id)
    }

    @Test func chosenFolderLostBeforeEnqueueOrMoveIsNeverRecreated() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let folder = library.root.appendingPathComponent("Mount/Output", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        library.platform.urls = [folder]
        store.exportSelection()
        store.chooseExportDestinationFolder()
        store.usesRollFolders = true
        try files.removeItem(at: folder.deletingLastPathComponent())
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(!files.fileExists(atPath: folder.deletingLastPathComponent().path))
        #expect(store.isShowingExportSetup && store.exportJobs.isEmpty)
        #expect(store.alert?.parts.first?.key == "studio.reviewFolder")
        guard store.exportJobs.isEmpty else { return }
        let available = library.root.appendingPathComponent("Available", isDirectory: true)
        try files.createDirectory(at: available, withIntermediateDirectories: false)
        library.platform.urls = [available]
        store.chooseExportDestinationFolder()
        store.enqueueExportDraft()
        try files.removeItem(at: available)
        await store.exportQueueTask?.value
        #expect(store.exportPause?.reason == .folder)
        let waiting = store.exportJobs
        library.platform.urls = [folder]
        store.moveWaitingExports()
        await store.exportQueueTask?.value
        #expect(store.exportJobs == waiting && store.isExportQueuePaused)
        #expect(!files.fileExists(atPath: folder.deletingLastPathComponent().path))
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        store.moveWaitingExports()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed)
        #expect(store.exportJobs.first?.id == waiting.first?.id)
    }

    @Test func legacyQueueCannotRecreateItsMissingDestination() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let folder = library.root.appendingPathComponent("Mount", isDirectory: true)
        let job = ExportJob(asset: library.asset, destinationURL: folder.appendingPathComponent("a.jpg"), recipe: .standardJPEG)
        try JSONEncoder().encode(ExportQueueDocument(jobs: [job])).write(to: store.storage.exportQueue)
        store.loadExportQueue()
        store.startExportQueueIfNeeded()
        await store.exportQueueTask?.value
        #expect(!files.fileExists(atPath: folder.path))
        #expect(store.exportPause?.reason == .folder && store.pendingExportCount == 1)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        store.resumeExportQueue()
        await store.exportQueueTask?.value
        #expect(try Data(contentsOf: job.destinationURL) == Data(contentsOf: job.asset.url))
        #expect(store.exportJobs.first?.id == job.id && store.exportJobs.first?.status == .completed)
    }

    @Test(arguments: [false, true])
    func disconnectAfterReservationCannotPublishOnASubstitute(replaced: Bool) async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.beginExport(store.filteredAssets)
        let output = try #require(store.exportDestinationFolder)
        let moved = library.root.appendingPathComponent("Detached", isDirectory: true)
        var attempts = 0
        TestEngine.$beforeExport.withValue({
            attempts += 1
            guard attempts == 2 else { return }
            do {
                try files.moveItem(at: output, to: moved)
                if replaced { try files.createDirectory(at: output, withIntermediateDirectories: false) }
            } catch { Issue.record(error) }
        }) {
            store.enqueueExportDraft()
        }
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.completed, .queued])
        #expect(store.exportPause?.reason == .folder && store.exportNotice == .queue)
        #expect(!files.fileExists(atPath: output.appendingPathComponent("B-JNL.jpg").path))
        #expect(try Data(contentsOf: moved.appendingPathComponent("A-JNL.jpg")) == Data(contentsOf: library.asset.url))
        if replaced { try files.removeItem(at: output) }
        try files.moveItem(at: moved, to: output)
        store.resumeExportQueue()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.completed, .completed])
        #expect(try Data(contentsOf: output.appendingPathComponent("B-JNL.jpg")) == Data(contentsOf: store.rolls[0].assets[1].url))
    }

    #if DEBUG
    @Test func lastQueueSaveFailureDoesNotAnnounceSuccessOrRepeatOutput() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, queue = store.storage.exportQueue
        let saved = queue.appendingPathExtension("last")
        store.beforeExportCommit = { _ in
            try files.moveItem(at: queue, to: saved)
            try files.createDirectory(at: queue, withIntermediateDirectories: false)
        }
        store.exportSelection()
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(job.status == .completed && store.hasUnwrittenExportChanges)
        #expect(store.alert?.parts.first?.key == "studio.queueSave")
        #expect(store.statusNotice.parts.first?.key != "studio.done" && store.exportNotice != .reveal)
        #expect(!store.flushPendingSave())
        let prior = try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: saved))
        #expect(prior.jobs.first?.status == .running && prior.jobs.first?.id == job.id)
        try files.removeItem(at: queue)
        try files.moveItem(at: saved, to: queue)
        #expect(store.flushPendingSave())
        store.loadExportQueue()
        store.startExportQueueIfNeeded()
        await store.exportQueueTask?.value
        #expect(store.exportJobs == [job])
        #expect(try files.contentsOfDirectory(atPath: job.destinationURL.deletingLastPathComponent().path) == [job.filename])
    }
    #endif
}
