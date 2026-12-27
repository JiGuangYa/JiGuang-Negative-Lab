import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct FilmEdgeStoreTests {
    @Test func choiceChangesEligibleSelectionInOneUndoAndSkipsSlidesAndLockedPhotos() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "Slide.png", "Locked.png"]) { assets in
            for index in assets.indices { assets[index].isConverted = true }
            assets[2].isSlide = true
            assets[3].isLocked = true
        }
        defer { library.close() }
        let store = library.store
        await store.selectAsset(store.rolls[0].assets[0].id)
        await store.selectAsset(store.rolls[0].assets[1].id, mode: .toggle)
        await store.selectAsset(store.rolls[0].assets[2].id, mode: .toggle)
        await store.selectAsset(store.rolls[0].assets[3].id, mode: .toggle)
        // Toggle the eligible primary off and back on to make it the focused photo.
        await store.selectAsset(store.rolls[0].assets[0].id, mode: .toggle)
        await store.selectAsset(store.rolls[0].assets[0].id, mode: .toggle)
        store.setFilmEdgeChoice(.roll)
        #expect(store.rolls[0].assets[0].adjustments.resolvedFilmEdgeChoice == .roll)
        #expect(store.rolls[0].assets[1].adjustments.resolvedFilmEdgeChoice == .roll)
        #expect(store.rolls[0].assets[2].adjustments.resolvedFilmEdgeChoice != .roll)
        #expect(store.rolls[0].assets[3].adjustments.resolvedFilmEdgeChoice != .roll)
        #expect(store.editHistory.count == 1)
        store.perform(.undo)
        #expect(store.rolls[0].assets.allSatisfy { $0.adjustments.resolvedFilmEdgeChoice != .roll })
    }
}
