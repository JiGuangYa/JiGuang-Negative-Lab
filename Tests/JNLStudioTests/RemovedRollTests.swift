import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct RemovedRollTests {
    /// A second roll of two photos, in a folder of its own.
    private func addRoll(_ name: String, to library: DarkroomLibrary) async throws -> UUID {
        let folder = library.root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in ["1.png", "2.png"] { try Data("\(name) \(file)".utf8).write(to: folder.appendingPathComponent(file)) }
        await library.store.importURLs([folder])
        #expect(library.store.rolls.count == 2 && library.store.rolls.last?.name == name)
        return try #require(library.store.rolls.last?.id)
    }

    private func remove(_ id: UUID, from library: DarkroomLibrary) async throws {
        library.platform.answers = [""]
        #expect(library.store.perform(.removeRoll, source: .roll(id)))
        try await library.settle()
    }

    @Test func aRemovedRollComesBackAfterReopening() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        let first = store.rolls[0].id
        let second = try await addRoll("京都", to: library)
        await store.selectRoll(first)
        // One photo lay in the trash before.
        let early = try #require(store.filteredAssets.first)
        await store.selectAsset(early.id)
        #expect(store.perform(.trash))
        try await Task.sleep(for: .milliseconds(20))
        store.rolls[0].rollNotes = "雨天"
        try await remove(first, from: library)
        #expect(library.platform.prompts == [.removeRoll])
        #expect(store.activeRolls.map(\.id) == [second] && store.rolls.count == 2)
        #expect(store.selectedRollID == second && store.trashCount == 3 && store.allAssetCount == 2)
        #expect(store.exportNotice == .undo)
        _ = try library.saved()

        let reopened = try await DarkroomLibrary(root: library.root)
        let again = reopened.store
        #expect(again.activeRolls.map(\.id) == [second] && again.selectedRollID == second)
        await again.selectSection(.trash)
        #expect(again.filteredAssets.count == 3)
        // The photo that lay there before belongs to the roll as well.
        await again.selectAsset(early.id)
        #expect(again.canPerform(.restoreRoll) && again.canPerform(.restoreRoll, source: .photo(early.id)))
        #expect(again.perform(.restoreRoll))
        #expect(again.activeRolls.map(\.id) == [first, second] && again.rolls[0].rollNotes == "雨天")
        #expect(again.trashCount == 1 && again.asset(withID: early.id)?.trashedAt != nil)
        #expect(again.selectedSection == .trash && again.statusNotice.parts.first?.arguments == ["测试", "2"])
        #expect(!again.canPerform(.restoreRoll))
        reopened.undo()
        #expect(again.activeRolls.map(\.id) == [second] && again.trashCount == 3)
        reopened.close()
    }

    @Test func onePhotoBringsItsRollBack() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, id = store.rolls[0].id
        library.platform.answers = [""]
        store.perform(.removeRoll, source: .roll(id))
        #expect(store.activeRolls.isEmpty && store.selectedRollID == nil && store.selectedAssetID == nil)
        #expect(store.collectionTitle == "图库" && !store.canPerform(.newAlbum))
        await store.selectSection(.trash)
        let photo = try #require(store.filteredAssets.first?.id)
        store.perform(.restore, source: .photo(photo))
        #expect(store.activeRolls.map(\.id) == [id] && store.trashCount == 1 && store.allAssetCount == 1)
        #expect(store.statusNotice.parts.map(\.key) == ["studio.restored", "studio.rollBack"])
        library.undo()
        #expect(store.activeRolls.isEmpty && store.trashCount == 2)
    }

    @Test func undoAndCancelLeaveTheRollAsItWas() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, before = store.rolls
        store.perform(.removeRoll, source: .roll(before[0].id))
        #expect(store.rolls == before && store.editPosition == 0)
        library.platform.answers = [""]
        store.perform(.removeRoll, source: .roll(before[0].id))
        #expect(store.exportNotice == .undo)
        store.followExportNotice()
        #expect(store.rolls == before && store.selectedRollID == before[0].id && store.exportNotice == nil)
        // The button takes back the roll and nothing that came later.
        store.perform(.redo)
        #expect(store.activeRolls.isEmpty)
        store.followExportNotice()
        #expect(store.activeRolls.isEmpty)
    }

    @Test func anEmptyRollGoesWithoutAQuestion() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let empty = FilmRoll(name: "空卷")
        store.rolls.append(empty)
        store.perform(.removeRoll, source: .roll(empty.id))
        #expect(library.platform.prompts.isEmpty && store.rolls.count == 1 && store.exportNotice == .undo)
        library.undo()
        #expect(store.rolls.last == empty)
    }

    @Test func emptyingTheTrashDeletesRemovedRollsAndSaysSo() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, first = store.rolls[0].id
        let second = try await addRoll("京都", to: library)
        try await remove(first, from: library)
        library.platform.answers = [""]
        #expect(store.perform(.emptyTrash))
        #expect(library.platform.prompts.last == .emptyTrash && store.rolls.map(\.id) == [second])
        for _ in 0..<200 where store.statusNotice.parts.first?.key != "studio.emptiedRolls" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.statusNotice.parts.first?.arguments == ["1"])
        #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent("A.png").path))
        library.undo()
        #expect(store.rolls.count == 2 && store.activeRolls.map(\.id) == [second])
    }

    @Test func removedRollsTakeNoPartInListsAndTargets() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, first = store.rolls[0].id
        store.rolls[0].filmStock = "Mystery 400"
        store.rolls[0].processing = { var record = ProcessingRecord(); record.set(.developer, "D-76"); return record }()
        store.rolls[0].createdAt = .distantPast
        let second = try await addRoll("京都", to: library)
        #expect(store.ownFilmStocks.map(\.name) == ["Mystery 400"] && store.processingSource(for: second)?.id == first)
        store.perform(.moveToRoll)
        #expect(store.moveDraft?.targets == [first])
        store.closeMove()
        try await remove(first, from: library)
        #expect(store.ownFilmStocks.isEmpty && store.processingSource(for: second) == nil)
        #expect(store.processingEntries(.developer).isEmpty)
        #expect(store.albumSuggestions(for: .roll) == ["京都"] && store.albumSuggestions(for: .stock).isEmpty)
        store.perform(.moveToRoll)
        #expect(store.moveDraft?.targets.isEmpty == true)
        store.closeMove()
        store.showYearbook()
        #expect(store.yearbook?.rolls == 1)
        store.yearbook = nil
        for command in [StudioCommand.importRoll, .renameRoll, .findNewPhotos, .relinkRoll, .filmStock, .tether, .removeRoll, .exportRoll] {
            #expect(!store.canPerform(command, source: .roll(first)), "\(command.id)")
        }
        await store.selectRoll(first)
        #expect(store.selectedRollID == second)
        #expect(store.findNewPhotos(ofRoll: first) == nil)
        // Its files are no news to a roll in the same folder.
        await store.findNewPhotos(ofRoll: second)?.value
        #expect(store.newPhotosDraft == nil)
    }

    @Test func importOffersToRestoreWhatLiesInTheTrash() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store, first = store.rolls[0].id
        let files = store.rolls[0].assets.map(\.url)
        let new = library.root.appendingPathComponent("New.png")
        try Data("something new".utf8).write(to: new)
        library.platform.answers = [""]
        store.perform(.removeRoll, source: .roll(first))
        // Skipping is still possible and changes nothing.
        await store.importURLs(files)
        #expect(store.activeRolls.isEmpty && store.trashCount == 3)
        library.platform.answers = [StudioPrompt.alternativeAnswer]
        await store.importURLs(Array(files.prefix(2)))
        #expect(store.activeRolls.map(\.id) == [first] && store.allAssetCount == 2 && store.trashCount == 1)
        #expect(store.selectedRollID == first && store.selectedSection == .roll)
        library.undo()
        #expect(store.activeRolls.isEmpty && store.trashCount == 3)
        // Together with something new it is still one step.
        library.platform.answers = [StudioPrompt.alternativeAnswer]
        await store.importURLs(files + [new])
        #expect(store.activeRolls.count == 2 && store.trashCount == 0)
        #expect(store.selectedRoll?.assets.map(\.url) == [new])
        #expect(store.statusNotice.parts.last?.key == "studio.restoredDuplicates")
        library.undo()
        #expect(store.rolls.count == 1 && store.activeRolls.isEmpty && store.trashCount == 3)
    }

    /// The model of JNL 0.31, which knows nothing of removed rolls.
    private struct EarlierRoll: Codable {
        struct Photo: Codable { let id: UUID; let trashedAt: Date? }
        let id: UUID
        let name: String
        let assets: [Photo]
    }

    @Test func anEarlierVersionReadsTheLibrary() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        _ = try library.saved()
        let file = library.root.appendingPathComponent("library.json")
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("removedAt"))
        library.platform.answers = [""]
        library.store.perform(.removeRoll, source: .roll(library.store.rolls[0].id))
        let data = try JSONEncoder().encode(library.store.rolls)
        let rolls = try JSONDecoder().decode([EarlierRoll].self, from: data)
        #expect(rolls.map(\.name) == ["测试"] && rolls[0].assets.count == 2)
        #expect(rolls[0].assets.allSatisfy { $0.trashedAt != nil })
    }
}
