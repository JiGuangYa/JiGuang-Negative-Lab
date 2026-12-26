import Foundation
import JNLCore
import Testing
@testable import JNLStudio

struct LibraryArchiveTests {
    private func storage(_ root: URL) -> LibraryStorageLocations {
        LibraryStorageLocations(environment: ["JNL_LIBRARY_PATH": root.appendingPathComponent("library.json").path])
    }

    @Test func fullDiskMissingFolderAndCorruptionDoNotPublish() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try LibraryArchive(snapshot: .init(rolls: [.init(name: "Saved")]), owner: UUID())
        let missing = root.appendingPathComponent("Disconnected")
        #expect(throws: (any Error).self) { try archive.save(in: missing) }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
        #expect(throws: (any Error).self) {
            try archive.save(in: root, beforeVerify: { _ in throw CocoaError(.fileWriteOutOfSpace) })
        }
        #expect(throws: (any Error).self) {
            try archive.save(in: root, beforeVerify: { try Data([1]).write(to: $0) })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        let good = try archive.save(in: root)
        try Data([1]).write(to: good.appendingPathComponent("color-looks.json"))
        #expect(throws: (any Error).self) { try LibraryArchive(reading: good) }
        #expect(!FileManager.default.fileExists(atPath: storage(root).pendingArchive.path))
    }

    @Test func rotationSkipsForeignFoldersAndAdditionalFiles() throws {
        let root = try temporaryFolder(), owner = UUID()
        defer { try? FileManager.default.removeItem(at: root) }
        func save(_ owner: UUID, days: Double) throws -> URL {
            try LibraryArchive(snapshot: .init(rolls: []), owner: owner, date: .now.addingTimeInterval(-days * 86400)).save(in: root)
        }
        let other = try save(UUID(), days: 430)
        let old = try save(owner, days: 420)
        let extra = try save(owner, days: 419).appendingPathComponent("photo.png")
        try Data([1]).write(to: extra)
        for day in [2, 1, 0] { _ = try save(owner, days: Double(day)) }
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(try Data(contentsOf: extra) == Data([1]))
        #expect(try LibraryArchive(reading: other).marker.owner != owner)
    }

    @Test func interruptedInstallPreservesPreviousLibraryAndResumes() throws {
        let root = try temporaryFolder(), disk = try temporaryFolder()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: disk)
        }
        let local = storage(root)
        let before = [FilmRoll(name: "Original"), FilmRoll(name: String(repeating: "a", count: 2000))]
        let base = try JSONEncoder().encode(before)
        try base.write(to: local.library)
        var journal = LibraryJournal(library: local.library)
        journal.start(after: base, rolls: before)
        var edited = before
        edited[0].name = "Journal"
        let appended = journal.append(from: before, to: edited)
        #expect(appended)
        journal.stop()

        let asset = FilmAsset(url: disk.appendingPathComponent("scan.tif"))
        let job = ExportJob(asset: asset, destinationURL: root.appendingPathComponent("out.jpg"), recipe: .standardJPEG)
        let cube = try CubeLUT(title: "A", size: 2, values: Array(repeating: RGBValue(red: 0.5, green: 0.4, blue: 0.2), count: 8))
        let look = ColorLook(name: "Warm", sourceFilename: "warm.cube", cube: cube)
        let preset = DevelopmentPreset(name: "Film", adjustments: FilmAdjustments(exposure: 1.5, colorLookID: look.id))
        let rig = ScanRig(name: "Stand", roll: FilmRoll(name: "Saved"), photo: asset, preset: preset)
        let rigs = ScanRigCatalog(items: [rig], defaultID: rig.id)
        let snapshot = ArchiveSnapshot(rolls: [FilmRoll(name: "Saved", assets: [asset])], presets: [preset],
            templates: [FilmStripTemplateCatalog.builtIn[0]], looks: [look], albums: [SmartAlbum(name: "Favorites", rules: [.init(.rating)])],
            rigs: rigs, queue: .init(jobs: [job]))
        let url = try LibraryArchive(snapshot: snapshot, owner: UUID()).save(in: disk)
        let archive = try LibraryArchive(reading: url)
        try archive.stage(at: local, allowed: { true })
        let pending = try LibraryArchive(reading: local.pendingArchive)
        let prior = HistoryBackup(library: local.library).folder.appendingPathComponent("Before-\(pending.marker.id.uuidString)")
        #expect(throws: (any Error).self) {
            try LibraryArchive.install(at: local, allowed: { true }) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(try Data(contentsOf: local.library) == base)
        let preserved = try LibraryArchive(reading: prior)
        #expect(try JSONDecoder().decode([FilmRoll].self, from: #require(preserved.files["library.json"])) == edited)
        try LibraryArchive.install(at: local, allowed: { true })
        #expect(!FileManager.default.fileExists(atPath: local.pendingArchive.path))
        #expect(!FileManager.default.fileExists(atPath: journal.url.path))
        for (name, file) in local.archiveFiles where name != "export-queue.json" {
            #expect(try Data(contentsOf: file) == archive.files[name])
        }
        let stands = try JSONDecoder().decode(ScanRigCatalog.self, from: Data(contentsOf: local.scanRigs))
        #expect(stands.current == rig)
        let restored = try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: local.exportQueue))
        #expect(restored.jobs.first?.status == .cancelled && restored.jobs.first?.canRetry == true)
        #expect(try LibraryArchive(reading: prior).files == preserved.files)
        try archive.stage(at: local, allowed: { true })
        #expect(try LibraryArchive(reading: local.pendingArchive).marker.id != pending.marker.id)
        try LibraryArchive.discardPending(at: local)
    }

    @MainActor @Test func dailyBackupUsesLiveEditsAndWaitsForItsOwnDisk() async throws {
        let library = try await DarkroomLibrary()
        let disk = try temporaryFolder(), missing = disk.appendingPathExtension("missing")
        defer {
            library.close()
            try? FileManager.default.removeItem(at: disk)
            try? FileManager.default.removeItem(at: missing)
        }
        let store = library.store
        store.rolls[0].name = "Not yet flushed"
        let pauseData = try JSONSerialization.data(withJSONObject: [
            "root": disk.absoluteString, "reason": ExportPause.Reason.folder.rawValue
        ])
        store.exportPause = try JSONDecoder().decode(ExportPause.self, from: pauseData)
        store.previousExport = PreviousExport(recipe: .standardJPEG, folder: disk, policy: .rename)
        library.platform.urls = [disk]
        store.chooseBackupFolder()
        await store.archiveTask?.value
        let date = try #require(store.archive.last)
        let saved = try #require(FileManager.default.contentsOfDirectory(at: disk, includingPropertiesForKeys: nil)
            .first(where: { $0.lastPathComponent.hasPrefix("JNL ") }))
        let copy = try LibraryArchive(reading: saved)
        #expect(try JSONDecoder().decode([FilmRoll].self, from: #require(copy.files["library.json"])) == store.rolls)
        let archivedQueue = try JSONDecoder().decode(ExportQueueDocument.self, from: #require(copy.files["export-queue.json"]))
        #expect(archivedQueue.pause == store.exportPause && archivedQueue.previous == store.previousExport)
        store.backupIfDue(now: date)
        #expect(store.archiveTask == nil)
        try FileManager.default.moveItem(at: disk, to: missing)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: false)
        store.backupIfDue(now: date.addingTimeInterval(6 * 86400))
        await store.archiveTask?.value
        #expect(!store.archive.overdue)
        store.backupIfDue(now: date.addingTimeInterval(7 * 86400))
        await store.archiveTask?.value
        #expect(store.archive.overdue && store.archive.last == date)
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.path).isEmpty)
        try FileManager.default.removeItem(at: disk)
        try FileManager.default.moveItem(at: missing, to: disk)
        store.backupIfDue(now: date.addingTimeInterval(8 * 86400))
        await store.archiveTask?.value
        #expect(!store.archive.overdue && store.archive.last != date)
        library.platform.urls = [saved]
        library.platform.answers = [""]
        store.chooseRestoreArchive()
        await store.archiveTask?.value
        #expect(store.archive.pending)
        store.cancelArchive()
        await store.archiveTask?.value
        #expect(!store.archive.pending)
        store.stopDailyBackup()
        #expect(store.archive.folder == nil)
    }
}
