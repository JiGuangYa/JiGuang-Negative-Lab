import Foundation
import Testing
@testable import JNLStudio

@MainActor
struct LiveStorageSaveTests {
    @Test func queueFolderLostBeforeTheLastSaveIsNotRecreated() async throws {
        let files = FileManager.default, root = try temporaryFolder()
        defer { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("Drive/Queue", isDirectory: true)
        let moved = root.appendingPathComponent("Disconnected", isDirectory: true)
        let queue = folder.appendingPathComponent("queue.json")
        let photo = root.appendingPathComponent("scan.png")
        let original = root.appendingPathComponent("library.json")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: photo)
        try JSONEncoder().encode([FilmRoll(name: "A", assets: [FilmAsset(url: photo, isConverted: true)])]).write(to: original)
        let platform = TestPlatform(environment: [
            "JNL_LIBRARY_PATH": original.path, "JNL_EXPORT_QUEUE_PATH": queue.path,
            "JNL_EXPORT_DESTINATION_PATH": root.appendingPathComponent("out").path,
            "JNL_DEFAULTS_SUITE": "JNLStorage." + UUID().uuidString,
        ])
        defer { platform.defaults.removePersistentDomain(forName: platform.suite) }
        let store = LibraryStore(platform: platform, makeEngine: { TestEngine() })
        await store.startup?.value
        store.exportSelection()
        TestEngine.$beforeExport.withValue({
            do { try files.moveItem(at: folder.deletingLastPathComponent(), to: moved) }
            catch { Issue.record(error) }
        }) { store.enqueueExportDraft() }
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(job.status == .completed && store.hasFailedWrites)
        #expect(!store.flushPendingSave())
        #expect(!files.fileExists(atPath: folder.deletingLastPathComponent().path))
        let previous = moved.appendingPathComponent("Queue/queue.json")
        #expect(try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: previous)).jobs.first?.status == .running)
        guard !files.fileExists(atPath: folder.deletingLastPathComponent().path) else { return }
        try files.moveItem(at: moved, to: folder.deletingLastPathComponent())
        store.resumeExportQueue()
        #expect(!store.hasFailedWrites && store.exportQueueTask == nil)
        #expect(try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: queue)).jobs == [job])
        #expect(try Data(contentsOf: job.destinationURL) == Data([1]))
    }

    @Test func retryAfterAFailedFinalSnapshotFoldsEverySavedEdit() async throws {
        let files = FileManager.default, root = try temporaryFolder()
        defer { try? files.removeItem(at: root) }
        let library = root.appendingPathComponent("library.json"), previous = root.appendingPathComponent("before.json")
        let journal = LibraryJournal.location(for: library)
        let writer = LibraryWriter(url: library, journalThreshold: 0, snapshotDelay: .seconds(3600))
        let rolls = [FilmRoll(name: "A"), FilmRoll(name: String(repeating: "x", count: 2048))]
        try writer.writeAndWait(.init(generation: 1, rolls: rolls, allowsBackup: false)).get()
        var edited = rolls
        edited[0].name = "Edited"
        let result = await withCheckedContinuation { done in
            writer.submit(.init(generation: 2, rolls: edited, allowsBackup: false)) { done.resume(returning: $0) }
        }
        try result.get()
        let intact = try Data(contentsOf: library), edits = try Data(contentsOf: journal)
        try files.moveItem(at: library, to: previous)
        try files.createDirectory(at: library, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try writer.settle().get() }
        #expect(try Data(contentsOf: previous) == intact)
        #expect(try Data(contentsOf: journal) == edits)
        try files.removeItem(at: library)
        try files.moveItem(at: previous, to: library)
        try writer.settle().get()
        #expect(!files.fileExists(atPath: journal.path))
        #expect(try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library)) == edited)
    }

    @Test(arguments: [CocoaError.Code.fileWriteOutOfSpace, .fileWriteNoPermission])
    func failedFlushPreservesTheOnlyGoodFile(code: CocoaError.Code) throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("library.json")
        let old = try JSONEncoder().encode([FilmRoll(name: "A")])
        let edited = try JSONEncoder().encode([FilmRoll(name: "Edited")])
        try VerifiedStorage.write(old, to: url)
        #expect(throws: CocoaError.self) {
            try VerifiedStorage.write(edited, to: url, beforeVerify: { _ in throw CocoaError(code) })
        }
        #expect(try Data(contentsOf: url) == old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["library.json"])
        try VerifiedStorage.write(edited, to: url)
        #expect(try Data(contentsOf: url) == edited)
    }
}
