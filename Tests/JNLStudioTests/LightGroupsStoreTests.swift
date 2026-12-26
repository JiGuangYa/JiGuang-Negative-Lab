import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// The second view of the consistency panel.
@Suite(.serialized)
@MainActor
struct LightGroupsStoreTests {
    /// Frames 5 to 8 were taken under a lamp: the red layer is much denser.
    private static func scan(lamp: Bool) -> DensityStatistics {
        func lit(_ red: Double, _ green: Double, _ blue: Double) -> RGBValue {
            RGBValue(red: 0.5 * pow(10, -red), green: 0.3 * pow(10, -green), blue: 0.2 * pow(10, -blue))
        }
        return DensityStatistics(
            filmBaseLinear: lit(0, 0, 0), maximumDensityLinear: lamp ? lit(1.65, 1.4, 1.15) : lit(1.4, 1.4, 1.4),
            apertureSampleCount: 1_000, filmBaseSampleCount: 200, filmBaseSource: .filmBorder, apertureHighlightLinear: lit(0.3, 0.3, 0.3)
        )
    }

    private func library(_ count: Int = 9) async throws -> DarkroomLibrary {
        try await DarkroomLibrary((1...count).map { "F\($0).png" }) { assets in
            for index in assets.indices {
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = Self.scan(lamp: (4...7).contains(index))
                assets[index].filmAnalysis = analysis
            }
        }
    }

    @Test func aGroupIsSelectedAndMatchedToThePhotoInView() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, photos = store.rolls[0].assets
        let before = photos.map(\.adjustments)
        #expect(store.canPerform(.lightGroups) && store.isOn(.lightGroups) == false)
        store.perform(.lightGroups)
        #expect(store.showsConsistency && store.isOn(.lightGroups) == true)
        let lights = try #require(store.consistency?.lights)
        #expect(lights.groups.map(\.spans) == [["1–4", "9"], ["5–8"]])
        #expect(lights.groups[1].tendencies.contains(.warm) && lights.ungrouped == 0)
        #expect(store.lightNote?.text == "2 组光线相近的画格")
        #expect(store.selectedLightGroup == nil && store.lightMatchRefusal != nil)
        // The photo in view stays the reference when it is one of them.
        await store.selectAsset(photos[6].id)
        store.selectLightGroup(1)
        #expect(store.selectedAssetIDs == Set(photos[4...7].map(\.id)) && store.selectedAssetID == photos[6].id)
        #expect(store.selectedLightGroup == 1 && store.lightMatchRefusal == nil)
        store.matchLightGroup()
        #expect(store.match?.reference == photos[6].id && store.match?.brightness == false && store.match?.frames.count == 3)
        store.endMatch()
        #expect(lights.groups[0].frames == "第 1–4、9 格" && lights.groups[0].count == "5 张")
        // Looking at the groups changes nothing.
        #expect(store.rolls[0].assets.map(\.adjustments) == before)
        store.selectLightGroup(7)
        #expect(store.selectedLightGroup == 1)
        store.perform(.lightGroups)
        #expect(store.showsConsistency && store.consistency?.lights == nil)
        store.endConsistency()
        #expect(!store.showsLightGroups)
    }

    @Test func aShortRollIsExplained() async throws {
        let library = try await library(4)
        defer { library.close() }
        let store = library.store
        store.perform(.lightGroups)
        #expect(store.consistency?.lights?.groups.isEmpty == true)
        #expect(store.lightNote?.parts.first?.key == "consistency.groups.tooFew")
    }

    @Test func wordsForAGroup() {
        #expect(LightGroup.letter(0) == "A" && LightGroup.letter(25) == "Z" && LightGroup.letter(26) == "27")
    }
}
