import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct PlacesTests {
    private func library() async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        let url = library.root.appendingPathComponent("D.png")
        try Data("fixture D".utf8).write(to: url)
        library.store.rolls.append(FilmRoll(name: "Second", assets: [FilmAsset(url: url, isConverted: true)]))
        return library
    }

    private func restarted(_ library: DarkroomLibrary) async -> LibraryStore {
        _ = library.store.flushPendingSave()
        let store = LibraryStore(platform: library.platform, makeEngine: { library.engine })
        await store.startup?.value
        await store.awaitPreview()
        // It shares the preferences with the next one, which reads them later.
        store.placeTask?.cancel()
        return store
    }

    @Test func everyCollectionGoesOnWhereItWas() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        let (first, second) = (store.rolls[0].id, store.rolls[1].id)
        let ids = store.rolls[0].assets.map(\.id)
        await store.selectAsset(ids[1])
        await store.selectRoll(second)
        await store.selectSection(.allPhotos)
        #expect(store.selectedAssetID == ids[0])
        await store.selectAsset(ids[2])
        await store.selectRoll(first)
        #expect(store.selectedAssetID == ids[1] && store.selectedAssetIDs == [ids[1]])
        await store.selectSection(.allPhotos)
        #expect(store.selectedAssetID == ids[2])
        // Clicking the open roll again stays on the photo.
        await store.selectRoll(first)
        await store.selectRoll(first)
        #expect(store.selectedAssetID == ids[1])
        // Commands that name a photo, or treat the whole roll, still decide.
        await store.selectRoll(first, showing: ids[2])
        #expect(store.selectedAssetID == ids[2])
        await store.exportRoll(first)
        #expect(store.selectedAssetIDs == Set(ids) && store.selectedAssetID == ids[0])
    }

    @Test func aPhotoLeadsToItsRoll() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        let (first, second) = (store.rolls[0].id, store.rolls[1].id)
        let photo = store.rolls[0].assets[1].id, other = store.rolls[1].assets[0].id
        #expect(!store.canPerform(.goToRoll))
        #expect(store.refusal(of: .goToRoll)?.parts.first?.key == "studio.alreadyInRoll")
        #expect(store.canPerform(.goToRoll, source: .photo(other)))
        #expect(store.rollName(besides: store.asset(withID: photo)!) == nil)

        await store.selectSection(.allPhotos)
        store.searchText = "B"
        await store.selectAsset(photo)
        #expect(store.rollName(besides: store.asset(withID: photo)!) == "测试")
        #expect(store.assetDescription(store.asset(withID: photo)!, index: 0).contains("测试"))
        // Several photos: the one in view decides.
        store.selectedAssetIDs = [photo, other]
        #expect(store.perform(.goToRoll))
        while store.selectedSection != .roll { await Task.yield() }
        await store.awaitPreview()
        #expect(store.selectedRollID == first && store.selectedAssetID == photo && store.selectedAssetIDs == [photo])
        #expect(store.searchText.isEmpty)

        // A filter that shows the photo stays; one that hides it goes.
        await store.selectRoll(second)
        store.rolls[0].assets[1].rating = 3
        store.libraryFilter.minimumRating = 3
        await store.selectSection(.allPhotos)
        store.goToRoll(of: photo)
        while store.selectedSection != .roll { await Task.yield() }
        #expect(store.libraryFilter.minimumRating == 3 && store.selectedAssetID == photo)
        store.goToRoll(of: other)
        while store.selectedRollID != second { await Task.yield() }
        #expect(!store.libraryFilter.isActive && store.selectedAssetID == other)

        await store.selectSection(.trash)
        #expect(!store.canPerform(.goToRoll, source: .photo(photo)))
        // The roll goes on with the photo it was opened on.
        await store.selectRoll(first)
        #expect(store.selectedAssetID == photo)
    }

    @Test func photosOfRollsWithTheSameNameStayTogether() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.rolls[1].name = store.rolls[0].name
        func photo(_ name: String, _ number: String? = nil) -> FilmAsset {
            var asset = FilmAsset(url: library.root.appendingPathComponent(name))
            if let number { asset.record = FrameRecord(); asset.record?.number = number }
            return asset
        }
        let master = photo("DSC0001.png", "2")
        var copy = photo("DSC0001.png", "2")
        copy.copyOf = master.id
        copy.copyIndex = 1
        store.rolls[0].assets = [master, photo("DSC0002.png", "1"), copy]
        store.rolls[1].assets = [photo("DSC0001.png"), photo("DSC0002.png")]
        await store.selectSection(.allPhotos)
        store.sortOrder = .frameNumber
        let expected = [store.rolls[0].assets[1], master, copy].map(\.id) + store.rolls[1].assets.map(\.id)
        #expect(store.filteredAssets.map(\.id) == expected)
    }

    @Test func aPhotoThatIsHiddenOrGoneGivesWayToTheFirst() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        let first = store.rolls[0].id, ids = store.rolls[0].assets.map(\.id)
        store.rolls[0].assets[2].rating = 5
        await store.selectAsset(ids[1])
        await store.selectSection(.allPhotos)
        store.libraryFilter.minimumRating = 5
        await store.selectRoll(first)
        #expect(store.selectedAssetID == ids[2])
        store.libraryFilter.minimumRating = 0
        await store.selectSection(.allPhotos)
        store.rolls[0].assets.removeAll { $0.id == ids[2] }
        await store.selectRoll(first)
        #expect(store.selectedAssetID == ids[0])
    }

    @Test func aRestartOpensTheLastPlaceButNeverTheTrash() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        let ids = store.rolls[0].assets.map(\.id), file = library.root.appendingPathComponent("library.json")
        await store.selectSection(.allPhotos)
        await store.selectAsset(ids[2])
        await store.awaitPreview()
        // The first look at a photo may save its analysis, the place never.
        _ = store.flushPendingSave()
        let written = try Data(contentsOf: file)
        store.rememberPlace()
        #expect(try Data(contentsOf: file) == written)
        var again = await restarted(library)
        #expect(again.selectedSection == .allPhotos && again.selectedAssetID == ids[2])

        await store.selectRoll(store.rolls[0].id)
        await store.selectAsset(ids[1])
        store.moveSelectionToTrash()
        await store.selectSection(.trash)
        again = await restarted(library)
        #expect(again.selectedSection == .roll && again.selectedRollID == store.rolls[0].id)
        #expect(again.selectedAssetID == ids[2])

        // A section that has become empty.
        library.platform.defaults.set("favorites", forKey: LibraryStore.collectionDefaultsKey)
        again = await restarted(library)
        #expect(again.selectedSection == .roll && again.selectedAssetID != nil)
    }

    @Test func onlyRecentPlacesAreKept() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, defaults = library.platform.defaults
        store.places = (0..<LibraryStore.placeLimit).map { .init(collection: "roll \($0)", photo: UUID()) }
        await store.selectRoll(store.rolls[1].id)
        store.rememberPlace()
        let stored = LibraryStore.storedPlaces(defaults)
        #expect(stored.count == LibraryStore.placeLimit && stored.last?.photo == store.rolls[1].assets[0].id)
        #expect(!stored.contains { $0.collection == "roll 0" })
        defaults.set(["", "x", "nonsense roll"], forKey: LibraryStore.placesDefaultsKey)
        #expect(LibraryStore.storedPlaces(defaults).isEmpty)
    }
}
