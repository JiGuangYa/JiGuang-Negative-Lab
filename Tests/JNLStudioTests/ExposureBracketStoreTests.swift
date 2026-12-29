import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct ExposureBracketStoreTests {
    @Test("selection previews identities and keeps the operation reversible")
    func draftAndRefusal() async throws {
        let library = try await DarkroomLibrary(["A.dng", "B.dng", "C.dng"])
        defer { library.close() }
        let store = library.store
        let ids = store.rolls[0].assets.prefix(2).map(\.id)
        store.selectedAssetID = ids[0]
        store.selectedAssetIDs = Set(ids)
        #expect(store.exposureBracketRefusal == nil)
        #expect(store.canPerform(.exposureBracket))
        store.reviewExposureBracket()
        let draft = try #require(store.exposureBracketDraft)
        #expect(draft.ids == ids && draft.names == ["A.dng", "B.dng"])
        store.closeExposureBracket()
        #expect(store.exposureBracketDraft == nil)
        store.selectedAssetIDs = [ids[0]]
        #expect(store.exposureBracketRefusal?.text.contains("两张或三张") == true)
    }
}
