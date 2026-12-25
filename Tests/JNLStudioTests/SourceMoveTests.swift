import Foundation
import Testing
@testable import JNLStudio

@MainActor struct SourceMoveTests {
    @Test func driveLettersAndBoundaries() throws {
        let move = try #require(SourceMove(from: #"E:\Film\July\1.TIF"#, to: #"F:\film\July\1.tif"#))
        #expect(move.map(#"e:\Film\August\2.TIF"#) == "F:/Film/August/2.TIF")
        #expect(move.map(#"G:\Film\July\1.TIF"#) == nil)
        let mac = try #require(SourceMove(from: "/a/1.jpg", to: "/b/1.jpg"))
        #expect(mac.map("/a2/1.jpg") == nil)
        #expect(mac.map("/a/1.jpg") == "/b/1.jpg")
    }

    private func moved(_ library: DarkroomLibrary) async throws -> URL {
        let old = library.root.appendingPathComponent("Old", isDirectory: true)
        let new = library.root.appendingPathComponent("New", isDirectory: true)
        for name in ["One", "Two", "Different"] {
            let folder = old.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: folder.appendingPathComponent("1.png"))
            await library.store.importURLs([folder])
        }
        try FileManager.default.moveItem(at: old, to: new)
        try Data([1]).write(to: new.appendingPathComponent("Different/1.png"))
        library.store.refreshSourceAvailability()
        return new
    }

    @Test func askOnceSkipMismatchAndUndoTogether() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let new = try await moved(library), store = library.store
        let before = store.rolls
        library.platform.answers = [""]
        await store.relinkRoll(before[1].id, to: new.appendingPathComponent("One", isDirectory: true))
        #expect(library.platform.prompts.last == .relinkOthers)
        #expect(store.rolls[2].sourceFolder?.path == new.appendingPathComponent("Two").path)
        #expect(store.rolls[2].assets[0].url.path == new.appendingPathComponent("Two/1.png").path)
        #expect(store.rolls[3] == before[3] && store.rolls[0] == before[0])
        library.undo()
        #expect(store.rolls == before)
    }

    @Test func cancelOrOnlyThisRoll() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let new = try await moved(library), store = library.store
        let before = store.rolls
        await store.findOriginals(in: new)
        #expect(store.rolls == before && library.platform.prompts.last == .relinkOthers)
        library.platform.answers = [StudioPrompt.alternativeAnswer]
        await store.relinkRoll(before[1].id, to: new.appendingPathComponent("One", isDirectory: true))
        #expect(store.rolls[1] != before[1] && store.rolls[2] == before[2])
    }

    @Test func cancellingDuringChecksDoesNotChangeLinks() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let new = try await moved(library), store = library.store
        let before = store.rolls
        library.platform.answers = [""]
        await TestEngine.$beforeMetadata.withValue({ _ in store.cancelImport() }) {
            await store.findOriginals(in: new)
        }
        #expect(store.rolls == before && !store.isImporting)
    }
}
