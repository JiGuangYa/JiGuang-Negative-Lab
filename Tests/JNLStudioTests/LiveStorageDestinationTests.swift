import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct LiveStorageDestinationTests {
    private let files = FileManager.default

    private func choose(_ library: DarkroomLibrary) throws -> URL {
        let folder = library.root.appendingPathComponent("Chosen", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        library.platform.urls = [folder]
        library.store.chooseExportDestinationFolder()
        try #require(library.store.exportDestinationFolder?.path == folder.standardizedFileURL.path)
        return folder
    }

    private func replace(_ folder: URL) throws -> URL {
        let original = folder.deletingLastPathComponent().appendingPathComponent("Disconnected", isDirectory: true)
        try files.moveItem(at: folder, to: original)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        return original
    }

    @Test(arguments: [SameNamePolicy.rename, .replace, .skip])
    func swapAfterPickerBeforeConfirmation(_ policy: SameNamePolicy) async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        let chosen = try choose(library)
        store.exportSameName = policy
        let draft = store.exportDraftAssets
        let disconnected = try replace(chosen)
        let other = chosen.appendingPathComponent("A-JNL.jpg")
        try Data([42]).write(to: other)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(try Data(contentsOf: other) == Data([42]))
        #expect(try files.contentsOfDirectory(atPath: chosen.path) == [other.lastPathComponent])
        #expect(store.exportJobs.isEmpty && store.isShowingExportSetup && store.alert != nil)
        guard store.isShowingExportSetup else { return }
        #expect(store.exportDraftAssets == draft && store.exportSameName == policy)
        #expect(store.previousExport == nil && store.statusNotice.parts.first?.key != "studio.allSkipped")
        let substitute = library.root.appendingPathComponent("Substitute", isDirectory: true)
        try files.moveItem(at: chosen, to: substitute)
        try files.moveItem(at: disconnected, to: chosen)
        store.alert = nil
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.completed])
        #expect(store.previousExport?.policy == policy && store.alert == nil)
        #expect(try Data(contentsOf: other) == Data(contentsOf: library.asset.url))
        #expect(try Data(contentsOf: substitute.appendingPathComponent(other.lastPathComponent)) == Data([42]))
    }

    @Test func recipeRefreshCannotAuthorizeASubstituteButPickingItAgainCan() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        let chosen = try choose(library)
        store.checkExport()
        await store.exportCheckTask?.value
        try #require(store.exportPreflight?.files == 1)
        _ = try replace(chosen)
        store.usesRollFolders = true
        store.selectExportPlan(store.exportPlans.plans[0].id, true)
        store.checkExport()
        await store.exportCheckTask?.value
        #expect(store.exportPreflight == nil)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(try files.contentsOfDirectory(atPath: chosen.path).isEmpty)
        #expect(store.exportJobs.isEmpty && store.alert != nil && store.isShowingExportSetup)
        guard store.isShowingExportSetup else { return }
        store.alert = nil
        store.chooseExportDestinationFolder()
        store.checkExport()
        await store.exportCheckTask?.value
        #expect(store.exportPreflight?.files == 2 && store.exportSetupReason == nil)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.completed, .completed])
        #expect(store.alert == nil)
    }

    @Test func previousExportKeepsItsOwnFolderEvenAfterChoosingAnother() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        let chosen = try choose(library)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        let completed = try #require(store.exportJobs.first)
        library.platform.urls = [library.root]
        store.chooseExportDestinationFolder()
        let disconnected = try replace(chosen)
        store.perform(.exportPrevious)
        await store.exportQueueTask?.value
        #expect(store.isShowingExportSetup && store.exportSetupReason != nil)
        #expect(store.exportJobs == [completed])
        #expect(try files.contentsOfDirectory(atPath: chosen.path).isEmpty)
        #expect(try Data(contentsOf: disconnected.appendingPathComponent(completed.filename)) == Data(contentsOf: library.asset.url))
    }

    @Test func refusedConfirmationKeepsTheEntireMixedDraft() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[1].isConverted = false }
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        store.exportSelection()
        let folder = try choose(library)
        let ready = store.exportDraftAssets, skipped = store.exportDraftSkipped
        try #require(ready.count == 1 && skipped.undeveloped.count == 1)
        _ = try replace(folder)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(store.exportDraftAssets == ready && store.exportDraftSkipped == skipped)
        #expect(store.isShowingExportSetup && store.exportJobs.isEmpty)
    }

    @Test func quickExportDoesNotReportCollisionsFromASubstituteDuringTheSpaceCheck() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        let folder = try choose(library)
        store.exportSameName = .replace
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        let detached = library.root.appendingPathComponent("Offline", isDirectory: true)
        store.exportFreeSpace = { url in
            do {
                try FileManager.default.moveItem(at: url, to: detached)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                try Data([1]).write(to: url.appendingPathComponent(job.filename))
            } catch { Issue.record(error) }
            return 1_000_000_000
        }
        store.perform(.exportPrevious)
        await store.exportQueueTask?.value
        #expect(store.exportSetupReason?.parts.first?.key == "studio.exportFolderChanged")
        #expect(store.exportJobs == [job] && store.isShowingExportSetup)
        #expect(try Data(contentsOf: folder.appendingPathComponent(job.filename)) == Data([1]))
    }

    @Test func aNewLeafBelongsToTheParentThatWasRequested() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let parent = library.root.appendingPathComponent("Disk", isDirectory: true)
        try files.createDirectory(at: parent, withIntermediateDirectories: false)
        let output = parent.appendingPathComponent("New", isDirectory: true)
        store.exportSelection()
        store.exportDestinationFolder = output
        let detached = try replace(parent)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(!files.fileExists(atPath: output.path))
        #expect(store.exportJobs.isEmpty && store.isShowingExportSetup)
        guard store.isShowingExportSetup else { return }
        try files.removeItem(at: parent)
        try files.moveItem(at: detached, to: parent)
        store.alert = nil
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.status) == [.completed])
        #expect(try files.contentsOfDirectory(atPath: output.path) == ["A-JNL.jpg"])
    }

    @Test func movingTheQueueUpdatesTheFolderForThisJobAndTheNextQuickExport() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        let first = try choose(library)
        store.enqueueExportDraft()
        let job = try #require(store.exportJobs.first)
        try files.removeItem(at: first)
        await store.exportQueueTask?.value
        try #require(store.exportPause?.reason == .folder)
        let moved = library.root.appendingPathComponent("Moved", isDirectory: true)
        try files.createDirectory(at: moved, withIntermediateDirectories: false)
        library.platform.urls = [moved]
        store.moveWaitingExports()
        await store.exportQueueTask?.value
        try #require(store.exportJobs.first?.status == .completed && store.exportJobs.first?.id == job.id)
        let original = try replace(moved)
        store.perform(.exportPrevious)
        await store.exportQueueTask?.value
        #expect(store.isShowingExportSetup && store.exportJobs.count == 1)
        #expect(try files.contentsOfDirectory(atPath: moved.path).isEmpty)
        #expect(try files.contentsOfDirectory(atPath: original.path) == [job.filename])
    }

    @Test func tetherStopsOnlyExportWhenTheDirectoryIsReplaced() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, chosen = try choose(library)
        let input = library.root.appendingPathComponent("Camera", isDirectory: true)
        try files.createDirectory(at: input, withIntermediateDirectories: false)
        store.tetherInterval = .seconds(3600)
        store.beginTether(into: store.rolls[0].id)
        await store.setTetherFolder(input)?.value
        store.tetherDraft?.includesExisting = true
        store.setTetherAutoExport(true)
        store.startTether()
        let id = try #require(store.tether?.id)
        _ = try replace(chosen)
        let source = input.appendingPathComponent("F.nef")
        try Data([7]).write(to: source)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let shot = WatchedFile(url: source, size: 1, modified: now)
        for time in [now, now + 1] { await store.pollTether([shot], at: time, for: id) }
        await store.exportQueueTask?.value
        #expect(store.tether?.received == 1 && store.tether?.exports.stopped == .folder)
        #expect(!store.tetherAutoExports && store.exportJobs.isEmpty)
        #expect(try files.contentsOfDirectory(atPath: chosen.path).isEmpty)
        #expect(try Data(contentsOf: source) == Data([7]))
    }
}
