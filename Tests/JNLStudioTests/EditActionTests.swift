import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct EditActionTests {
    /// Unequal fading in a synthetic strip of greys causes a real curve edit.
    @Test func fadeIsOneLocalizableStep() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        await library.engine.record(preview: { _ in
            var row = [UInt8]()
            for x in 0..<200 {
                let grey = 0.9 * exp(-4 * Double(x) / 200)
                for channel in [grey, grey, pow(grey, 0.6)] {
                    row.append(UInt8((255 * ColorScience.encodeSRGB(channel)).rounded()))
                }
                row.append(255)
            }
            return PrintRaster(width: 200, height: 100, rgba: (0..<100).flatMap { _ in row })!
        }, forFile: "A.png")
        try #require(store.perform(.restoreFade))
        await store.fadeTask?.value
        try #require(store.fade?.phase == .ready)
        store.setFadeStrength(0.4)
        store.finishSpatialEditing()
        #expect(store.editHistory.map(\.name) == ["还原褪色"])
        let data = try JSONEncoder().encode(store.editHistory)
        let steps = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect((steps[0]["nameParts"] as? [[String: Any]])?.first?["key"] as? String == "command.restoreFade")
        library.undo()
        #expect(store.statusNotice.parts.last?.key == "command.restoreFade")
        #expect(store.title(for: .redo).contains("还原褪色"))
    }
}

extension EditActionTests {
    @Test func marksCarryTypedValuesAndOldTargetsSurviveTheListLimit() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.setColorLabel(.green)
        let label = try #require(store.editHistory.last?.nameParts.first)
        #expect(label.argumentKeys == ["0": "green"] && label.arguments == [""])
        store.setRating(4)
        let rating = try #require(store.editHistory.last?.nameParts.first)
        #expect(rating.arguments == ["4"] && rating.argumentKeys == nil)
        for i in 0..<200 { store.setRating(i % 3) }
        #expect(store.editHistory.count == 200)
        let oldest = try #require(store.editHistory.first)
        store.jumpToStep(oldest.id)
        library.undo()
        #expect(library.history.undoTarget?.parts == [rating])
        library.undo()
        #expect(store.editPosition == 1 && library.history.undoTarget?.parts == [label])
        #expect(store.title(for: .undo).contains("绿色") && store.title(for: .redo).contains("4"))
        store.toggleFavoriteForSelection()
        #expect(store.editHistory.count == 1 && !library.history.canRedo)
    }

    @Test func handFilledAlbumTrashAndRollRenameKeepLiteralNamesAndFiles() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, names = ["曝光", "studio.literal", "“%@” $1 %1$@ · 日本語"]
        let roll = try #require(store.selectedRollID)
        let original = library.asset.url, data = try Data(contentsOf: original)
        library.platform.answers = [names[0]]
        store.renameRollWithPrompt(roll)
        let first = try #require(store.editHistory.last)
        #expect(first.nameParts.last?.arguments == [" · " + names[0]])
        await store.createPhotoAlbum(named: names[1], photos: [library.asset.id])
        let album = try #require(store.selectedPhotoAlbum)
        library.platform.answers = [names[2]]
        store.renamePhotoAlbumWithPrompt(album.id)
        let renamed = try #require(store.editHistory.last)
        #expect(renamed.nameParts.last?.arguments == [" · " + names[2]])
        try #require(store.perform(.trash))
        let trashed = try #require(store.editHistory.last)
        await store.selectSection(.trash)
        try #require(store.perform(.restore))
        let restored = try #require(store.editHistory.last)
        store.jumpToStep(first.id)
        #expect(store.photoAlbums.isEmpty && store.trashCount == 0)
        store.jumpToStep(renamed.id)
        #expect(store.selectedPhotoAlbum?.name == names[2] && store.trashCount == 0)
        store.jumpToStep(trashed.id)
        #expect(store.trashCount == 1)
        store.jumpToStep(restored.id)
        #expect(store.trashCount == 0 && store.photoAlbums == [PhotoAlbum(id: album.id, name: names[2], photos: album.photos)])
        #expect(try Data(contentsOf: original) == data)
    }

    @Test func oneGroupKeepsItsFinalActionAsTheTargetInBothDirections() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, history = library.history
        history.beginUndoGrouping()
        store.setExposure(0.35)
        store.setContrast(0.42)
        history.endUndoGrouping()
        #expect(store.editHistory.count == 1)
        let action = try #require(history.undoTarget)
        #expect(action.parts.first?.key == "inspector.contrast")
        history.undo()
        #expect(!history.canUndo && history.redoTarget == action)
        history.redo()
        #expect(!history.canRedo && history.undoTarget == action)
    }
}

extension EditActionTests {
    @Test func aStaleRollRemovalButtonCannotUndoADifferentBranch() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let roll = try #require(store.selectedRoll)
        library.platform.answers = [""]
        store.perform(.removeRoll, source: .roll(roll.id))
        let removed = store.statusNotice
        #expect(store.exportNotice == .undo)
        #expect(store.title(for: .undo).hasSuffix(roll.name))
        store.followExportNotice()
        store.newAlbum(rules: [.init(.filename, .contains, "png")])
        try #require(await store.saveAlbumDraft(name: "Next"))
        store.statusNotice = removed
        #expect(store.exportNotice == nil)
        store.followExportNotice()
        #expect(store.smartAlbums.count == 1 && store.editPosition == 1 && !library.history.canRedo)
    }

    @Test func fileRenameTargetsAndJumpsKeepTheSameOriginal() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, url = library.asset.url
        let bytes = try Data(contentsOf: url)
        store.setRating(3)
        let first = try #require(store.editHistory.last)
        store.beginRename()
        store.updateRename("scan-{seq}")
        store.applyRename()
        let renamed = try #require(store.editHistory.last)
        #expect(renamed.nameParts.first?.key == "windows.photo.rename")
        let destination = library.asset.url
        #expect(destination != url)
        store.jumpToStep(first.id)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(library.history.redoTarget?.parts == renamed.nameParts)
        store.jumpToStep(renamed.id)
        #expect(try Data(contentsOf: destination) == bytes)
        #expect(library.history.undoTarget?.parts == renamed.nameParts)
        #expect(store.statusNotice.parts.last?.key == "windows.photo.rename")
    }
}
