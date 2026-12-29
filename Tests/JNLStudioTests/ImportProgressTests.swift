import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct ImportProgressTests {
    /// Lets a slow disk stop at one file for as long as the test looks.
    @MainActor final class Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private var isOpen = false
        func wait() async { if !isOpen { await withCheckedContinuation { waiting = $0 } } }
        func open() { isOpen = true; waiting?.resume(); waiting = nil }
    }

    private func scans(_ count: Int, in library: DarkroomLibrary, folder name: String = "Scans") throws -> URL {
        let folder = library.root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 1...count { try Data("\(name) \(index)".utf8).write(to: folder.appendingPathComponent("\(index).png")) }
        return folder
    }

    private func wait(_ reason: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("timed out: \(reason)")
    }

    /// Runs an import that stops while it reads the file with this name.
    private func slowly(
        _ library: DarkroomLibrary, _ folder: URL, at name: String = "2.png", _ look: @escaping @MainActor () async throws -> Void
    ) async throws {
        let gate = Gate(), store = library.store
        store.importDelay = .milliseconds(1)
        try await TestEngine.$beforeMetadata.withValue({ url in
            if url.lastPathComponent == name { await gate.wait() }
        }) {
            let running = Task { await store.importURLs([folder]) }
            try await wait("progress") { store.importProgress?.filename == name }
            try await look()
            gate.open()
            await running.value
        }
    }

    @Test func progressCountsFilesAndEnds() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, folder = try scans(3, in: library)
        var seen: [ImportProgress?] = []
        store.onImportProgress = { seen.append($0) }
        try await slowly(library, folder) {
            #expect(store.importProgress == ImportProgress(completed: 1, total: 3, filename: "2.png"))
            #expect(store.rolls.count == 1 && store.isImporting && store.blocksUpdateRestart)
            #expect(library.platform.activity.last == true)
            #expect(store.canPerform(.cancelImport) && !store.canPerform(.importPhotos))
            #expect(!store.canPerform(.importRoll, source: .roll(store.rolls[0].id)))
            // The rest of the library stays at hand.
            #expect(store.canPerform(.reset) && store.canPerform(.rate(3)))
        }
        #expect(store.rolls.count == 2 && store.importProgress == nil && !store.isImporting)
        #expect(seen.count > 1 && seen.last == .some(nil) && !store.canPerform(.cancelImport))
        #expect(store.canPerform(.importPhotos) && library.platform.activity.last == false)
    }

    @Test func aFastImportShowsNoProgress() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        var seen = 0
        // Never reached, however busy the computer is. The end of the import cancels it.
        library.store.importDelay = .seconds(3_600)
        library.store.onImportProgress = { _ in seen += 1 }
        await library.store.importURLs([try scans(2, in: library)])
        #expect(seen == 0 && library.store.rolls.count == 2)
    }

    @Test func cancellingLeavesNoTrace() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, folder = try scans(3, in: library)
        let before = store.rolls, selected = store.selectedAssetID
        try await slowly(library, folder) {
            #expect(store.perform(.cancelImport))
            #expect(store.importProgress?.isCancelling == true && !store.canPerform(.cancelImport))
        }
        #expect(store.rolls == before && store.selectedAssetID == selected && !store.canPerform(.undo))
        #expect(store.statusNotice.parts.map(\.key) == ["studio.importCancelled"] && !store.isImporting)
        // The same folder can be imported right away.
        await store.importURLs([folder])
        #expect(store.rolls.count == 2 && store.rolls[1].assets.count == 3)
    }

    @Test func aSecondImportIsRefusedWithAReason() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, folder = try scans(2, in: library), other = try scans(1, in: library, folder: "Other")
        try await slowly(library, folder) {
            await store.importURLs([other])
            #expect(store.alert?.parts.first?.key == "studio.importBusy")
            store.alert = nil
            library.platform.urls = [other]
            store.importWithPanel()
            #expect(store.alert?.parts.first?.key == "studio.importBusy" && store.rolls.count == 1)
            store.alert = nil
            #expect(store.importProgress != nil)
        }
        #expect(store.rolls.map(\.name) == ["测试", "Scans"])
    }

    @Test func aBatchStartedMeanwhileFinishesFirst() async throws {
        let library = try await DarkroomLibrary(["A.png"], prepare: { $0[0].isConverted = false })
        defer { library.close() }
        let store = library.store, folder = try scans(2, in: library)
        try await slowly(library, folder) {
            store.startBatchConversion()
            #expect(store.isBatchRunning)
        }
        #expect(store.rolls.count == 2 && store.rolls[0].assets[0].isConverted && store.alert == nil)
        library.undo()
        #expect(store.rolls.count == 1 && store.rolls[0].assets[0].isConverted)
    }

    @Test func theNoticeConvertsTheImportedPhotosOnly() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"], prepare: { $0[1].isConverted = false })
        defer { library.close() }
        let store = library.store
        await store.importURLs([try scans(3, in: library)])
        #expect(store.exportNotice == .convertRoll)
        // The button means the import, wherever the selection is by now.
        await store.selectRoll(store.rolls[0].id)
        #expect(store.exportNotice != nil || store.statusNotice.parts.first?.key != "studio.import")
        store.statusNotice = StudioMessage("studio.import", "已导入 %@ 张", 3)
        store.followExportNotice()
        #expect(store.batchState.total == 3)
        try await wait("batch") { !store.isBatchRunning }
        #expect(store.rolls[1].assets.allSatisfy(\.isConverted) && !store.rolls[0].assets[1].isConverted)
        store.statusNotice = StudioMessage("studio.import", "已导入 %@ 张", 3)
        #expect(store.exportNotice == nil)
        library.undo()
        #expect(store.rolls.count == 2 && !store.rolls[1].assets.contains(where: \.isConverted))
    }

    @Test func severalRollsAndSlides() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let a = try scans(1, in: library, folder: "a"), b = try scans(1, in: library, folder: "b")
        library.platform.answers = [""]
        await store.importURLs([a, b])
        #expect(store.rolls.count == 3 && store.exportNotice == .convertAll)
        store.rolls[0].isSlide = true
        await store.importURLs([try scans(1, in: library, folder: "c")], into: store.rolls[0].id)
        #expect(store.rolls[0].assets.last?.isSlide == true && store.exportNotice == nil)
    }

    @Test func automaticConversionIsOffAndAStepOfItsOwn() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        #expect(!store.convertsImports)
        await store.importURLs([try scans(2, in: library)])
        #expect(!store.isBatchRunning && !store.rolls[1].assets.contains(where: \.isConverted))
        store.convertsImports = true
        await store.importURLs([try scans(2, in: library, folder: "Next")])
        #expect(store.isBatchRunning && store.exportNotice == nil)
        try await wait("batch") { !store.isBatchRunning }
        #expect(store.rolls[2].assets.allSatisfy(\.isConverted) && !store.rolls[1].assets.contains(where: \.isConverted))
        library.undo()
        #expect(store.rolls.count == 3 && !store.rolls[2].assets.contains(where: \.isConverted))
        library.undo()
        #expect(store.rolls.count == 2)
    }

    @Test func theMaskIsExplainedOnTheFirstRollOnly() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"], prepare: { for index in $0.indices { $0[index].isConverted = false } })
        defer { library.close() }
        let store = library.store
        #expect(store.showsMaskHint)
        store.rolls[0].filmStock = "Kodak Tri-X 400"
        #expect(store.showsMaskHint == (store.filmFamily(named: "Kodak Tri-X 400") != .blackAndWhiteNegative))
        store.rolls[0].filmStock = ""
        store.perform(.convert)
        #expect(!store.showsMaskHint)
        try await library.settle()
        // The next negative is no surprise any more.
        await store.selectAsset(store.rolls[0].assets[1].id)
        #expect(!store.showsMaskHint)

        let two = try await DarkroomLibrary(["A.png"], prepare: { $0[0].isConverted = false })
        defer { two.close() }
        await two.store.importURLs([try scans(1, in: two)])
        #expect(!two.store.showsMaskHint)
    }
}
