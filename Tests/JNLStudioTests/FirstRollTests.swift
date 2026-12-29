import Foundation
import JNLCore
import Observation
import Testing
@testable import JNLStudio

@MainActor
private final class FirstLibrary {
    let root: URL
    let platform: TestPlatform
    let engine = TestEngine()
    let store: LibraryStore
    let undo = StudioUndoHistory()

    init() async throws {
        let root = try temporaryFolder()
        self.root = root
        var paths = [String: String]()
        for key in ["LIBRARY", "PRESETS", "FILM_STRIP_TEMPLATES", "SCAN_RIGS", "COLOR_LOOKS",
                    "SMART_ALBUMS", "PHOTO_ALBUMS", "EXPORT_QUEUE", "EXPORT_DESTINATION"] {
            paths["JNL_\(key)_PATH"] = root.appendingPathComponent(key).path
        }
        #if os(macOS)
        paths["JNL_DEFAULTS_SUITE"] = root.appendingPathComponent("defaults").path
        #else
        paths["JNL_DEFAULTS_SUITE"] = "JNLFirstRoll." + UUID().uuidString
        #endif
        platform = TestPlatform(environment: paths)
        store = LibraryStore(platform: platform) { [engine] in engine }
        store.undoManager = undo
        await store.startup?.value
    }

    func close() {
        _ = store.flushPendingSave()
        platform.defaults.removePersistentDomain(forName: platform.suite)
        try? FileManager.default.removeItem(at: root)
    }

    func scans(_ count: Int, _ name: String = "Roll") throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 1...count { try Data("\(name)-\(i)".utf8).write(to: folder.appendingPathComponent("\(i).png")) }
        return folder
    }

    func developFirst(_ count: Int = 3) async throws -> FirstRollHint {
        await store.importURLs([try scans(count)])
        #expect(store.showsMaskHint && store.firstRollHint == nil && !store.convertsImports)
        #expect(store.exportNotice == .convertRoll)
        #expect(store.perform(.convert))
        await store.awaitPreview(settlingEdit: true)
        #expect(!store.showsMaskHint)
        return try #require(store.firstRollHint)
    }

    /// The roll command loads its selection in a separate task. Wait for
    /// the sheet itself, even if another suite occupies the main actor.
    func awaitSetup() async throws {
        await store.batchTask?.value
        if !store.isShowingExportSetup {
            let (changes, signal) = AsyncStream<Void>.makeStream()
            withObservationTracking { _ = store.isShowingExportSetup } onChange: { signal.finish() }
            var iterator = changes.makeAsyncIterator()
            _ = await iterator.next()
        }
        try #require(store.isShowingExportSetup)
    }
}

@Suite(.serialized, .timeLimit(.minutes(3))) @MainActor
struct FirstRollTests {
    @Test func localizedStartRetainsTheCompleteManual() throws {
        for (language, title) in [("en", "A first positive in five minutes"), ("zh-Hans", "五分钟得到第一张正片"),
                                  ("zh-Hant", "五分鐘得到第一張正片"), ("ja", "5分で最初のポジを作る")] {
            let guide = Guide.chapters(language)
            let first = try #require(guide.first)
            #expect(first.title == title && guide.map(\.id) == Guide.english.map(\.id))
            #expect(first.sections.map(\.id) == ["00-start-here", "window", "undo"])
            let runs = first.sections.flatMap(\.blocks).flatMap(\.rows).joined().joined()
            #expect(runs.contains { $0.text.contains("95%") })
            #expect(runs.contains { $0.link == "app:command/exportRoll" })
            #expect(runs.contains { $0.link == "app:command/exportSelection" })
        }
    }

