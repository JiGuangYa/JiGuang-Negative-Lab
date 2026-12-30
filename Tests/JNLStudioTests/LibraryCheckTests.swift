import Foundation
import JNLCore
import Synchronization
import Testing
@testable import JNLStudio

@MainActor struct LibraryCheckTests {
    @Test func firstObservationAndMatchingMetadataAreNotProof() async throws {
        let library = try await DarkroomLibrary { assets in
            var bytes = Data(repeating: 4, count: 524_319)
            bytes[300_007] = 19
            try! bytes.write(to: assets[0].url)
            try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                                   ofItemAtPath: assets[0].url.path)
            assets[0].originalFileInfo = OriginalFileInfo(url: assets[0].url, metadata: ImageMetadata(pixelWidth: 8, pixelHeight: 9))
        }
        defer { library.close() }
        let store = library.store
        let before = try library.saved()
        let url = library.asset.url
        let date = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        let report = try #require(store.libraryCheck)
        #expect(report.items.first?.kind == .unknown)
        #expect(report.items.first?.change == .baseline)
        #expect(try library.saved() == before)
        store.applyLibraryCheck(report.id, change: .baseline)
        await store.libraryCheckTask?.value
        #expect(library.asset.sourceSHA256 != nil)
        let bytes = try Data(contentsOf: url)
        var digest = SHA256Digest()
        digest.update(bytes)
        #expect(library.asset.sourceSHA256 == digest.hex())
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.items.first?.kind == .verified)
        try Data(bytes.reversed()).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        store.startLibraryCheck(rollID: nil, checksums: false)
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.items.first?.kind == .unknown)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.items.first?.kind == .different)
        #expect(store.libraryCheck?.items.first?.change == nil)
    }

    @Test func onlyVerifiedDatesCanBeRefreshed() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { assets in
            for index in assets.indices {
                // Converted fixtures may receive thumbnail measurements while
                // the date check runs. Use untouched imports for this test.
                assets[index].isConverted = false
                let url = assets[index].url
                assets[index].originalFileInfo = OriginalFileInfo(url: url, metadata: ImageMetadata(pixelWidth: 8, pixelHeight: 9))
                if index != 1 {
                    var sha = SHA256Digest()
                    sha.update(try! Data(contentsOf: url))
                    assets[index].sourceSHA256 = sha.hex()
                }
            }
            assets[2].isLocked = true
        }
        defer { library.close() }
        let store = library.store
        let old = try library.saved()
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        for asset in old { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: asset.url.path) }
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        let result = try #require(store.libraryCheck)
        try #require(result.phase == .ready && !result.blocked)
        #expect(result.items.count { $0.kind == .metadata } == 3)
        #expect(result.items.count { $0.change == .refresh } == 1)
        #expect(result.items.allSatisfy { $0.change != .baseline })
        store.applyLibraryCheck(result.id, change: .refresh)
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.phase == .saved)
        var expected = old
        expected[0].originalFileInfo = old[0].originalFileInfo?.withVerifiedDate(date)
        #expect(try library.saved() == expected)
        library.undo()
        #expect(try library.saved() == old)
    }

    @Test func readOnlyStoreStillChecksAndNeverRepairs() async throws {
        let library = try await DarkroomLibrary { $0[0].filename = "" }
        defer { library.close() }
        _ = try library.saved()
        let other = try await DarkroomLibrary(root: library.root)
        defer { other.platform.defaults.removePersistentDomain(forName: other.platform.suite) }
        let store = other.store
        try #require(store.isLibraryWriteProtected)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        let report = try #require(store.libraryCheck)
        #expect(report.blocked && report.items.contains { $0.kind == .blank })
        #expect(!store.applyLibraryCheck(report.id, change: .filename))
        #expect(try library.saved().first?.filename == "")
    }

    #if !os(Windows)
    @Test func unwritableCatalogAndLinkedBackupsAreRefused() async throws {
        let library = try await DarkroomLibrary { $0[0].filename = "" }
        let other = try temporaryFolder()
        defer {
            library.close()
            try? FileManager.default.removeItem(at: other)
        }
        let store = library.store, file = store.storage.library, manager = FileManager.default
        let old = try library.saved()
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        store.applyLibraryCheck(try #require(store.libraryCheck?.id), change: .filename)
        await store.libraryCheckTask?.value
        #expect(try library.saved() == old)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let folder = HistoryBackup(library: file).folder
        try manager.moveItem(at: folder, to: library.root.appendingPathComponent("Saved"))
        try manager.createSymbolicLink(at: folder, withDestinationURL: other)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        store.applyLibraryCheck(try #require(store.libraryCheck?.id), change: .filename)
        await store.libraryCheckTask?.value
        #expect(try library.saved() == old)
        #expect(try manager.contentsOfDirectory(atPath: other.path).isEmpty)
    }
    #endif

    @Test func damagedNameRepairRequiresBackupAndOneUndo() async throws {
        let library = try await DarkroomLibrary { $0[0].filename = "" }
        defer { library.close() }
        let store = library.store
        let before = try library.saved()
        let source = try Data(contentsOf: library.asset.url)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        let report = try #require(store.libraryCheck)
        #expect(report.items.contains { $0.change == .filename })
        #expect(library.asset.filename.isEmpty)
        store.applyLibraryCheck(report.id, change: .filename)
        await store.libraryCheckTask?.value
        let backup = try #require(store.libraryCheck?.backup)
        let archive = try LibraryArchive(reading: URL(fileURLWithPath: backup))
        #expect(try JSONDecoder().decode([FilmRoll].self, from: #require(archive.files["library.json"])).flatMap(\.assets) == before)
        #expect(try library.saved().first?.filename == "A.png")
        #expect(try Data(contentsOf: library.asset.url) == source)
        library.undo()
        #expect(try library.saved() == before)
    }
}

extension LibraryCheckTests {
    @Test func legacyCatalogAndUnrecognizedDataStayIntact() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        _ = try library.saved()
        let url = store.storage.library
        let old = try Data(contentsOf: url)
        #expect(!String(decoding: old, as: UTF8.self).contains("sourceSHA256"))
        #expect(library.asset.originalFileInfo == nil)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.items.first?.kind == .unknown)
        #expect(try Data(contentsOf: url) == old)
        var unknown = try #require(JSONSerialization.jsonObject(with: old) as? [[String: Any]])
        unknown[0]["futureField"] = ["important": 23]
        let future = try JSONSerialization.data(withJSONObject: unknown)
        try future.write(to: url)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        let report = try #require(store.libraryCheck)
        #expect(report.blocked && report.items.contains { $0.kind == .unreadable })
        #expect(!store.applyLibraryCheck(report.id, change: .baseline))
        #expect(try Data(contentsOf: url) == future)
        try old.write(to: url)
        let journal = LibraryJournal.location(for: url)
        try Data([45]).write(to: journal)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.items.contains { $0.kind == .unreadable && $0.path == journal.path } == true)
        #expect(try Data(contentsOf: journal) == Data([45]))
        #expect(try Data(contentsOf: url) == old)
    }

    @Test func cancelledCheckIsRetryable() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let old = try library.saved()
        store.startLibraryCheck(rollID: nil, checksums: true)
        let id = store.libraryCheck?.id
        store.cancelLibraryCheck()
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.phase == .cancelled && store.libraryCheckPlan == nil)
        store.startLibraryCheck(rollID: nil, checksums: false)
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.phase == .ready && store.libraryCheck?.id != id)
        #expect(try library.saved() == old)
    }

    @Test func trashCopiesMultipleRollsAndCandidates() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png", "Gone.png", "Thin.png"]) {
            for index in $0.indices { $0[index].filmAnalysis = .fallback; $0[index].isConverted = false }
        }
        defer { library.close() }
        let store = library.store, root = library.root, fm = FileManager.default
        var roll = store.rolls[0]
        roll.assets[1].trashedAt = .now
        let other = FilmRoll(name: "Other", assets: [roll.assets.remove(at: 2)])
        var removed = FilmRoll(name: "Trash", assets: [roll.assets.remove(at: 2)])
        removed.removedAt = .now
        roll.assets.append(roll.assets[0].virtualCopy(index: 1, filename: "Version"))
        roll.assets.append(FilmAsset(url: root.appendingPathComponent("offline/scan.png")))
        try fm.removeItem(at: root.appendingPathComponent("Gone.png"))
        try Data().write(to: root.appendingPathComponent("Thin.png"))
        for name in ["New/Roll.tif", "Cache/cache.png", ".jnl-export-xyz.png", "tmp/hold.bmp",
                     "Exports/print.png", "scan.part.png", ".jnl-import-test.tif", "readme.txt"] {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: url)
        }
        #if !os(Windows)
        try fm.createSymbolicLink(at: root.appendingPathComponent("New/loop"), withDestinationURL: root)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link.png"), withDestinationURL: roll.assets[0].url)
        try fm.linkItem(at: roll.assets[0].url, to: root.appendingPathComponent("hardlink.png"))
        #endif
        store.rolls = [roll, other, removed]
        store.saveLibrary()
        try await library.settle()
        let before = try library.saved()
        let disk = try Data(contentsOf: store.storage.library)
        store.startLibraryCheck(rollID: roll.id, checksums: true)
        await store.libraryCheckTask?.value
        let report = try #require(store.libraryCheck)
        #expect(report.phase == .ready)
        #expect(!report.blocked)
        #expect(report.items.filter { $0.kind == .candidate }.map(\.path) == [root.appendingPathComponent("New/Roll.tif").path])
        #expect(report.items.filter { $0.kind == .missing }.count == 1)
        #expect(report.items.filter { $0.kind == .unavailable }.count == 1)
        #expect(report.items.filter { $0.kind == .empty }.count == 1)
        #expect(report.items.filter { $0.kind == .unknown }.count == 3)
        #expect(try Data(contentsOf: store.storage.library) == disk)
        #expect(store.allAssets == before)
    }

    @Test func brokenReferencesDuplicatedIDsAndUnreadableDocumentsBlockWrites() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) {
            for index in $0.indices { $0[index].filmAnalysis = .fallback; $0[index].isConverted = false }
        }
        defer { library.close() }
        let store = library.store
        _ = try library.saved()
        try await library.settle()
        let before = try Data(contentsOf: store.storage.library)
        var bad = store.rolls[0]
        bad.assets[1].copyOf = UUID()
        var plan = LibraryCheckPlan(rolls: [bad, bad], storage: store.storage, generation: 0,
            checksums: true, rollID: nil, exports: [], exportFolder: nil, report: .init(id: UUID(), phase: .checking))
        try plan.scan { _, _ in }
        #expect(plan.report.items.contains { $0.kind == .duplicate })
        #expect(plan.report.items.contains { $0.kind == .broken })
        #expect(plan.report.blocked)
        try Data([42]).write(to: store.storage.developmentPresets)
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        let report = try #require(store.libraryCheck)
        #expect(report.items.contains { $0.kind == .unreadable && $0.path == store.storage.developmentPresets.path })
        #expect(!store.applyLibraryCheck(report.id, change: .baseline))
        #expect(try Data(contentsOf: store.storage.library) == before)
    }

    @Test(arguments: ["edit", "source", "catalog", "backup", "interrupt", "lock", "request", "cancel"])
    func staleAndInterruptedOperationsPublishNothing(_ mode: String) async throws {
        let library = try await DarkroomLibrary { $0[0].filename = "" }
        defer { library.close() }
        let store = library.store
        let before = try library.saved()
        let file = store.storage.library, original = library.asset.url
        let bytes = try Data(contentsOf: file)
        let position = store.editPosition
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        let report = try #require(store.libraryCheck)
        try #require(report.phase == .ready && !report.blocked)
        switch mode {
        case "edit": store.rolls[0].assets[0].rating = 5
        case "source": try Data([99]).write(to: original, options: .atomic)
        case "catalog": try bytes.write(to: file, options: .atomic)
        case "backup":
            store.afterCheckBackup = { url in
                try Data([42]).write(to: url.appendingPathComponent("library.json"))
            }
        case "interrupt": store.afterCheckBackup = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        case "lock": try FileManager.default.removeItem(at: file.appendingPathExtension("lock"))
        case "request": try Data([1]).write(to: store.storage.importRequest)
        default: break
        }
        store.applyLibraryCheck(report.id, change: .filename)
        if mode == "cancel" { store.cancelLibraryCheck() }
        await store.libraryCheckTask?.value
        #expect(store.libraryCheck?.phase != .saved)
        #expect(store.editPosition == position)
        #expect(library.asset.filename.isEmpty)
        #expect(try Data(contentsOf: file) == bytes)
        if mode == "edit" { #expect(library.asset.rating == 5) }
        else { #expect(store.allAssets == before) }
    }

    @Test func repairArchiveRestoresAfterReopening() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Photo.png")
        try Data([1, 2, 3]).write(to: source)
        let file = root.appendingPathComponent("library.json")
        let original = [FilmRoll(name: "Old", assets: [FilmAsset(url: source, filename: "", rating: 3)])]
        try JSONEncoder().encode(original).write(to: file)
        let prior = try await repairAndClose(root)
        let deadline = ContinuousClock.now + .seconds(20)
        while !prior(), ContinuousClock.now < deadline { await Task.yield() }
        try #require(prior())
        let reopened = try await DarkroomLibrary(root: root)
        defer { reopened.close() }
        #expect(reopened.asset.filename.isEmpty && reopened.asset.rating == 3)
        #expect(!FileManager.default.fileExists(atPath: reopened.store.storage.pendingArchive.path))
        #expect(try Data(contentsOf: source) == Data([1, 2, 3]))
        let recovery = try FileManager.default.contentsOfDirectory(at: HistoryBackup(library: file).folder,
            includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("Before-") && !$0.lastPathComponent.hasPrefix("Before-check-") }
        let saved = try LibraryArchive(reading: #require(recovery))
        #expect(try JSONDecoder().decode([FilmRoll].self, from: #require(saved.files["library.json"]))[0].assets[0].filename == "Photo.png")
    }

    private func repairAndClose(_ root: URL) async throws -> @MainActor () -> Bool {
        let library = try await DarkroomLibrary(root: root)
        let store = library.store
        _ = try library.saved()
        store.startLibraryCheck(rollID: nil, checksums: true)
        await store.libraryCheckTask?.value
        let report = try #require(store.libraryCheck)
        store.applyLibraryCheck(report.id, change: .filename)
        await store.libraryCheckTask?.value
        #expect(try library.saved().first?.filename == "Photo.png")
        let backup = try #require(store.libraryCheck?.backup)
        library.platform.urls = [URL(fileURLWithPath: backup)]
        library.platform.answers = [""]
        store.chooseRestoreArchive()
        await store.archiveTask?.value
        #expect(store.archive.pending)
        library.platform.defaults.removePersistentDomain(forName: library.platform.suite)
        return { [weak writer = store.libraryWriter] in writer == nil }
    }
}

extension LibraryCheckTests {
    private func snapshotFiles(_ storage: LibraryStorageLocations) throws -> [String: Data] {
        var result = [String: Data]()
        for (_, url) in storage.archiveFiles where FileManager.default.fileExists(atPath: url.path) {
            result[url.lastPathComponent] = try Data(contentsOf: url)
        }
        return result
    }

    private func preparedLibrary() async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(["One.png", "Two.png", "Three.png"]) { assets in
            for i in assets.indices {
                assets[i].filename = ""
                assets[i].isConverted = false
            }
        }
        let store = library.store
        let preset = DevelopmentPreset(name: "Keep", adjustments: FilmAdjustments(exposure: 0.75))
        #expect(store.saveDevelopmentPresets([preset]))
        store.newAlbum(rules: [.init(.filename, .contains, "png")])
        #expect(await store.saveAlbumDraft(name: "KeepAlbum"))
        #expect(store.flushPendingSave())
        return library
    }

    @Test func repairInterruptedAtEveryStepLeavesOnlyOldOrNewState() async throws {
        let fm = FileManager.default
        let library = try await preparedLibrary()
        defer { library.close() }
        let store = library.store, storage = store.storage
        let oldFiles = try snapshotFiles(storage)
        let oldRolls = try library.saved()
        let originals = try oldRolls.map { try Data(contentsOf: $0.url) }
        func expectOldState() throws {
            #expect(try snapshotFiles(storage) == oldFiles)
            #expect(try oldRolls.map { try Data(contentsOf: $0.url) } == originals)
        }
        func scanPlan() throws -> LibraryCheckPlan {
            var plan = LibraryCheckPlan(rolls: store.rolls, storage: storage, generation: store.checkGeneration,
                checksums: true, rollID: nil, exports: [], exportFolder: nil, report: .init(id: UUID(), phase: .checking))
            try plan.scan { _, _ in }
            try #require(!plan.report.blocked && plan.actions.count == 3)
            return plan
        }

        // Step 1: backup folder blocked by an existing regular file.
        let backups = HistoryBackup(library: storage.library).folder
        let savedBackups = library.root.appendingPathComponent("SavedBackups")
        if fm.fileExists(atPath: backups.path) { try fm.moveItem(at: backups, to: savedBackups) }
        try Data([9]).write(to: backups)
        #expect(throws: (any Error).self) {
            _ = try scanPlan().prepare(change: .filename, writer: store.libraryWriter, afterBackup: nil) { _, _ in }
        }
        try expectOldState()
        try fm.removeItem(at: backups)
        if fm.fileExists(atPath: savedBackups.path) { try fm.moveItem(at: savedBackups, to: backups) }

        // Step 2: failure/torn write during every file write inside LibraryArchive.save.
        let archive = LibraryArchive(files: try ArchiveSnapshot(rolls: store.rolls).files(), owner: UUID(), date: .now)
        for failAt in 1...archive.files.count {
            let staging = try temporaryFolder()
            defer { try? fm.removeItem(at: staging) }
            var count = 0
            #expect(throws: (any Error).self) {
                try archive.save(in: staging, as: staging.appendingPathComponent("Before-check-\(failAt)"),
                                 beforeVerify: { url in
                    count += 1
                    if count == failAt {
                        if failAt.isMultiple(of: 2) { try Data([0]).write(to: url) }
                        else { throw CocoaError(.fileWriteOutOfSpace) }
                    }
                })
            }
            #expect(try fm.contentsOfDirectory(atPath: staging.path).isEmpty)
        }
        try expectOldState()

        // Step 3: interrupted right after backup publication, before re-hashing originals.
        let publishedBackup = Mutex<URL?>(nil)
        #expect(throws: (any Error).self) {
            _ = try scanPlan().prepare(change: .filename, writer: store.libraryWriter, afterBackup: { url in
                publishedBackup.withLock { $0 = url }
                throw CocoaError(.fileWriteOutOfSpace)
            }) { _, _ in }
        }
        try expectOldState()
        let verifiedBackup = try LibraryArchive(reading: #require(publishedBackup.withLock { $0 }))
        #expect(verifiedBackup.files["library.json"] == oldFiles["library.json"])

        // Step 4: interrupted mid-way through re-hashing multiple photos (photo 2 modified).
        let second = oldRolls[1].url
        let secondBytes = originals[1]
        #expect(throws: LibraryCheckPlan.Failure.self) {
            _ = try scanPlan().prepare(change: .filename, writer: store.libraryWriter, afterBackup: { _ in
                try Data([7, 7, 7]).write(to: second, options: .atomic)
            }) { _, _ in }
        }
        try secondBytes.write(to: second, options: .atomic)
        try expectOldState()

        // Step 5: prepared (backup + staged .part exist), then interrupted/corrupted before publishCheck.
        for mode in ["discard", "corruptStage", "corruptBackupLibrary", "corruptBackupSide", "modifyLiveSide", "modifySource"] {
            let prepared = try scanPlan().prepare(change: .filename, writer: store.libraryWriter, afterBackup: nil) { _, _ in }
            defer { prepared.discardStage() }
            try #require(fm.fileExists(atPath: prepared.stage.path))
            switch mode {
            case "discard":
                prepared.discardStage()
                #expect(!fm.fileExists(atPath: prepared.stage.path))
            case "corruptStage":
                try Data([1, 2]).write(to: prepared.stage)
                #expect(throws: LibraryCheckPlan.Failure.self) {
                    try store.libraryWriter.publishCheck(prepared, generation: store.librarySaveGeneration + 1)
                }
            case "corruptBackupLibrary":
                try Data([1, 2]).write(to: prepared.backup.appendingPathComponent("library.json"))
                #expect(throws: LibraryCheckPlan.Failure.self) {
                    try store.libraryWriter.publishCheck(prepared, generation: store.librarySaveGeneration + 1)
                }
            case "corruptBackupSide":
                try Data([1, 2]).write(to: prepared.backup.appendingPathComponent("presets.json"))
                #expect(throws: LibraryCheckPlan.Failure.self) {
                    try store.libraryWriter.publishCheck(prepared, generation: store.librarySaveGeneration + 1)
                }
            case "modifyLiveSide":
                let priorPresets = try Data(contentsOf: storage.developmentPresets)
                defer { try? priorPresets.write(to: storage.developmentPresets, options: .atomic) }
                try priorPresets.write(to: storage.developmentPresets, options: .atomic)
                #expect(throws: LibraryCheckPlan.Failure.self) {
                    try store.libraryWriter.publishCheck(prepared, generation: store.librarySaveGeneration + 1)
                }
            case "modifySource":
                defer { try? secondBytes.write(to: second, options: .atomic) }
                try Data([5, 5]).write(to: second, options: .atomic)
                #expect(throws: LibraryCheckPlan.Failure.self) {
                    try store.libraryWriter.publishCheck(prepared, generation: store.librarySaveGeneration + 1)
                }
            default: break
            }
            if mode != "modifyLiveSide" && mode != "modifySource" { try expectOldState() }
        }
        try expectOldState()

        // Step 6: crash immediately after publishCheck, before in-memory rolls/undo update.
        let root = try temporaryFolder()
        defer { try? fm.removeItem(at: root) }
        for (name, data) in oldFiles {
            try data.write(to: root.appendingPathComponent(name))
        }
        let crashBackup: URL
        let closed: @MainActor () -> Bool
        do {
            let live = try await DarkroomLibrary(root: root)
            var scanned = LibraryCheckPlan(rolls: live.store.rolls, storage: live.store.storage,
                generation: live.store.checkGeneration, checksums: true, rollID: nil, exports: [], exportFolder: nil,
                report: .init(id: UUID(), phase: .checking))
            try scanned.scan { _, _ in }
            let prepared = try scanned.prepare(change: .filename, writer: live.store.libraryWriter, afterBackup: nil) { _, _ in }
            try live.store.libraryWriter.publishCheck(prepared, generation: live.store.librarySaveGeneration + 1)
            crashBackup = prepared.backup
            #expect(!fm.fileExists(atPath: prepared.stage.path))
            live.platform.defaults.removePersistentDomain(forName: live.platform.suite)
            closed = { [weak writer = live.store.libraryWriter] in writer == nil }
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while !closed(), ContinuousClock.now < deadline { await Task.yield() }
        try #require(closed())
        let reopened = try await DarkroomLibrary(root: root)
        defer { reopened.close() }
        #expect(reopened.store.allAssets.map(\.filename) == ["One.png", "Two.png", "Three.png"])
        #expect(reopened.store.customDevelopmentPresets.map(\.name) == ["Keep"])
        #expect(reopened.store.smartAlbums.map(\.name) == ["KeepAlbum"])
        let savedOld = try LibraryArchive(reading: crashBackup)
        #expect(savedOld.files["library.json"] == oldFiles["library.json"])
    }

    @Test func damagedBackupNeverOverwritesGoodLibrary() async throws {
        let fm = FileManager.default
        let library = try await preparedLibrary()
        defer { library.close() }
        let store = library.store, storage = store.storage
        let goodFiles = try snapshotFiles(storage)
        func expectIntact() throws {
            #expect(try snapshotFiles(storage) == goodFiles)
            #expect(store.allAssets.allSatisfy { $0.filename.isEmpty })
        }

        // Path A: check-up repair refuses every form of backup corruption.
        var modes = ["flipLibrary", "truncateLibrary", "flipPreset", "deleteAlbum", "forgedMarker"]
        #if !os(Windows)
        modes.append("symlinkLibrary")
        #endif
        for mode in modes {
            store.startLibraryCheck(rollID: nil, checksums: true)
            await store.libraryCheckTask?.value
            let report = try #require(store.libraryCheck)
            try #require(report.phase == .ready && !report.blocked)
            store.afterCheckBackup = { url in
                let lib = url.appendingPathComponent("library.json")
                switch mode {
                case "flipLibrary":
                    var bytes = try Data(contentsOf: lib); bytes[0] ^= 0xff; try bytes.write(to: lib)
                case "truncateLibrary":
                    try Data(try Data(contentsOf: lib).prefix(8)).write(to: lib)
                case "flipPreset":
                    let preset = url.appendingPathComponent("presets.json")
                    var bytes = try Data(contentsOf: preset); bytes[0] ^= 0xff; try bytes.write(to: preset)
                case "deleteAlbum":
                    try FileManager.default.removeItem(at: url.appendingPathComponent("smart-albums.json"))
                case "forgedMarker":
                    let different = try JSONEncoder().encode([FilmRoll(name: "Wrong")])
                    try different.write(to: lib)
                    let markerURL = url.appendingPathComponent("JNL-Backup.json")
                    var marker = try JSONDecoder().decode(LibraryArchive.Marker.self, from: Data(contentsOf: markerURL))
                    var sums = marker.checksums
                    sums["library.json"] = LibraryJournal.checksum(different)
                    marker = LibraryArchive.Marker(version: marker.version, id: marker.id, owner: marker.owner, date: marker.date, checksums: sums)
                    try JSONEncoder().encode(marker).write(to: markerURL)
                case "symlinkLibrary":
                    let other = url.appendingPathComponent("target.json")
                    try FileManager.default.moveItem(at: lib, to: other)
                    try FileManager.default.createSymbolicLink(at: lib, withDestinationURL: other)
                default: break
                }
            }
            store.applyLibraryCheck(report.id, change: .filename)
            await store.libraryCheckTask?.value
            #expect(store.libraryCheck?.phase == .failed)
            try expectIntact()
        }
        store.afterCheckBackup = nil

        // Path B: restoring a damaged archive over a good library is rejected before staging.
        let goodArchive = try LibraryArchive(snapshot: .init(rolls: [FilmRoll(name: "Other")]), owner: UUID()).save(in: library.root)
        for damage in ["flipLibrary", "flipPreset", "missingAlbum", "duplicateIDs"] {
            let copy = library.root.appendingPathComponent("Damaged-\(damage)", isDirectory: true)
            try fm.copyItem(at: goodArchive, to: copy)
            switch damage {
            case "flipLibrary":
                let lib = copy.appendingPathComponent("library.json")
                var bytes = try Data(contentsOf: lib); bytes[0] ^= 0xff; try bytes.write(to: lib)
            case "flipPreset":
                let preset = copy.appendingPathComponent("presets.json")
                var bytes = try Data(contentsOf: preset); bytes[0] ^= 0xff; try bytes.write(to: preset)
            case "missingAlbum":
                try fm.removeItem(at: copy.appendingPathComponent("smart-albums.json"))
            case "duplicateIDs":
                let dup = FilmRoll(name: "Dup")
                let bytes = try JSONEncoder().encode([dup, dup])
                try bytes.write(to: copy.appendingPathComponent("library.json"))
                let markerURL = copy.appendingPathComponent("JNL-Backup.json")
                var marker = try JSONDecoder().decode(LibraryArchive.Marker.self, from: Data(contentsOf: markerURL))
                var sums = marker.checksums
                sums["library.json"] = LibraryJournal.checksum(bytes)
                marker = LibraryArchive.Marker(version: marker.version, id: marker.id, owner: marker.owner, date: marker.date, checksums: sums)
                try JSONEncoder().encode(marker).write(to: markerURL)
            default: break
            }
            library.platform.urls = [copy]
            library.platform.answers = [""]
            store.chooseRestoreArchive()
            await store.archiveTask?.value
            #expect(!store.archive.pending && !fm.fileExists(atPath: storage.pendingArchive.path))
            try expectIntact()
        }

        // Path C: pendingArchive corrupted on disk before reopen never overwrites the live library.
        let restoreRoot = try temporaryFolder()
        defer { try? fm.removeItem(at: restoreRoot) }
        for (name, data) in goodFiles { try data.write(to: restoreRoot.appendingPathComponent(name)) }
        let stageClosed: @MainActor () -> Bool
        do {
            let live = try await DarkroomLibrary(root: restoreRoot)
            live.platform.urls = [goodArchive]
            live.platform.answers = [""]
            live.store.chooseRestoreArchive()
            await live.store.archiveTask?.value
            try #require(live.store.archive.pending)
            let pendingLib = live.store.storage.pendingArchive.appendingPathComponent("library.json")
            var bytes = try Data(contentsOf: pendingLib); bytes[0] ^= 0xff; try bytes.write(to: pendingLib)
            live.platform.defaults.removePersistentDomain(forName: live.platform.suite)
            stageClosed = { [weak writer = live.store.libraryWriter] in writer == nil }
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while !stageClosed(), ContinuousClock.now < deadline { await Task.yield() }
        try #require(stageClosed())
        let blockedPlatform = TestPlatform(environment: [
            "JNL_LIBRARY_PATH": restoreRoot.appendingPathComponent("library.json").path,
            "JNL_PRESETS_PATH": restoreRoot.appendingPathComponent("presets.json").path,
            "JNL_FILM_STRIP_TEMPLATES_PATH": restoreRoot.appendingPathComponent("templates.json").path,
            "JNL_COLOR_LOOKS_PATH": restoreRoot.appendingPathComponent("looks.json").path,
            "JNL_SMART_ALBUMS_PATH": restoreRoot.appendingPathComponent("albums.json").path,
            "JNL_PHOTO_ALBUMS_PATH": restoreRoot.appendingPathComponent("photo-albums.json").path,
            "JNL_EXPORT_QUEUE_PATH": restoreRoot.appendingPathComponent("queue.json").path,
            "JNL_DEFAULTS_SUITE": "JNL.BlockedRestore." + UUID().uuidString,
        ])
        defer { blockedPlatform.defaults.removePersistentDomain(forName: blockedPlatform.suite) }
        let blocked = LibraryStore(platform: blockedPlatform, makeEngine: { TestEngine() })
        await blocked.startup?.value
        #expect(blocked.isLibraryWriteProtected && blocked.rolls.isEmpty)
        for (name, data) in goodFiles {
            #expect(try Data(contentsOf: restoreRoot.appendingPathComponent(name)) == data)
        }

        // Path D: damaged HistoryBackup entry is refused and never touches the live roll.
        let history = HistoryBackup(library: storage.library)
        let entry = try #require(history.entries().first)
        var bytes = try Data(contentsOf: entry.url); bytes[0] ^= 0xff; try bytes.write(to: entry.url)
        store.openRollHistory(store.rolls[0].id)
        await store.historyTask?.value
        store.inspectHistory(entry.date)
        await store.historyTask?.value
        #expect(store.rollHistory?.unreadable == true && store.rollHistory?.canRestore == false)
        store.restoreRollHistory()
        try expectIntact()
    }
}
