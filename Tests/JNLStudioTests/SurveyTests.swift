import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct SurveyTests {
    @Test func surveyMarksOnlyTheFocusedPhotoAndRestoresRemainingSelection() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.survey))
        store.selectAllVisible()
        let ids = store.filteredAssets.map(\.id)
        #expect(store.perform(.survey))
        #expect(store.lightbox?.isSurvey == true && store.lightboxPhotos == ids)
        store.selectSurveyPhoto(ids[2])
        #expect(store.routeShortcut("5"))
        #expect(store.routeShortcut("6"))
        #expect(store.asset(id: ids[2])?.rating == 5 && store.asset(id: ids[2])?.colorLabel == 1)
        #expect(store.asset(id: ids[0])?.rating == 0)
        store.removeSurveyPhoto(ids[2])
        #expect(store.selectedAssetID == ids[3] && store.trashCount == 0)
        #expect(store.routeShortcut("delete"))
        #expect(store.lightboxPhotos == Array(ids.prefix(2)) && store.trashCount == 1)
        #expect(store.routeShortcut("escape"))
        #expect(store.lightbox == nil && store.selectedAssetIDs == Set(ids.prefix(2)))
    }

    @Test func surveyLimitsTheSelectionToNine() async throws {
        let library = try await DarkroomLibrary((0..<10).map { "\($0).png" })
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        #expect(!store.canSurvey)
        store.selectAssetWithoutWaiting(store.filteredAssets[0].id, mode: .toggle)
        #expect(store.perform(.survey))
        #expect(store.lightboxPhotos.count == 9)
    }
}
