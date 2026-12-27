import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct RenamedFolderCasesTests {
    private func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path.lowercased()
    }

    private func containsFolder(_ offer: RenamedFolderOffer?, _ folder: URL) -> Bool {
        offer?.candidates.contains { canonical($0.folder) == canonical(folder.path) } == true
    }

    private func waitForSearch(_ store: LibraryStore) async throws {
        for _ in 0..<500 {
            if store.renamedFolderOffer != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.renamedFolderOffer != nil)
    }

    private func write(_ name: String, count: Int, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(repeating: UInt8((count % 251) + 1), count: count).write(to: url)
        return url
    }

    @Test func selectingAnOfflinePhotoInTheSameRollDebouncesAndRunsTheLastSelection() async throws {
        let root = try temporaryFolder()
        let old = root.appendingPathComponent("scans/胶卷 100", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let first = try write("DSC_0001.png", count: 64, in: old)
        let second = try write("DSC_0002.png", count: 65, in: old)
        try JSONEncoder().encode([FilmRoll(name: "胶卷 100", sourceFolder: old,
                                            assets: [FilmAsset(url: first), FilmAsset(url: second)])])
            .write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        let store = library.store
        let renamed = old.deletingLastPathComponent().appendingPathComponent("胶卷 100_2025", isDirectory: true)
        try FileManager.default.moveItem(at: old, to: renamed)
        store.refreshSourceAvailability()
        store.checkSources()
        while store.sourceCheck.task != nil { try await Task.sleep(for: .milliseconds(5)) }
        store.cancelRenamedFolderSearch()
        let ids = store.rolls[0].assets.map(\.id)
        // Long enough that a busy machine cannot let the wait run out here.
        store.renamedFolderSelectionDelay = .seconds(600)
        await store.selectAsset(ids[1])
        let firstWait = try #require(store.renamedFolderSelectionTask)
        await store.selectAsset(ids[0])
        let secondWait = try #require(store.renamedFolderSelectionTask)
        #expect(firstWait.isCancelled && !secondWait.isCancelled)
        #expect(store.renamedFolderSearchTask == nil && store.renamedFolderOffer == nil)
        store.renamedFolderSelectionDelay = .milliseconds(10)
        await store.selectAsset(ids[1])
        #expect(secondWait.isCancelled)
        try await waitForSearch(store)
        let offer = try #require(store.renamedFolderOffer)
        #expect(offer.candidates.count == 1)
        #expect(offer.candidates[0].matches.first?.isFull == true)
    }

    @Test func cancellingRenamedSearchAlsoCancelsSelectionDebounce() async throws {
        let root = try temporaryFolder()
        let folder = root.appendingPathComponent("scans/胶卷", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try write("DSC_0001.png", count: 64, in: folder)
        try JSONEncoder().encode([FilmRoll(name: "胶卷", sourceFolder: folder, assets: [FilmAsset(url: file)])])
            .write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        let store = library.store
        try FileManager.default.removeItem(at: folder)
        store.refreshSourceAvailability()
        store.checkSources()
        while store.sourceCheck.task != nil { try await Task.sleep(for: .milliseconds(5)) }
        store.renamedFolderSelectionDelay = .seconds(600)
        // Opening the library has selected the only photo already.
        store.selectedAssetID = nil
        await store.selectAsset(try #require(store.rolls[0].assets.first?.id))
        let waiting = try #require(store.renamedFolderSelectionTask)
        store.cancelRenamedFolderSearch()
        #expect(store.renamedFolderSelectionTask == nil && waiting.isCancelled)
        await waiting.value
        #expect(store.renamedFolderSearchTask == nil && store.renamedFolderOffer == nil)
    }

    private func equalNameFixture(twoOnlineAssets: Bool = false) throws ->
        (TestEngine, [FilmRoll], [URL: Bool], URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-renamed-offline-\(UUID().uuidString)")
        let parent = root.appendingPathComponent("scans", isDirectory: true)
        let online = parent.appendingPathComponent("胶卷 100", isDirectory: true)
        let missing = parent.appendingPathComponent("胶卷 10", isDirectory: true)
        try FileManager.default.createDirectory(at: online, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        let firstOnline = try write("DSC_0001.png", count: 64, in: online)
        var onlineAssets = [FilmAsset(url: firstOnline)]
        var missingAssets = [FilmAsset(url: missing.appendingPathComponent("DSC_0001.png"))]
        if twoOnlineAssets {
            let secondOnline = try write("DSC_0002.png", count: 65, in: online)
            onlineAssets.append(FilmAsset(url: secondOnline))
            missingAssets.append(FilmAsset(url: missing.appendingPathComponent("DSC_0002.png")))
        }
        try FileManager.default.removeItem(at: missing)
        let roll100 = FilmRoll(name: "胶卷 100", sourceFolder: online, assets: onlineAssets)
        let roll10 = FilmRoll(name: "胶卷 10", sourceFolder: missing, assets: missingAssets)
        var availability: [URL: Bool] = [:]
        if twoOnlineAssets {
            availability[firstOnline] = true
            availability[onlineAssets[1].url] = false
        } else {
            availability[firstOnline] = true
        }
        for asset in missingAssets { availability[asset.url] = false }
        return (TestEngine(), [roll100, roll10], availability, online, root)
    }

    @Test func anOnlineRollFolderIsNotOfferedToAnotherMissingRoll() async throws {
        let (engine, rolls, availability, online, root) = try equalNameFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let offer = await engine.renamedFolderOffer(for: rolls, availability: availability)
        #expect(offer?.candidates.contains(where: { $0.folder == online.path }) != true)
    }

    @Test func unknownOrPartiallyOnlineRollsDoNotHideTheCandidateFolder() async throws {
        let (engine, rolls, _, online, root) = try equalNameFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = rolls[1].assets[0].url
        let unknown = await engine.renamedFolderOffer(for: rolls, availability: [missing: false])
        #expect(containsFolder(unknown, online))

        let partial = try equalNameFixture(twoOnlineAssets: true)
        defer { try? FileManager.default.removeItem(at: partial.4) }
        let partialOffer = await partial.0.renamedFolderOffer(for: partial.1, availability: partial.2)
        #expect(containsFolder(partialOffer, partial.3))
    }

    @Test func unreadableParentReportsAnIncompleteSearch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-renamed-unreadable-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
#if os(Windows)
        // Windows can report a regular file as a missing path while probing
        // it. A chain deeper than the bounded search reaches the same
        // no-readable-parent branch without changing ACLs on the test host.
        let parent = root.appendingPathComponent("a/b/c/d/e/f", isDirectory: true)
#else
        let parent = root.appendingPathComponent("scans.dat")
        try Data("not a folder".utf8).write(to: parent)
#endif
        let asset = FilmAsset(url: parent.appendingPathComponent("DSC_0001.png"))
        let roll = FilmRoll(name: "胶卷 10", sourceFolder: parent, assets: [asset])
        let offer = await TestEngine().renamedFolderOffer(for: [roll], availability: [asset.url: false])
        #expect(offer?.searchIncomplete == true)
        #expect(offer?.candidates.isEmpty == true)
    }

    @Test func sharedFoldersAreRejectedWithAVisibleNotice() async throws {
        let root = try temporaryFolder()
        let folder = root.appendingPathComponent("scans/shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = try write("one.png", count: 64, in: folder)
        let second = try write("two.png", count: 65, in: folder)
        let rolls = [FilmRoll(name: "一", sourceFolder: folder, assets: [FilmAsset(url: first)]),
                     FilmRoll(name: "二", sourceFolder: folder, assets: [FilmAsset(url: second)])]
        try JSONEncoder().encode(rolls).write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        let ids = library.store.rolls.map(\.id)
        await library.store.relinkRolls(to: [ids[0]: folder, ids[1]: folder])
        #expect(library.store.statusNotice.parts.first?.key == "studio.relinkSharedFolder")
        #expect(library.store.statusNotice.text == "每卷必须使用不同的文件夹，未关联任何原片。")
        #expect(library.store.rolls.allSatisfy { $0.assets.allSatisfy { $0.url.deletingLastPathComponent() == folder } })
    }

    @Test func threeRenamedRollsUseExactFoldersInOneUndoStep() async throws {
        let root = try temporaryFolder()
        let parent = root.appendingPathComponent("scans", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var oldFolders: [URL] = []
        var rolls: [FilmRoll] = []
        for index in 0..<3 {
            let folder = parent.appendingPathComponent("胶卷 \(100 + index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            oldFolders.append(folder)
            let assets = try (1...3).map { frame -> FilmAsset in
                FilmAsset(url: try write(String(format: "DSC_%04d.png", frame), count: 64 + frame, in: folder))
            }
            rolls.append(FilmRoll(name: "卷\(index)", sourceFolder: folder, assets: assets))
        }
        try JSONEncoder().encode(rolls).write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        var targets: [UUID: URL] = [:]
        for (index, roll) in library.store.rolls.enumerated() {
            let target = parent.appendingPathComponent("胶卷 \(100 + index)_20250605", isDirectory: true)
            try FileManager.default.moveItem(at: oldFolders[index], to: target)
            targets[roll.id] = target
        }
        library.store.refreshSourceAvailability()
        library.store.checkSources()
        while library.store.sourceCheck.task != nil { try await Task.sleep(for: .milliseconds(5)) }
        try await waitForSearch(library.store)
        let offer = try #require(library.store.renamedFolderOffer)
        let offered = Dictionary(uniqueKeysWithValues: offer.relinkAll.map { ($0.rollID, canonical($0.folder)) })
        #expect(offered == Dictionary(uniqueKeysWithValues: targets.map { ($0.key, canonical($0.value.path)) }))
        await library.store.relinkRolls(to: targets)
        #expect(library.store.rolls.map { $0.sourceFolder?.lastPathComponent } ==
            ["胶卷 100_20250605", "胶卷 101_20250605", "胶卷 102_20250605"])
        #expect(library.store.rolls.flatMap(\.assets).allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) })
        #expect(library.store.statusNotice.text == "已重新定位 9 张，同名无法确定 0 张，信息不符跳过 0 张")
        library.undo()
        #expect(library.store.rolls.map { $0.sourceFolder?.lastPathComponent } == ["胶卷 100", "胶卷 101", "胶卷 102"])
        #expect(library.store.rolls.flatMap(\.assets).map { $0.url.deletingLastPathComponent().lastPathComponent } ==
            Array(repeating: "胶卷 100", count: 3) + Array(repeating: "胶卷 101", count: 3) + Array(repeating: "胶卷 102", count: 3))
    }

    @Test func ambiguousRollStaysMissingWhenOnlyAnotherRollIsLikely() async throws {
        let root = try temporaryFolder()
        let parent = root.appendingPathComponent("scans", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var oldFolders: [URL] = []
        var rolls: [FilmRoll] = []
        for name in ["胶卷 10", "胶卷 100"] {
            let folder = parent.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            oldFolders.append(folder)
            let assets = try (1...3).map { frame -> FilmAsset in
                FilmAsset(url: try write(String(format: "DSC_%04d.png", frame), count: 64, in: folder))
            }
            rolls.append(FilmRoll(name: name, sourceFolder: folder, assets: assets))
        }
        try JSONEncoder().encode(rolls).write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        let folder10 = parent.appendingPathComponent("2023 西班牙", isDirectory: true)
        let folder100 = parent.appendingPathComponent("胶卷 100_2025", isDirectory: true)
        try FileManager.default.moveItem(at: oldFolders[0], to: folder10)
        try FileManager.default.moveItem(at: oldFolders[1], to: folder100)
        library.store.refreshSourceAvailability()
        library.store.checkSources()
        while library.store.sourceCheck.task != nil { try await Task.sleep(for: .milliseconds(5)) }
        try await waitForSearch(library.store)
        let offer = try #require(library.store.renamedFolderOffer)
        let targets = Dictionary(uniqueKeysWithValues: offer.relinkAll.map { ($0.rollID, URL(fileURLWithPath: $0.folder, isDirectory: true)) })
        #expect(targets.count == 1)
        #expect(targets[library.store.rolls[1].id].map { canonical($0.path) } == canonical(folder100.path))
        await library.store.relinkRolls(to: targets)
        #expect(library.store.rolls[0].sourceFolder.map { canonical($0.path) } == canonical(oldFolders[0].path))
        #expect(library.store.rolls[0].assets.allSatisfy { !FileManager.default.fileExists(atPath: $0.url.path) })
        #expect(library.store.rolls[1].sourceFolder.map { canonical($0.path) } == canonical(folder100.path))
        #expect(library.store.statusNotice.text == "已重新定位 3 张，同名无法确定 0 张，信息不符跳过 0 张")
        library.undo()
        #expect(library.store.rolls[1].sourceFolder.map { canonical($0.path) } == canonical(oldFolders[1].path))
        #expect(library.store.rolls[1].assets.allSatisfy { canonical($0.url.deletingLastPathComponent().path) == canonical(oldFolders[1].path) })
    }
}
