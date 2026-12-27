import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct RenamedFolderStoreTests {
    @Test func relinkAllThreeRenamedRollsIsOneUndoStep() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-renamed-three-\(UUID().uuidString)")
        let parent = root.appendingPathComponent("scans", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var rolls: [FilmRoll] = []
        for index in 0..<3 {
            let folder = parent.appendingPathComponent("胶卷 \(100 + index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let assets = try (0..<3).map { frame -> FilmAsset in
                let url = folder.appendingPathComponent(String(format: "DSC_%04d.png", frame + 1))
                try Data(repeating: UInt8(frame + 1), count: 64 + frame).write(to: url)
                return FilmAsset(url: url)
            }
            rolls.append(FilmRoll(name: "卷\(index)", sourceFolder: folder, assets: assets))
        }
        try JSONEncoder().encode(rolls).write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        var targets: [UUID: URL] = [:]
        for (index, roll) in library.store.rolls.enumerated() {
            let old = try #require(roll.sourceFolder)
            let target = parent.appendingPathComponent("胶卷 \(100 + index)_20250605", isDirectory: true)
            try FileManager.default.moveItem(at: old, to: target)
            targets[roll.id] = target
        }
        library.store.refreshSourceAvailability()
        library.store.checkSources()
        while let task = library.store.sourceCheck.task { await task.value }
        for _ in 0..<400 {
            if library.store.renamedFolderOffer != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let offer = try #require(library.store.renamedFolderOffer)
        #expect(offer.relinkAll.count == 3)
        await library.store.relinkRolls(to: targets)
        #expect(library.store.rolls.allSatisfy { $0.assets.filter { $0.trashedAt == nil }.count == 3 && $0.assets.allSatisfy { $0.url.path.contains("20250605") } })
        library.undo()
        #expect(library.store.rolls.allSatisfy { $0.assets.allSatisfy { !$0.url.path.contains("20250605") } })
        try FileManager.default.removeItem(at: root)
    }

    @Test func acceptingOfferKeepsVirtualCopiesAndUndoRestoresLinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-renamed-store-\(UUID().uuidString)")
        let old = root.appendingPathComponent("scans/胶卷 100", isDirectory: true)
        let renamed = root.appendingPathComponent("scans/胶卷 100_20250605", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let firstURL = old.appendingPathComponent("DSC_0001.png")
        let secondURL = old.appendingPathComponent("DSC_0002.png")
        try Data(repeating: 5, count: 64).write(to: firstURL)
        try Data(repeating: 6, count: 65).write(to: secondURL)
        var copy = FilmAsset(url: firstURL)
        copy.sourceAssetID = UUID()
        let trashed = FilmAsset(url: old.appendingPathComponent("trash.png"), trashedAt: .now)
        let assets = [FilmAsset(url: firstURL), copy, FilmAsset(url: secondURL), trashed]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode([FilmRoll(name: "测试", sourceFolder: old, assets: assets)])
            .write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        try FileManager.default.moveItem(at: old, to: renamed)
        library.store.refreshSourceAvailability()
        library.store.checkSources()
        while let task = library.store.sourceCheck.task { await task.value }
        library.store.scheduleRenamedFolderSearch()
        for _ in 0..<400 {
            if library.store.renamedFolderOffer != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let offer = try #require(library.store.renamedFolderOffer)
        let rollID = try #require(library.store.rolls.first?.id)
        let candidate = try #require(offer.candidates.first(where: { $0.matches.contains { $0.rollID == rollID && $0.isFull } }))
        await library.store.relinkRoll(rollID, to: URL(fileURLWithPath: candidate.folder, isDirectory: true))
        let canonical: (URL) -> String = { $0.standardizedFileURL.path.lowercased() }
        #expect(library.store.rolls.first.map { canonical($0.assets[0].url) } == canonical(renamed.appendingPathComponent("DSC_0001.png")))
        library.undo()
        #expect(library.store.rolls.first.map { canonical($0.assets[0].url) } == canonical(firstURL))
        #expect(library.store.rolls.first?.assets.last?.trashedAt != nil)
        try FileManager.default.removeItem(at: root)
    }

    @Test func cancellingSearchDoesNotPublishAnOffer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-renamed-cancel-\(UUID().uuidString)")
        let old = root.appendingPathComponent("scans/old", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let file = old.appendingPathComponent("DSC_0001.png")
        try Data(repeating: 1, count: 64).write(to: file)
        try JSONEncoder().encode([FilmRoll(name: "取消", sourceFolder: old, assets: [FilmAsset(url: file)])])
            .write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        try FileManager.default.moveItem(at: old, to: root.appendingPathComponent("scans/new"))
        library.store.refreshSourceAvailability()
        library.store.checkSources()
        while let task = library.store.sourceCheck.task { await task.value }
        library.store.scheduleRenamedFolderSearch()
        #expect(library.store.renamedFolderSearchTask != nil)
        library.store.cancelRenamedFolderSearch()
        #expect(library.store.renamedFolderOffer == nil)
        try FileManager.default.removeItem(at: root)
    }
}
