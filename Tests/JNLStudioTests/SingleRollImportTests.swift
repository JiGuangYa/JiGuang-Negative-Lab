import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct SingleRollImportTests {
    @Test func oneUndoForAllSubfoldersAndPreviouslyLinkedFiles() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let subfolder = library.root.appendingPathComponent("more", isDirectory: true)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        try Data([2]).write(to: subfolder.appendingPathComponent("B.png"))
        let count = try await store.importFolderAsRoll(library.root)
        #expect(count == 2)
        #expect(store.rolls.count == 2 && library.platform.prompts.isEmpty)
        #expect(store.selectedRoll?.assets.map(\.filename) == ["A.png", "B.png"])
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: store.storage.library))
        #expect(saved.last?.id == store.selectedRollID && saved.last?.assets.count == count)
        library.history.undo()
        #expect(store.rolls.count == 1)
    }

    @Test func rejectsAnUnreadableFrameBeforeChangingTheLibrary() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        await library.engine.refuse(["B.png"])
        let ids = library.store.rolls.map(\.id)
        await #expect(throws: ImagePipelineError.self) { try await library.store.importFolderAsRoll(library.root) }
        #expect(library.store.rolls.map(\.id) == ids)
        #expect(!library.store.isImporting && library.platform.prompts.isEmpty)
    }
}
