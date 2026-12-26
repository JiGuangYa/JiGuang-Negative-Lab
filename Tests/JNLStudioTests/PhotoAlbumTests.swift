import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct PhotoAlbumTests {
    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<800 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    /// Four photos and an album with the first three, which is open.
    private func opened(_ library: DarkroomLibrary) async throws -> UUID {
        await library.store.createPhotoAlbum(named: " Portfolio ", photos: library.store.rolls[0].assets.prefix(3).map(\.id))
        return try #require(library.store.selectedPhotoAlbum?.id)
    }

    private func names(_ store: LibraryStore) -> String {
        store.filteredAssets.map { $0.filename.replacingOccurrences(of: ".png", with: "") }.joined()
    }

    @Test func aRowOfPhotosIsRearrangedWithoutLosingOne() {
        let ids = (0..<5).map { _ in UUID() }
        func placed(_ moving: Set<Int>, _ target: Int?, after: Bool) -> [Int] {
            var album = PhotoAlbum(name: "A", photos: ids)
            album.place(Set(moving.map { ids[$0] }), at: target.map { ids[$0] }, after: after)
            return album.photos.map { ids.firstIndex(of: $0)! }
        }
        #expect(placed([0], 2, after: true) == [1, 2, 0, 3, 4])
        #expect(placed([4, 1], 0, after: false) == [1, 4, 0, 2, 3])
        #expect(placed([1, 3], 3, after: true) == [0, 2, 1, 3, 4])
        #expect(placed([1, 3], 1, after: false) == [0, 1, 3, 2, 4])
        #expect(placed([2], nil, after: true) == [0, 1, 3, 4, 2])
        #expect(placed([2], 2, after: false) == [0, 1, 2, 3, 4])
        var album = PhotoAlbum(name: "A", photos: [ids[0]])
        album.add([ids[1], ids[0], ids[1]])
        #expect(album.photos == [ids[0], ids[1]])
        let twice = PhotoAlbum(id: album.id, name: "B", photos: [ids[0], ids[0]])
        #expect(PhotoAlbumDocument(albums: [twice, album]).usable == [PhotoAlbum(id: album.id, name: "B", photos: [ids[0]])])
    }

    @Test func albumsAreFilledEmptiedAndRestoredInSingleSteps() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        await store.selectAsset(ids[0])
        await store.selectAsset(ids[1], mode: .toggle)
        library.platform.answers = ["  Best  "]
        #expect(store.perform(.albumFromSelection))
        try await wait { store.selectedPhotoAlbum?.name == "Best" }
        let id = try #require(store.selectedPhotoAlbum?.id)
        try await wait { names(store) == "AB" }
        #expect(library.platform.prompts.last == .newAlbum && store.isOn(.toggleAlbum(id)) == true)

        await store.selectRoll(store.rolls[0].id)
        await store.selectAsset(ids[1])
        await store.selectAsset(ids[3], mode: .toggle)
        #expect(store.isOn(.toggleAlbum(id)) != true && store.perform(.toggleAlbum(id)))
        #expect(store.photoAlbums[0].photos == [ids[0], ids[1], ids[3]])
        #expect(store.statusNotice.text == "已把 1 张照片加入相簿“Best”")
        #expect(store.perform(.toggleAlbum(id)) && store.photoAlbums[0].photos == [ids[0]])
        library.undo()
        library.undo()
        #expect(store.photoAlbums[0].photos == [ids[0], ids[1]])

        library.platform.answers = ["Renamed"]
        await store.selectPhotoAlbum(id)
        #expect(store.perform(.renameAlbum) && store.photoAlbums[0].name == "Renamed")
        // Taking one out selects its neighbour and leaves the photo alone.
        await store.selectAsset(ids[0])
        #expect(store.perform(.removeFromAlbum))
        #expect(names(store) == "B" && store.selectedAssetID == ids[1])
        library.platform.answers = [""]
        #expect(store.perform(.deleteAlbum))
        try await wait { store.photoAlbums.isEmpty && store.selectedSection == .allPhotos }
        #expect(store.rolls.map { $0.assets.map(\.id) } == [ids] && store.rolls[0].assets.allSatisfy { $0.trashedAt == nil })
        library.undo()
        #expect(store.photoAlbums.map(\.photos) == [[ids[1]]])
        for _ in 0..<3 { library.undo() }
        #expect(store.photoAlbums.isEmpty && store.selectedPhotoAlbum == nil && !library.history.canUndo)
        store.perform(.redo)
        #expect(store.photoAlbums.map(\.name) == ["Best"])
    }

    @Test func theTrashKeepsThePlaceAndCopiesFollowTheirOriginal() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store, id = try await opened(library)
        #expect(names(store) == "ABC")
        await store.selectAsset(store.filteredAssets[1].id)
        #expect(store.perform(.trash))
        #expect(names(store) == "AC" && store.photoAlbums[0].photos.count == 3)
        library.undo()
        #expect(names(store) == "ABC")
        await store.selectAsset(store.filteredAssets[0].id)
        #expect(store.perform(.virtualCopy))
        try await library.settle()
        #expect(store.filteredAssets.map { String($0.filename.prefix(1)) } == ["A", "A", "B", "C"] && store.photoAlbums[0].photos.count == 4)
        library.undo()
        #expect(store.photoAlbums.first { $0.id == id }?.photos.count == 3 && names(store) == "ABC")
        // Outside the album a copy is a photo of its own.
        await store.selectSection(.allPhotos)
        await store.selectAsset(store.filteredAssets[0].id)
        #expect(store.perform(.virtualCopy) && store.photoAlbums[0].photos.count == 3)
    }

    @Test func theOrderIsChangedStepByStepPastWhatIsHidden() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"]) { $0[1].rating = 5; $0[3].rating = 5 }
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        #expect(!store.canPerform(.arrange(.later)) && store.arrangeRefusal?.text == "打开自建的相簿后才能排列照片")
        await store.createPhotoAlbum(named: "", photos: ids)
        #expect(store.photoAlbums[0].name == "相簿 1")
        await store.selectAsset(ids[0])
        #expect(store.perform(.arrange(.earlier)) && store.statusNotice.text == "已经排在最前")
        #expect(store.perform(.arrange(.later)) && names(store) == "BACD")
        #expect(store.perform(.arrange(.later)) && names(store) == "BCAD")
        library.undo()
        #expect(names(store) == "ABCD")
        #expect(store.perform(.arrange(.last)) && names(store) == "BCDA")
        #expect(store.perform(.arrange(.first)) && names(store) == "ABCD")
        store.arrange([ids[2], ids[3]], at: ids[0], after: false)
        #expect(names(store) == "CDAB")
        // Only B and D are on screen: B goes in front of D, not of A.
        store.libraryFilter.minimumRating = 5
        await store.selectAsset(ids[1])
        #expect(names(store) == "DB" && store.perform(.arrange(.earlier)) && names(store) == "BD")
        store.libraryFilter.minimumRating = 0
        #expect(names(store) == "CBDA")
        // Another sorting looks at the album and leaves its order alone.
        store.sort(by: .filenameAscending)
        #expect(names(store) == "ABCD" && !store.canPerform(.arrange(.first)))
        store.arrange([ids[0]], at: nil, after: true)
        #expect(store.statusNotice.text == "先把照片排序改为“自定顺序”")
        store.sort(by: nil)
        #expect(names(store) == "CBDA" && store.showsAlbumOrder)
        await store.selectSection(.allPhotos)
        #expect(names(store) == "ABCD" && !store.showsAlbumOrder)
    }

    @Test func aPhotoDroppedOnARollMovesAndAsksOnlyIfSomethingChanges() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store, id = try await opened(library), ids = store.rolls[0].assets.map(\.id), first = store.rolls[0].id
        let second = FilmRoll(name: "Second", sourceFolder: library.root)
        store.rolls.append(second)
        #expect(store.photosDragged(from: ids[3]) == [ids[3]])
        await store.movePhotos([ids[0]], toRoll: first)
        #expect(store.statusNotice.text == "照片已经在“测试”里" && store.moveDraft == nil)
        await store.movePhotos([ids[0], ids[1]], toRoll: second.id)
        #expect(store.moveDraft == nil && store.rolls.map(\.assets.count) == [2, 2])
        // The album does not mind which roll holds its photos.
        #expect(store.photos(in: store.photoAlbums[0]).map(\.id) == Array(ids.prefix(3)) && store.selectedPhotoAlbum?.id == id)
        library.undo()
        #expect(store.rolls.map(\.assets.count) == [4, 0])
        // Another flat field would change the picture, so that is asked.
        store.rolls[1].flatFieldProfile = try await library.engine.makeFlatFieldProfile(from: library.root.appendingPathComponent("D.png"))
        store.rolls[0].flatFieldProfile = nil
        await store.movePhotos([ids[0]], toRoll: second.id)
        #expect(store.moveDraft?.warnings == [MoveWarning(kind: .flatField, count: 1)] && store.rolls.map(\.assets.count) == [4, 0])
        store.closeMove()
        #expect(store.moveDraft == nil && store.rolls.map(\.assets.count) == [4, 0])
    }

    @Test func albumsSurviveARestartAndABackup() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let id = try await opened(library), saved = library.store.photoAlbums
        let url = library.root.appendingPathComponent("photo-albums.json")
        try await wait { (try? JSONDecoder().decode(PhotoAlbumDocument.self, from: Data(contentsOf: url)))?.albums == saved }
        let again = try await DarkroomLibrary(root: library.root)
        #expect(again.store.photoAlbums == saved)
        await again.store.selectPhotoAlbum(id)
        #expect(names(again.store) == "ABC")

        // A file from a newer JNL is left alone, and so are the albums in it.
        let newer = Data(#"{"schemaVersion":9,"albums":[]}"#.utf8)
        try newer.write(to: url)
        let later = try await DarkroomLibrary(root: library.root)
        #expect(later.store.photoAlbums.isEmpty && !later.store.canEditPhotoAlbums && !later.store.canPerform(.newPhotoAlbum))
        await later.store.createPhotoAlbum(named: "Lost")
        #expect(later.store.photoAlbums.isEmpty)
        #expect(try Data(contentsOf: url) == newer)
    }

    @Test func aDragThatComesBackMakesNoFiles() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, id = store.rolls[0].assets[0].id
        store.mutateAsset(id) { $0.markDeveloped() }
        await library.engine.holdExports(true)
        store.dragOutWhenOutside(id)
        #expect(store.shareTask == nil)
        library.platform.isPointerOutside = true
        store.dragOutWhenOutside(id)
        #expect(store.shareTask != nil)
        library.platform.isPointerOutside = false
        store.returnDragOut()
        #expect(store.shareTask == nil && store.sharePreparation == nil)
        await library.engine.holdExports(false)
        #expect(library.platform.dragged.isEmpty)
    }
}
