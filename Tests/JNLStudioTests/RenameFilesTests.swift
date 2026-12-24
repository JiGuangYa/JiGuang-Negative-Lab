import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct RenameFilesTests {
    @Test func originalsCopiesAndSidecarsMoveTogetherAndUndo() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        func file(_ name: String) -> URL { library.root.appendingPathComponent(name) }
        try FileManager.default.removeItem(at: file("C.png"))
        try Data([1]).write(to: file("A.xmp"))
        try Data([2]).write(to: file("B.png.xmp"))
        store.createVirtualCopies()
        store.selectAllVisible()
        #expect(store.perform(.renameFiles))
        store.updateRename("Film-{seq}")
        #expect(store.renameDraft?.offline == 1)
        #expect(store.renameDraft?.rows.map(\.after) == ["Film-001.png", "Film-002.png"])
        store.applyRename()
        #expect(store.renameDraft == nil, "\(store.alert?.text ?? "")")
        #expect(try Data(contentsOf: file("Film-001.xmp")) == Data([1]))
        #expect(try Data(contentsOf: file("Film-002.png.xmp")) == Data([2]))
        #expect(store.rolls[0].assets.filter { $0.url == file("Film-001.png") }.count == 2)
        #expect(store.rolls[0].assets[1].filename.hasPrefix("Film-001-"))
        #expect(store.rolls[0].assets.last?.filename == "C.png")
        library.history.undo()
        #expect(store.rolls[0].assets[0].url == file("A.png"))
        #expect(try Data(contentsOf: file("A.xmp")) == Data([1]))
        #expect(try Data(contentsOf: file("B.png.xmp")) == Data([2]))
        library.history.redo()
        #expect(store.rolls[0].assets[0].url == file("Film-001.png"))
        #expect(try Data(contentsOf: file("Film-001.png")) == Data("fixture A.png".utf8))
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: file("library.json")))
        #expect(saved[0].assets.map(\.url) == store.rolls[0].assets.map(\.url))
    }

    @Test func collisionsNeverOverwriteExistingFiles() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        store.beginRename()
        store.updateRename("Same")
        #expect(store.renameDraft?.conflict == true)
        let xmp = library.root.appendingPathComponent("Film-001.XMP")
        try Data([7]).write(to: xmp)
        store.updateRename("Film-{seq}")
        #expect(store.renameDraft?.conflict == true)
        try FileManager.default.removeItem(at: xmp)
        store.updateRename("Film-{seq}")
        let late = library.root.appendingPathComponent("Film-002.png")
        try Data([8]).write(to: late)
        store.applyRename()
        #expect(store.renameDraft?.conflict == true && store.alert != nil)
        #expect(try Data(contentsOf: late) == Data([8]))
        #expect(try Data(contentsOf: store.rolls[0].assets[0].url) == Data("fixture A.png".utf8))
    }

    @Test func failedCommitRollsBackEveryMoveAndReplacementsAreProtected() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let moves = try ["A", "B"].map { name in
            let source = root.appendingPathComponent(name)
            try Data(name.utf8).write(to: source)
            return try FileRename(from: source, to: source.appendingPathExtension("png"), identity: OriginalIdentity(source))
        }
        #expect(throws: CocoaError.self) {
            try FileRename.perform(moves) { throw CocoaError(.fileWriteUnknown) }
        }
        for move in moves {
            #expect(try OriginalIdentity(move.from) == move.identity)
            #expect(!FileManager.default.fileExists(atPath: move.to.path))
        }
        try FileRename.perform(moves) {}
        try Data([9]).write(to: moves[0].to, options: .atomic)
        #expect(throws: CocoaError.self) { try FileRename.perform(moves.map(\.inverse)) {} }
        #expect(try Data(contentsOf: moves[0].to) == Data([9]))
    }
}
