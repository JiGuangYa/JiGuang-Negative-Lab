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
        let step = try #require(store.editHistory.last)
        #expect(step.position == store.editPosition)
        library.history.undo()
        #expect(store.editPosition == step.position - 1)
        store.jumpToStep(step.id)
        #expect(store.rolls[0].assets[0].url == file("Film-001.png"))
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

    @Test func sharedXMPFollowsTheRAWOnce() async throws {
        for template in ["Film-{seq}", "Film"] {
            let library = try await DarkroomLibrary(["A.jpg", "A.nef"])
            defer { library.close() }
            let store = library.store
            let xmp = library.root.appendingPathComponent("A.xmp")
            try Data([7]).write(to: xmp)
            store.selectAllVisible()
            store.beginRename()
            store.updateRename(template)
            #expect(store.renameDraft?.canApply == true)
            #expect(store.renameMoves.count == 3)
            store.applyRename()
            let raw = try #require(store.rolls[0].assets.first { $0.url.pathExtension == "nef" })
            #expect(try Data(contentsOf: raw.url.deletingPathExtension().appendingPathExtension("xmp")) == Data([7]))
            #expect(!FileManager.default.fileExists(atPath: store.renameRecoveryURL.path))
            library.history.undo()
            #expect(try Data(contentsOf: xmp) == Data([7]))
        }
    }

    @Test func selectingOnlyJPEGDoesNotMoveRAWSharedXMP() async throws {
        let library = try await DarkroomLibrary(["A.jpg", "A.nef"])
        defer { library.close() }
        let store = library.store
        let jpeg = try #require(store.rolls[0].assets.first { $0.url.pathExtension.lowercased() == "jpg" })
        try Data([7]).write(to: library.root.appendingPathComponent("A.xmp"))
        await store.selectAsset(jpeg.id, mode: .single)
        store.beginRename()
        store.updateRename("Film-{seq}")
        #expect(store.renameDraft?.canApply == true)
        #expect(store.renameMoves.count == 1)
        store.applyRename()
        #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent("A.xmp").path))
    }

    @Test func selectingJPEGLeavesSharedXMPForUncataloguedRAW() async throws {
        let library = try await DarkroomLibrary(["A.jpg"])
        defer { library.close() }
        let store = library.store
        try Data([9]).write(to: library.root.appendingPathComponent("A.nef"))
        try Data([7]).write(to: library.root.appendingPathComponent("A.xmp"))
        await store.selectAsset(store.rolls[0].assets[0].id, mode: .single)
        store.beginRename()
        store.updateRename("Film-{seq}")
        #expect(store.renameDraft?.canApply == true)
        #expect(store.renameMoves.count == 1)
        store.applyRename()
        #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent("A.xmp").path))
        #expect(!FileManager.default.fileExists(atPath: library.root.appendingPathComponent("Film-001.xmp").path))
    }

    @Test func startupRecoversEveryInterruption() async throws {
        // Two photos and an XMP. Stop before moving, after each move, or after writing the library.
        for point in 0...4 {
            let root = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: root) }
            let url = root.appendingPathComponent("library.json")
            let journal = url.appendingPathExtension("rename.json")
            let moves = try ["A.png", "A.xmp", "B.png"].map { name in
                let source = root.appendingPathComponent(name)
                try Data(name.utf8).write(to: source)
                return try FileRename(from: source, to: root.appendingPathComponent("New-" + name), identity: OriginalIdentity(source))
            }
            let saved = point == 4
            let assets = [moves[0], moves[2]].map { FilmAsset(url: saved ? $0.to : $0.from, isConverted: true) }
            try JSONEncoder().encode([FilmRoll(name: "Test", assets: assets)]).write(to: url, options: .atomic)
            try JSONEncoder().encode(moves).write(to: journal, options: .atomic)
            for move in moves.prefix(point) { try move.identity.move(move.from, to: move.to) }
            let library = try await DarkroomLibrary(root: root)
            defer { library.close() }
            #expect(!FileManager.default.fileExists(atPath: journal.path))
            for move in moves {
                #expect(try OriginalIdentity(saved ? move.to : move.from) == move.identity)
                #expect(!FileManager.default.fileExists(atPath: (saved ? move.from : move.to).path))
            }
        }
    }

    @Test func recoveryWillNotReplaceANewFile() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.beginRename()
        let move = try #require(store.renameMoves.first)
        // This fixture has no earlier record to replace. Create it exclusively
        // before exposing it to recovery, without a second staging rename.
        try JSONEncoder().encode([move]).write(to: store.renameRecoveryURL, options: .withoutOverwriting)
        try move.identity.move(move.from, to: move.to)
        try Data([5]).write(to: move.from)
        store.recoverRename(in: store.rolls)
        #expect(store.alert != nil && FileManager.default.fileExists(atPath: store.renameRecoveryURL.path))
        #expect(try Data(contentsOf: move.from) == Data([5]))
        #expect(try OriginalIdentity(move.to) == move.identity)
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
