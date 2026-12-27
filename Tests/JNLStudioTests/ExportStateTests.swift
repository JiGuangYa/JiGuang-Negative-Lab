import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
extension DarkroomLibrary {
    /// Exports these photos into `folder` and waits for the queue.
    func export(_ assets: [FilmAsset], to folder: String = "out") async throws {
        store.exportDraftAssets = assets
        store.exportDestinationFolder = root.appendingPathComponent(folder, isDirectory: true)
        store.enqueueExportDraft()
        try await finishExports()
    }

    func finishExports() async throws {
        for _ in 0..<2_000 where store.exportQueueTask != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.exportQueueTask == nil)
    }

    func photo(_ index: Int) -> FilmAsset { store.allAssets[index] }
    func state(_ index: Int) -> ExportState { store.exportState(of: photo(index)) }
}

@Suite(.serialized)
@MainActor
struct ExportStateTests {
    @Test func anExportIsRememberedAndEditsMakeItOld() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        #expect(library.state(0) == .never && store.changedSinceExport().isEmpty)
        #expect(!store.canPerform(.reexportChanged))
        try await library.export(store.filteredAssets)
        #expect(library.state(0) == .current && library.state(1) == .current)
        #expect(library.photo(0).lastExport?.url.lastPathComponent == "A-JNL.jpg")

        // What does not show in the picture does not count.
        store.setRating(4)
        store.setColorLabel(.red)
        store.toggleFavoriteForSelection()
        store.setSelectedRecord(.note, "雨")
        #expect(library.state(0) == .current)

        store.updateAdjustment(\.exposure, 0.5, actionName: "曝光")
        #expect(library.state(0) == .changed && library.state(1) == .current)
        #expect(store.canPerform(.reexportChanged) && store.changedSinceExport().map(\.filename) == ["A.png"])
        // Undone, the file is up to date again, and stays remembered.
        library.undo()
        #expect(library.state(0) == .current)
        store.perform(.redo)
        #expect(library.state(0) == .changed)

        // Set back by hand.
        store.updateAdjustment(\.exposure, 0.25, actionName: "曝光")
        #expect(library.state(0) == .current)
        var zero = library.photo(0), below = zero
        zero.adjustments.exposure = 0
        below.adjustments.exposure = -0.0
        func edits(_ asset: FilmAsset) -> String { ExportRecord(of: asset, hasColorLook: false, flatField: nil, rollBase: nil).edits }
        #expect(edits(zero) == edits(below) && edits(zero) != edits(library.photo(0)))