    @Test func scopeAndFilesAreReviewedBeforeWriting() async throws {
        let library = try await FirstLibrary()
        defer { library.close() }
        let s = library.store
        s.importWithPanel() // Cancel at the file chooser.
        #expect(s.rolls.isEmpty && !s.isImporting && s.firstRollHint == nil)
        let hint = try await library.developFirst()
        #expect(hint.remaining == 2 && hint.total == 3 && s.exportRecipe == .standardJPEG)
        s.followFirstRoll(hint, .photo)
        #expect(s.isShowingExportSetup && s.exportDraftAssets.map(\.id) == [hint.photoID])
        #expect(s.firstRollReviewCount == 3 && s.exportDraftFileCount == 1)
        let folder = try #require(s.exportDestinationFolder)
        s.chooseExportDestinationFolder() // Cancel at the destination chooser.
        #expect(s.exportDestinationFolder == folder && s.exportJobs.isEmpty)
        s.cancelExportSetup()
        #expect(s.firstRollHint == hint && !s.isShowingExportSetup && s.exportJobs.isEmpty)

        s.setExposure(0.7)
        await s.awaitPreview(settlingEdit: true)
        s.followFirstRoll(hint, .roll)
        #expect(s.isBatchRunning && s.batchState.total == 2)
        try await library.awaitSetup()
        #expect(s.exportDraftAssets.map(\.id) == s.filteredAssets.map(\.id))
        #expect(s.selectedAssetCount == 3 && s.exportDraftAssets.first?.adjustments.exposure == 0.7)
        #expect(s.exportDraftSkipped.ids.isEmpty && s.exportDraftFileCount == 3 && s.firstRollReviewCount == 3)
        #expect(s.exportJobs.isEmpty && s.previousExport == nil && !s.convertsImports)
        s.enqueueExportDraft()
        await s.exportQueueTask?.value
        #expect(s.exportJobs.count == 3 && s.exportJobs.allSatisfy { $0.status == .completed && $0.recipe == .standardJPEG })
        #expect(s.exportJobs.allSatisfy { FileManager.default.fileExists(atPath: $0.destinationURL.path) })
        #expect(s.exportNotice == .reveal)
        s.clearFinishedExports()
        await s.selectAsset(hint.photoID)
        #expect(s.previousExport != nil && s.firstRollHint == nil)
        s.followFirstRoll(hint, .roll)
        #expect(!s.isShowingExportSetup && !s.isBatchRunning && s.exportJobs.isEmpty)
    }

    @Test func cancelledConversionNeverOpensTheSheet() async throws {
        let library = try await FirstLibrary()
        defer { library.close() }
        let s = library.store
        let hint = try await library.developFirst()
        s.followFirstRoll(hint, .roll)
        let task = try #require(s.batchTask)
        s.cancelBatchOperation()
        await task.value
        #expect(!s.isShowingExportSetup && s.exportJobs.isEmpty && s.firstRollHint == hint)
        #expect(s.allAssets.map(\.isConverted) == [true, false, false])
    }

    @Test func undoAndDismissalDoNotChangePreferences() async throws {
        let library = try await FirstLibrary()
        defer { library.close() }
        let s = library.store
        s.exportRecipe = .archivalTIFF
        s.selectExportPlan(s.exportPlans.plans[1].id, true)
        let plans = s.exportPlans
        let hint = try await library.developFirst()
        s.followFirstRoll(hint, .roll)
        try await library.awaitSetup()
        #expect(s.exportDraftFileCount == 6 && s.exportRecipe == .archivalTIFF && s.exportPlans == plans)
        s.cancelExportSetup()
        #expect(s.exportJobs.isEmpty && s.previousExport == nil && s.exportRecipe == .archivalTIFF)
        #expect(s.perform(.undo))
        await s.awaitPreview(settlingEdit: true)
        #expect(s.allAssets.map(\.isConverted) == [true, false, false])
        #expect(s.firstRollHint == hint)
        s.followFirstRoll(hint, .dismiss)
        #expect(s.firstRollHint == nil && !s.convertsImports && s.exportPlans == plans)
        #expect(s.perform(.undo))
        #expect(s.showsMaskHint && s.allAssets.allSatisfy { !$0.isDeveloped })
        #expect(s.perform(.redo))
        await s.awaitPreview(settlingEdit: true)
        #expect(s.firstRollHint == nil && !s.isShowingExportSetup && s.exportJobs.isEmpty)
    }

    @Test func onePhotoOffersOnlyThePhotoAndCanCancelTheQueuedJob() async throws {
        let library = try await FirstLibrary()
        defer { library.close() }
        let s = library.store, hint = try await library.developFirst(1)
        #expect(hint.total == 1 && hint.remaining == 0)
        s.followFirstRoll(hint, .roll)
        #expect(!s.isShowingExportSetup && !s.isBatchRunning)
        s.followFirstRoll(hint, .photo)
        #expect(s.firstRollReviewCount == 1 && s.exportDraftFileCount == 1 && s.exportJobs.isEmpty)
        await library.engine.holdExports(true)
        s.enqueueExportDraft()
        s.cancelPendingExports()
        await library.engine.holdExports(false)
        await s.exportQueueTask?.value
        let job = try #require(s.exportJobs.first)
        #expect(job.status == .cancelled && !FileManager.default.fileExists(atPath: job.destinationURL.path))
    }

