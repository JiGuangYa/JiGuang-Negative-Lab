import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct LiveStorageRecoveryTests {
    #if os(macOS)
    @Test func unreadableOriginalDoesNotPauseAWritableDestination() async throws {
        let files = FileManager.default, library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, source = library.asset.url
        let original = try Data(contentsOf: source)
        store.beginExport(store.filteredAssets)
        store.enqueueExportDraft()
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: source.path)
        defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path) }
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.failed, .completed])
        #expect(!store.isExportQueuePaused && !store.isSourceMissing(library.asset))
        let first = try #require(store.exportJobs.first)
        #expect(!files.fileExists(atPath: first.destinationURL.path))
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path)
        store.retryFailedExports()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.completed, .completed])
        #expect(try Data(contentsOf: first.destinationURL) == original)
    }
    #endif

    @Test func losingTheSecondCopyCannotReportThatTheCardIsSafeToRemove() async throws {
        let files = FileManager.default, library = try await DarkroomLibrary()
        defer { library.close() }
        let raw = library.root.appendingPathComponent("Card/DCIM/Scans/1.NEF")
        let extra = library.root.appendingPathComponent("Second", isDirectory: true)
        let detached = library.root.appendingPathComponent("Detached", isDirectory: true)
        try files.createDirectory(at: raw.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: extra, withIntermediateDirectories: true)
        try Data([8]).write(to: raw)
        let store = library.store
        library.platform.choices = [[library.root], [extra]]
        library.platform.answers = ["", StudioPrompt.alternativeAnswer]
        await TestEngine.$beforeMetadata.withValue({ url in
            if url.lastPathComponent == "1.NEF", files.fileExists(atPath: extra.path) {
                do { try files.moveItem(at: extra, to: detached) } catch { Issue.record(error) }
            }
        }) { await store.importURLs([raw]) }
        #expect(store.alert?.parts.first?.key == "card.failed")
        #expect(store.rolls.count == 1 && !store.statusNotice.parts.contains { $0.key == "card.verified" })
        for copy in [raw, library.root.appendingPathComponent("Scans/1.NEF"), detached.appendingPathComponent("Scans/1.NEF")] {
            #expect(try Data(contentsOf: copy) == Data([8]))
        }
    }

    @Test func explicitOfflineLinkAndCancellationArePreserved() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let scan = library.root.appendingPathComponent("Original.png")
        await store.importURLs([scan])
        let photo = try #require(store.selectedAsset)
        #expect(photo.url == scan && store.isSourceMissing(photo))
        try Data([9]).write(to: scan)
        await store.relinkRoll(try #require(store.selectedRollID), to: library.root)
        #expect(store.selectedAssetID == photo.id && store.previewShowsSelectedPhoto)
        let other = library.root.appendingPathComponent("Other.png")
        try Data([3]).write(to: other)
        let before = store.rolls
        await TestEngine.$beforeMetadata.withValue({ url in
            guard url.lastPathComponent == "Other.png" else { return }
            do { try FileManager.default.removeItem(at: url) } catch { Issue.record(error) }
            store.cancelImport()
        }) { await store.importURLs([other]) }
        #expect(store.rolls == before && !store.isImporting && store.alert == nil)
        #expect(store.statusNotice.parts.first?.key == "studio.importCancelled")
    }

    @Test func sourceLostDuringEncodingFailsAloneAndCanBeRelinked() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, first = library.asset
        let moved = library.root.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: false)
        let original = moved.appendingPathComponent(first.filename)
        store.beginExport(store.filteredAssets)
        TestEngine.$beforeExport.withValue({
            guard !FileManager.default.fileExists(atPath: original.path) else { return }
            do { try FileManager.default.moveItem(at: first.url, to: original) } catch { Issue.record(error) }
        }) { store.enqueueExportDraft() }
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.failed, .completed])
        #expect(!store.isExportQueuePaused && store.isSourceMissing(first))
        let failure = try #require(store.exportJobs.first)
        #expect(failure.failureMessage?.contains(first.filename) == true)
        let second = try #require(store.exportJobs.last)
        let good = try Data(contentsOf: second.destinationURL)
        await store.relinkRoll(try #require(store.selectedRollID), to: moved)
        store.retryFailedExports()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.completed, .completed])
        #expect(store.exportJobs.first?.id == failure.id && store.exportJobs.last == second)
        #expect(try Data(contentsOf: failure.destinationURL) == Data(contentsOf: original))
        #expect(try Data(contentsOf: second.destinationURL) == good)
    }

    #if DEBUG
    @Test func lostStagedBytesDoNotProduceAnEmptyExport() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.beforeExportCommit = { try Data().write(to: $0) }
        store.exportSelection()
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(job.status == .failed && store.lastExportedFile == nil)
        #expect(library.asset.lastExport == nil)
        #expect(!FileManager.default.fileExists(atPath: job.destinationURL.path))
        store.beforeExportCommit = nil
        store.retryFailedExports()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed)
        #expect(try Data(contentsOf: job.destinationURL) == Data(contentsOf: job.asset.url))
    }

    @Test func cancellationAtCommitNeverReplacesTheApprovedFile() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        let out = try #require(store.exportDestinationFolder)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let previous = out.appendingPathComponent("A-JNL.jpg")
        try Data([42]).write(to: previous)
        store.exportSameName = .replace
        store.beforeExportCommit = { [weak store] _ in store?.cancelPendingExports() }
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .cancelled && store.lastExportedFile == nil)
        #expect(try Data(contentsOf: previous) == Data([42]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == [previous.lastPathComponent])
        #expect(store.flushPendingSave())
        store.loadExportQueue()
        #expect(store.exportJobs.first?.status == .cancelled && store.pendingExportCount == 0)
    }
    #endif

    @Test func destinationReplacedWhileWaitingDoesNotReceiveExports() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        store.enqueueExportDraft()
        let folder = try #require(store.exportDestinationFolder)
        let detached = library.root.appendingPathComponent("Detached", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: detached)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        await store.exportQueueTask?.value
        #expect(store.exportPause?.reason == .folder && store.pendingExportCount == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: detached, to: folder)
        store.resumeExportQueue()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["A-JNL.jpg"])
    }

    @Test func retryWithReconnectedSourceClearsTheOfflineBadge() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, photo = library.asset
        let detached = library.root.appendingPathComponent("Detached")
        store.exportSelection()
        store.enqueueExportDraft()
        try FileManager.default.moveItem(at: photo.url, to: detached)
        await store.exportQueueTask?.value
        store.refreshSourceAvailability()
        #expect(store.isSourceMissing(photo) && store.failedExportCount == 1)
        try FileManager.default.moveItem(at: detached, to: photo.url)
        store.retryFailedExports()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed && !store.isSourceMissing(photo))
    }

    @Test func anotherDiskCannotSupplyASkipDecision() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSameName = .skip
        store.exportSelection()
        store.enqueueExportDraft()
        let job = try #require(store.exportJobs.first)
        let folder = job.destinationURL.deletingLastPathComponent()
        let detached = library.root.appendingPathComponent("Detached", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: detached)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([7]).write(to: job.destinationURL)
        await store.exportQueueTask?.value
        #expect(store.exportPause?.reason == .folder && store.pendingExportCount == 1)
        #expect(store.exportJobs.first?.skipped != true)
        #expect(try Data(contentsOf: job.destinationURL) == Data([7]))
    }

    #if DEBUG
    @Test func aReaderCannotResumeAndTheNextWriterContinuesOnlyWaitingJobs() async throws {
        var first: DarkroomLibrary? = try await DarkroomLibrary(["A.png", "B.png"])
        let root = try #require(first?.root), platform = try #require(first?.platform)
        defer {
            platform.defaults.removePersistentDomain(forName: platform.suite)
            try? FileManager.default.removeItem(at: root)
        }
        let queue = platform.storage.exportQueue
        let closed = { [weak owner = first?.store] in owner == nil }
        var count = 0
        first?.store.beforeExportCommit = { _ in
            count += 1
            if count == 2 { throw CocoaError(.fileWriteNoPermission) }
        }
        first?.store.selectAllVisible()
        first?.store.exportSelection()
        first?.store.enqueueExportDraft()
        await first?.store.exportQueueTask?.value
        #expect(first?.store.exportPause?.reason == .permission && first?.store.flushPendingSave() == true)
        let jobs = try #require(first?.store.exportJobs)
        let completed = try #require(jobs.first)
        let identity = try OriginalIdentity(completed.destinationURL)
        let saved = try Data(contentsOf: queue)
        let reader = LibraryStore(platform: platform, makeEngine: { TestEngine() })
        await reader.startup?.value
        #expect(reader.isLibraryWriteProtected && !reader.canWriteExportQueue)
        reader.resumeExportQueue()
        reader.cancelPendingExports()
        #expect(reader.exportQueueTask == nil && reader.exportJobs == jobs)
        #expect(try Data(contentsOf: queue) == saved)
        // A pending write can outlive the store. Force that overlap even on
        // a quiet machine, then wait for the actual lock before opening once.
        var finishingWriter = first?.store.libraryWriter
        first = nil
        let deadline = ContinuousClock.now + .seconds(20)
        while !closed() && ContinuousClock.now < deadline { await Task.yield() }
        try #require(closed())
        func lockAvailable() throws -> Bool {
            // Scope the probe to this call so it releases a successful lock.
            let probe = LibraryWriteLock(library: platform.storage.library)
            if probe.checkAccess() { return true }
            try #require(probe.status.notice?.parts.first?.key == "studio.conflict")
            return false
        }
        try #require(try !lockAvailable())
        try #require(finishingWriter?.canWrite() == true)
        finishingWriter = nil
        while try !lockAvailable() {
            try #require(ContinuousClock.now < deadline, "First writer did not release the library lock")
            await Task.yield()
        }
        let reopened = LibraryStore(platform: platform, makeEngine: { TestEngine() })
        await reopened.startup?.value
        #expect(reopened.canWriteExportQueue)
        #expect(reopened.exportPause?.reason == .permission)
        #expect(reopened.isExportQueuePaused && reopened.exportJobs.map(\.status) == [.completed, .queued])
        reopened.resumeExportQueue()
        await reopened.exportQueueTask?.value
        #expect(reopened.exportJobs.map(\.id) == jobs.map(\.id))
        #expect(reopened.exportJobs.map(\.status) == [.completed, .completed])
        #expect(try OriginalIdentity(completed.destinationURL) == identity)
        #expect(reopened.flushPendingSave())
        #expect(!reader.canWriteExportQueue && reader.exportJobs == jobs)
    }
    #endif
}
