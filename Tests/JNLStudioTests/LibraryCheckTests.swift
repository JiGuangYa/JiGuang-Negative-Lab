import Foundation
import JNLCore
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