    @Test func readySlidesAndLockedPositivesAreNeverConvertedAgain() async throws {
        let library = try await FirstLibrary()
        defer { library.close() }
        let s = library.store, old = try await library.developFirst()
        s.setLocked(true, [old.photoID])
        s.rolls[0].assets[1].isSlide = true
        let original = s.allAssets[0], slide = s.allAssets[1]
        let hint = try #require(s.firstRollHint)
        #expect(hint.remaining == 1)
        s.followFirstRoll(old, .roll)
        #expect(!s.isBatchRunning && !s.isShowingExportSetup)
        s.followFirstRoll(hint, .roll)
        #expect(s.batchState.waiting == [s.allAssets[2].id])
        try await library.awaitSetup()
        #expect(s.exportDraftAssetCount == 3 && s.allAssets[0] == original && s.allAssets[1] == slide)
        s.exportRecipe.picture = .flatMaster
        #expect(s.exportDraftFileCount == 2)
        s.cancelExportSetup()
    }

    @Test func hiddenOfflineLockedAndUnrelatedPhotosNeverMakeAWholeRoll() async throws {
        let library = try await FirstLibrary()
        defer { library.close() }
        let s = library.store, hint = try await library.developFirst()
        s.selectAllVisible()
        #expect(s.firstRollHint == nil)
        await s.selectAsset(hint.photoID)
        s.searchText = "1.png"
        #expect(s.firstRollHint == nil)
        s.followFirstRoll(hint, .roll)
        #expect(s.searchText == "1.png" && !s.isBatchRunning && !s.isShowingExportSetup)
        s.searchText = ""
        s.libraryFilter.developmentState = .converted
        #expect(s.firstRollHint == nil)
        s.clearLibraryFilter()
        await s.selectSection(.recentImports)
        #expect(s.firstRollHint == nil)
        await s.selectRoll(hint.rollID)
        #expect(s.firstRollHint == hint)
        s.rolls[0].assets[1].isLocked = true
        #expect(s.firstRollHint == nil)
        s.rolls[0].assets[1].isLocked = nil
        s.rolls[0].assets[2].trashedAt = .now
        #expect(s.firstRollHint == nil)
        s.rolls[0].assets[2].trashedAt = nil
        try FileManager.default.removeItem(at: s.allAssets[2].url)
        s.refreshSourceAvailability()
        #expect(s.firstRollHint == nil)
        s.followFirstRoll(hint, .roll)
        #expect(!s.isBatchRunning && !s.isShowingExportSetup)
        await s.importURLs([try library.scans(1, "More")], into: hint.rollID)
        #expect(s.exportNotice == .convertAll)
        await s.selectAsset(hint.photoID)
        #expect(s.firstRollHint == nil)
        await s.importURLs([try library.scans(2, "Other")])
        s.followExportNotice()
        await s.batchTask?.value
        #expect(s.firstRollHint == nil && s.rolls[1].assets.allSatisfy(\.isConverted))
        #expect(s.rolls[0].assets.map(\.isConverted) == [true, false, false, false])
    }

    @Test func recheckAfterDevelopingBeforeOpeningAWholeRoll() async throws {
        let library = try await FirstLibrary()
        defer { library.close() }
        let s = library.store, hint = try await library.developFirst()
        await library.engine.refuse(["2.png"])
        s.followFirstRoll(hint, .roll)
        await s.batchTask?.value
        #expect(!s.isShowingExportSetup && s.exportJobs.isEmpty && s.exportNotice == .failures)
        await library.engine.refuse([])
        let retry = try #require(s.firstRollHint)
        #expect(retry.remaining == 1)
        s.followFirstRoll(retry, .roll)
        s.libraryFilter.developmentState = .converted
        await s.batchTask?.value
        #expect(s.libraryFilter.isActive && !s.isShowingExportSetup && s.exportJobs.isEmpty)
    }

    @Test func automaticConversionStillNeedsTwoExplicitExportActions() async throws {
        let library = try await FirstLibrary()
        defer { library.close() }
        let s = library.store
        s.convertsImports = true
        await s.importURLs([try library.scans(3)])
        await s.batchTask?.value
        let hint = try #require(s.firstRollHint)
        #expect(hint.total == 3 && hint.remaining == 0 && !s.isShowingExportSetup)
        s.followFirstRoll(hint, .roll)
        try await library.awaitSetup()
        #expect(s.exportDraftFileCount == 3 && s.exportJobs.isEmpty && s.convertsImports)
        s.cancelExportSetup()
    }
}
