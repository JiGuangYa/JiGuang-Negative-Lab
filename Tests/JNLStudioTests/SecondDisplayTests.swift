import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct SecondDisplayTests {
    private static let desk = ConnectedDisplay(id: "desk", name: "Desk", hasWorkspace: true)
    private static let wall = ConnectedDisplay(id: "wall", name: "Wall", hasWorkspace: false)
    private static let side = ConnectedDisplay(id: "side", name: "Side", hasWorkspace: false)

    private func library(_ displays: [ConnectedDisplay] = [desk, wall, side],
                         names: [String] = ["A.png", "B.png", "C.png"]) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(names)
        library.platform.displays = displays
        library.platform.displaysChanged?()
        return library
    }

    @Test func aSingleDisplayGivesTheReason() async throws {
        let library = try await library([Self.desk])
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.secondDisplay) && !store.canPerform(.secondDisplayContent(.lightbox)))
        #expect(store.refusal(of: .secondDisplay)?.text == "连接另一台显示器后才能使用")
        #expect(store.perform(.secondDisplay, source: .keyboard) && store.secondDisplay == nil)
        #expect(store.statusNotice.text == "连接另一台显示器后才能使用")
        // The display with the workspace is not offered.
        #expect(!store.canPerform(.secondDisplayOn("desk")))
    }

    @Test func itFollowsTheSelectionOrStaysOnALockedPhoto() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, ids = store.filteredAssets.map(\.id)
        store.selectAssetWithoutWaiting(ids[0])
        #expect(!store.canPerform(.secondDisplayLock) && store.secondDisplayPhotos.isEmpty)
        #expect(store.perform(.secondDisplay) && library.platform.secondDisplay == "wall")
        #expect(store.secondDisplayPhotos == [ids[0]])
        store.selectAssetWithoutWaiting(ids[1])
        #expect(store.secondDisplayPhotos == [ids[1]])

        #expect(store.perform(.secondDisplayLock) && store.isOn(.secondDisplayLock) == true)
        store.selectAssetWithoutWaiting(ids[2])
        #expect(store.secondDisplayPhotos == [ids[1]])
        // A locked photo that goes to the trash does not stay on the wall.
        store.selectAssetWithoutWaiting(ids[1])
        store.moveSelectionToTrash()
        #expect(store.secondDisplayLock == nil && !store.secondDisplayPhotos.contains(ids[1]))
        #expect(store.perform(.secondDisplay) && library.platform.secondDisplay == nil && store.secondDisplayPhotos.isEmpty)
    }

    @Test func lockingUsesTheCurrentSelectionWithoutAnOptionalChainCrash() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.selectAssetWithoutWaiting(store.filteredAssets[0].id)
        #expect(store.perform(.secondDisplay))
        #expect(store.perform(.secondDisplayLock))
        #expect(store.secondDisplayLock?.id == store.selectedAssetID)
        #expect(store.perform(.secondDisplayLock))
        #expect(store.secondDisplayLock == nil)
    }

    @Test func theLightboxShowsSeveralPhotosAndTheWorkspaceDecidesTheSides() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, ids = store.filteredAssets.map(\.id)
        store.selectAllVisible()
        #expect(store.perform(.secondDisplay) && store.secondDisplayPhotos.count == 1)
        #expect(store.perform(.secondDisplayContent(.lightbox)) && store.secondDisplayPhotos == ids)
        #expect(store.isOn(.secondDisplayContent(.lightbox)) == true && store.isOn(.secondDisplayContent(.photo)) == false)

        store.selectAssetWithoutWaiting(ids[0])
        #expect(store.secondDisplaySides == [.original, nil])
        store.comparison = PreviewComparison(layout: .sideBySide, reference: .photo(ids[2]))
        #expect(store.secondDisplaySides == [nil, .photo(ids[2])])
        store.comparison?.isSwapped = true
        #expect(store.secondDisplaySides == [.photo(ids[2]), nil])
        // The comparison is one of the selected photo, not of the locked one.
        #expect(store.perform(.secondDisplayLock) && store.secondDisplaySides == [.original, nil])
        // Looking at another display changes nothing that could be undone.
        #expect(!store.canPerform(.undo))
    }

    @Test func itLeavesWithItsDisplayAndRemembersIt() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        #expect(store.perform(.secondDisplayOn("side")) && library.platform.secondDisplay == "side")
        #expect(store.perform(.secondDisplayContent(.comparison)))

        library.platform.displays = [Self.desk, Self.wall]
        library.platform.displaysChanged?()
        #expect(store.secondDisplay == nil && library.platform.secondDisplay == nil)
        #expect(store.statusNotice.text == "第二显示器已断开，照片窗口已关闭")
        // The system reports one change several times. The photo waits for its
        // own display and does not go to the next one.
        library.platform.displaysChanged?()
        #expect(store.secondDisplay == nil && library.platform.secondDisplay == nil)
        library.platform.displays = [Self.desk, Self.wall, Self.side]
        library.platform.displaysChanged?()
        #expect(store.secondDisplay?.displayID == "side" && library.platform.secondDisplay == "side")
        store.closeSecondDisplay()
        #expect(store.perform(.secondDisplay) && library.platform.secondDisplay == "side")

        let stored = LibraryStore.storedSecondDisplaySettings(library.platform.defaults)
        #expect(stored.displayID == "side" && stored.content == .comparison && stored.enabled)
        library.platform.defaults.set(Data(#"{"content":"hologram"}"#.utf8), forKey: LibraryStore.secondDisplayDefaultsKey)
        #expect(LibraryStore.storedSecondDisplaySettings(library.platform.defaults) == SecondDisplaySettings())
    }

    @Test func theWorkspaceNeverEndsUpBeneathThePhoto() async throws {
        let library = try await library([Self.desk, Self.wall])
        defer { library.close() }
        let store = library.store
        store.perform(.secondDisplay)
        library.platform.displays = [ConnectedDisplay(id: "desk", name: "Desk", hasWorkspace: false),
                                     ConnectedDisplay(id: "wall", name: "Wall", hasWorkspace: true)]
        library.platform.displaysChanged?()
        #expect(store.secondDisplay?.displayID == "desk" && library.platform.secondDisplay == "desk")
    }

    @Test func theMenuListsDisplaysOnlyWhenThereIsAChoice() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        let rows: [[StudioMenu.Item]] = [[.choices(.displays)]]
        #expect(store.rows(rows) == [[.command(.secondDisplayOn("wall")), .command(.secondDisplayOn("side"))]])
        #expect(store.isOn(.secondDisplayOn("wall")) == true && store.title(for: .secondDisplayOn("side")) == "Side")
        library.platform.displays = [Self.desk, Self.wall]
        library.platform.displaysChanged?()
        #expect(store.rows(rows).isEmpty)
    }

    @Test func theStartOpensOnlyTheRememberedDisplay() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.restoreSecondDisplay()
        #expect(store.secondDisplay == nil)
        store.perform(.secondDisplayOn("side"))
        store.endSecondDisplay()
        library.platform.displays = [Self.desk, Self.wall]
        library.platform.displaysChanged?()
        store.restoreSecondDisplay()
        #expect(store.secondDisplay == nil && store.secondDisplaySettings.enabled)
        library.platform.displays = [Self.desk, Self.wall, Self.side]
        library.platform.displaysChanged?()
        #expect(store.secondDisplay?.displayID == "side")
        // Closed by hand it stays closed.
        store.closeSecondDisplay()
        library.platform.displaysChanged?()
        #expect(store.secondDisplay == nil)
    }
}