        // The record is stored and read again.
        store.updateAdjustment(\.contrast, 0.2, actionName: "对比度")
        let saved = try library.saved()
        #expect(saved[0].lastExport == library.photo(0).lastExport && saved[1].lastExport != nil)
        let reopened = try await DarkroomLibrary(root: library.root)
        defer { reopened.close() }
        #expect(reopened.state(0) == .changed && reopened.state(1) == .current)
    }

    @Test func undoingAnEditFromBeforeTheExportKeepsTheRecord() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        library.store.updateAdjustment(\.exposure, 0.5, actionName: "曝光")
        try await library.export([library.asset])
        #expect(library.state(0) == .current)
        library.undo()
        #expect(library.state(0) == .changed && library.photo(0).lastExport != nil)
        library.store.perform(.redo)
        #expect(library.state(0) == .current)
    }

    @Test func onlyFinishedFilesCount() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        // The snapshot counts, not what was edited while it waited.
        store.isExportQueuePausedForSave = true
        try await library.export([library.photo(0)])
        #expect(library.state(0) == .never)
        store.updateAdjustment(\.exposure, 1, actionName: "曝光")
        store.resumeExportQueue()
        try await library.finishExports()
        #expect(library.state(0) == .changed)

        try FileManager.default.removeItem(at: library.photo(1).url)
        try await library.export([library.photo(1)])
        #expect(store.exportJobs.last?.status == .failed && library.state(1) == .never)

        // An older job that is tried again does not replace a newer file.
        try await library.export([library.photo(0)], to: "new")
        let file = library.photo(0).lastExport?.url
        let first = try #require(store.exportJobs.first)
        store.recordExport(first)
        #expect(library.state(0) == .current && library.photo(0).lastExport?.url == file)
    }

    @Test func copiesAndSnapshotsStartWithoutAnExport() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        try await library.export([library.asset])
        #expect(library.asset.virtualCopy(index: 1, filename: "A (1)").lastExport == nil)
        #expect(ExportJob(asset: library.asset, destinationURL: library.root, recipe: .standardJPEG).asset.lastExport == nil)
        #expect(library.store.exportJobs.allSatisfy { $0.asset.lastExport == nil })
        // An untouched photo is stored as before.
        let text = String(decoding: try JSONEncoder().encode(FilmAsset(url: library.root)), as: UTF8.self)
        #expect(!text.contains("lastExport"))
    }

    @Test func aQueueFromBeforeIsReadOnce() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        try await library.export([library.asset])
        library.store.mutateAsset(library.asset.id) { $0.lastExport = nil }
        library.store.saveLibrary()
        #expect(try library.saved()[0].lastExport == nil)
        // The first store still holds the lock of its folder.
        let copy = library.root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        for name in ["library.json", "queue.json"] {
            try FileManager.default.copyItem(at: library.root.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        }
        let reopened = try await DarkroomLibrary(root: copy)
        defer { reopened.close() }
        #expect(reopened.state(0) == .current)
        #expect(reopened.photo(0).lastExport?.date == reopened.store.exportJobs.last?.finishedAt)
    }

    @Test func measurementsMayDriftButNotJump() {
        let gray = RGBValue(red: 0.5, green: 0.4, blue: 0.3)
        let base = ExportMeasurement(aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1), base: gray, maximum: gray)
        var near = base, far = base, framed = base
        near.base.red *= 1.01
        far.maximum.blue *= 1.2
        framed.aperture = NormalizedRect(x: 0.05, y: 0, width: 0.95, height: 1)
        func record(_ measured: ExportMeasurement?, source: String? = "1x1:9") -> ExportRecord {
            ExportRecord(date: .now, url: URL(fileURLWithPath: "/a"), edits: "e", measured: measured, source: source)
        }
        #expect(record(base).shows(record(near)) && record(base).shows(record(nil)) && record(nil).shows(record(far)))
        #expect(!record(base).shows(record(far)) && !record(base).shows(record(framed)))
        #expect(!record(base).shows(record(base, source: "1x1:8")) && record(base).shows(record(base, source: nil)))
        let edgeA = ExportRecord(date: .now, url: URL(fileURLWithPath: "/a"), edits: "e", filmEdgeSourceFingerprint: "a")
        let edgeB = ExportRecord(date: .now, url: URL(fileURLWithPath: "/a"), edits: "e", filmEdgeSourceFingerprint: "b")
        #expect(!edgeA.shows(edgeB) && edgeA.shows(ExportRecord(date: .now, url: URL(fileURLWithPath: "/a"), edits: "e", filmEdgeSourceFingerprint: "a")))
    }

    @Test func filterSearchAndAlbumsKnowTheState() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        try await library.export(Array(store.allAssets.prefix(2)))
        store.updateAdjustment(\.exposure, 0.5, actionName: "曝光")
        func names() -> [String] { store.filteredAssets.map(\.filename) }
        func found(_ query: String) -> [String] {
            store.searchText = query
            defer { store.searchText = "" }
            return names()
        }
        #expect(found("is:导出后改过") == ["A.png"] && found("is:changed") == ["A.png"])
        #expect(found("is:未导出") == ["C.png"] && found("is:unexported") == ["C.png"])
        #expect(found("is:已导出") == ["A.png", "B.png"] && found("-is:exported") == ["C.png"])
        #expect(found("is:导出后未改") == ["B.png"])

        store.libraryFilter.exportState = .never
        #expect(names() == ["C.png"] && store.libraryFilter.isActive && store.libraryFilter.activeCount == 1)
        store.libraryFilter.exportState = .changed
        #expect(names() == ["A.png"])
        store.newAlbum()
        let album = try #require(store.albumDraft?.album)
        #expect(album.rules.map(\.value) == ["outdated"] && store.photos(in: album).map(\.filename) == ["A.png"])
        store.clearLibraryFilter()
        #expect(names().count == 3 && !store.libraryFilter.isActive)
        // Rules of a newer version are kept, and match nothing.
        let unknown = SmartAlbum(rules: [.init(.state, .equals, "later")])
        #expect(store.photos(in: unknown).isEmpty)
    }

    @Test func exportingAgainTakesExactlyTheChangedPhotos() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        let roll = try #require(store.rolls.first)
        try await library.export(store.allAssets)
        await store.selectAsset(library.photo(1).id)
        store.updateAdjustment(\.exposure, 0.5, actionName: "曝光")
        // Everything on screen, whatever is selected.
        await store.selectAsset(library.photo(0).id)
        #expect(store.perform(.reexportChanged) && store.isShowingExportSetup)
        #expect(store.exportDraftAssets.map(\.filename) == ["B.png"])
        store.cancelExportSetup()
        #expect(store.perform(.reexportChanged, source: .roll(roll.id)) && store.exportDraftAssets.map(\.filename) == ["B.png"])
        store.cancelExportSetup()
        #expect(!store.canPerform(.reexportChanged, source: .photo(library.photo(0).id)))
        #expect(store.perform(.reexportChanged, source: .photo(library.photo(1).id)))
        #expect(store.exportDraftAssets.map(\.filename) == ["B.png"])
        store.cancelExportSetup()
        store.selectedAssetIDs = [library.photo(0).id, library.photo(2).id]
        #expect(!store.canPerform(.reexportChanged))

        store.revealLastExport(of: library.photo(0).id)
        #expect(library.platform.revealed?.lastPathComponent == "A-JNL.jpg")
        try FileManager.default.removeItem(at: library.root.appendingPathComponent("out/A-JNL.jpg"))
        store.revealLastExport(of: library.photo(0).id)
        #expect(library.platform.opened?.lastPathComponent == "out")
    }
}
