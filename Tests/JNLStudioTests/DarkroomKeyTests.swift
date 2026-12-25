import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// The settings of the photo that was developed last, on the next ones.
@Suite(.serialized)
@MainActor
struct ReuseTests {
    private func select(_ store: LibraryStore, _ index: Int, _ mode: AssetSelectionMode = .single) async {
        await store.selectAsset(store.filteredAssets[index].id, mode: mode)
    }

    @Test func theLastChangeCountsNotTheLastLook() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"]) {
            $0[3].adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape, rect: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        }
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.reuse) && store.routeShortcut("v"))
        #expect(store.statusNotice.parts.first?.key == "studio.reuseNothing")

        store.setExposure(0.7)
        store.setTemperature(300)
        store.rotateSelection(clockwise: true)
        #expect(!store.canPerform(.reuse) && store.routeShortcut("v"))
        #expect(store.statusNotice.parts.first?.key == "studio.reuseItself")
        // Only looked at, and only turned.
        await select(store, 1)
        store.rotateSelection(clockwise: true)
        store.copyAdjustments()
        await select(store, 2)
        await select(store, 3, .toggle)
        #expect(store.title(for: .reuse).contains("A.png"))
        let steps = store.editPosition, clipboard = store.adjustmentClipboard
        #expect(store.routeShortcut("v"))
        for index in [2, 3] {
            let values = store.filteredAssets[index].adjustments
            #expect(values.exposure == 0.7 && values.temperature == 300)
            #expect((values.rotationQuarterTurns ?? 0) == 0, "the frame stays")
        }
        #expect(store.filteredAssets[3].adjustments.crop?.rect.width == 0.5)
        #expect(store.adjustmentClipboard == clipboard && store.editPosition == steps + 1)
        // The next frame still follows A.
        await select(store, 1)
        #expect(store.lastDevelopedPhoto?.filename == "A.png" && store.canPerform(.reuse))
        store.perform(.undo)
        #expect([2, 3].allSatisfy { store.filteredAssets[$0].adjustments.exposure == FilmAdjustments().exposure })
        try await library.settle()
    }

    @Test func aResetPhotoOrOneInTheTrashIsNoSource() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.setContrast(0.2)
        await select(store, 1)
        #expect(store.canPerform(.reuse))
        await select(store, 0)
        store.perform(.reset)
        await select(store, 1)
        #expect(!store.canPerform(.reuse))
        await select(store, 0)
        store.setContrast(0.1)
        store.perform(.trash)
        #expect(store.lastDevelopedPhoto == nil && !store.canPerform(.reuse))
        try await library.settle()
    }

    @Test func fromTheMenuOfAPhotoThatIsNotSelected() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[1].isConverted = false }
        defer { library.close() }
        let store = library.store, other = store.filteredAssets[1].id, source = store.filteredAssets[0].id
        store.setTint(12)
        #expect(!store.canPerform(.reuse, source: .photo(source)) && store.canPerform(.reuse, source: .photo(other)))
        #expect(store.perform(.reuse, source: .photo(other)))
        #expect(store.asset(id: other)?.adjustments.tint == 12 && store.asset(id: other)?.isConverted == true)
        try await library.settle()
    }
}
