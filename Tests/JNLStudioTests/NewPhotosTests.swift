import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct NewPhotosTests {
    private func write(_ names: [String], in library: DarkroomLibrary, _ text: String? = nil) throws {
        for name in names {
            let url = library.root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((text ?? "new " + name).utf8).write(to: url)
        }
    }

    @Test func onlyUnknownOriginalsAreOffered() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.exportDestinationFolder = library.root.appendingPathComponent("exports")
        store.rolls[0].assets[1].trashedAt = .now
        // New: a scan, one in a subfolder and a RAW with its small JPEG.
        try write(["C.tif", "Day 2/D.png", "E.nef", "E.jpg", "notes.txt", "exports/X.jpg", ".hidden.png"], in: library)
        try write(["F.png"], in: library, "")
        // Exported: named like it, and marked by its notes at either end.
        store.exportRecipe.filenameSuffix = "-JNL"
        try write(["A-JNL.jpg"], in: library)
        let mark = "xmp:CreatorTool=\"\(ExportMetadata.creator) 0.30.0\""
        try write(["G.jpg"], in: library, mark)
        try write(["H.tif"], in: library, String(repeating: "x", count: 300_000) + mark)
        await store.findNewPhotos(ofRoll: store.rolls[0].id)?.value
        let draft = try #require(store.newPhotosDraft)
        #expect(!draft.isSearching && draft.files.map(\.name) == ["C.tif", "Day 2/D.png", "E.nef"])
        // Nothing joins by itself.
        #expect(store.rolls[0].assets.count == 2)

        store.toggleNewPhoto(draft.files[2].id)
        await store.addNewPhotos()
        #expect(store.newPhotosDraft == nil && store.rolls.count == 1)
        #expect(store.rolls[0].assets.map(\.filename) == ["A.png", "B.png", "C.tif", "D.png"])
        library.undo()
        #expect(store.rolls[0].assets.count == 2)
    }

    @Test func nothingNewAndAnOfflineFolderSaySo() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store, id = store.rolls[0].id
        // Exports into the folder of the roll do not hide what is new in it.
        store.exportDestinationFolder = library.root
        await store.findNewPhotos(ofRoll: id)?.value
        #expect(store.newPhotosDraft == nil && store.statusNotice.parts.first?.key == "studio.noNewPhotos")
        try write(["B.png"], in: library)
        await store.findNewPhotos(ofRoll: id)?.value
        #expect(store.newPhotosDraft?.files.map(\.name) == ["B.png"])
        store.closeNewPhotos()

        store.rolls[0].sourceFolder = library.root.appendingPathComponent("gone")
        await store.findNewPhotos(ofRoll: id)?.value
        #expect(store.newPhotosDraft == nil && store.alert?.parts.first?.key == "studio.newPhotosOffline")
        store.alert = nil
        let search = store.findNewPhotos(ofRoll: id)
        store.closeNewPhotos()
        await search?.value
        #expect(store.alert == nil && store.newPhotosDraft == nil)
        // Without a folder there is nothing to look at.
        store.rolls.append(FilmRoll(name: "Empty"))
        #expect(!store.canPerform(.findNewPhotos, source: .roll(store.rolls[1].id)))
    }
}
