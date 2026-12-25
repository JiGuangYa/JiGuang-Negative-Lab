import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<4000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

/// Reversal film: a positive that is developed, counted and exported, but
/// never inverted.
@Suite(.serialized)
@MainActor
struct SlideTests {
    @Test func aSlideCountsAsDevelopedAndKeepsTheSettingsOfTheNegative() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.setExposure(1.2)
        store.setCropAspect(.square)
        store.perform(.finishEditing)
        try await library.settle()
        let negative = library.asset
        #expect(negative.isConverted && store.isOn(.treatAsNegative) == true && !store.canPerform(.treatAsNegative))
        store.perform(.treatAsSlide)
        #expect(store.statusNotice.parts.first?.key == "studio.slideOne")
        try await library.settle()
        #expect(library.asset.isSlide == true && !library.asset.isConverted && library.asset.isDeveloped)
        #expect(library.asset.adjustments.exposure == 0 && library.asset.adjustments.gamma == 1)
        #expect(library.asset.filmAnalysis == nil && library.asset.adjustments.crop != nil, "the crop belongs to the photo")
        #expect(store.isOn(.treatAsSlide) == true && !store.canPerform(.treatAsSlide))
        #expect(!store.canPerform(.convert) && !store.canPerform(.fitFrame) && store.canPerform(.crop))
        #expect(store.canPerform(.neutralBalance) && store.canPerform(.addMask) && store.canPerform(.shareRecipe))
        #expect(store.refusal(of: .convert)?.parts.first?.key == "studio.notForSlides")
        #expect(store.assetDescription(library.asset, index: 0).contains("反转片"))
        // Each kind keeps its own look.
        store.setExposure(-0.5)
        store.perform(.treatAsNegative)
        #expect(library.asset.adjustments == negative.adjustments && library.asset.isConverted)
        #expect(library.asset.isSlide == nil)
        store.perform(.treatAsSlide)
        #expect(library.asset.adjustments.exposure == -0.5)
        store.perform(.reset)
        #expect(library.asset.isSlide == true && library.asset.adjustments.exposure == 0 && library.asset.adjustments.gamma == 1)
    }

    @Test func theSelectionIsOneStepAndTheFileStaysReadable() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { $0[2].isConverted = false }
        defer { library.close() }
        let store = library.store
        store.perform(.selectAll)
        let before = store.rolls
        store.perform(.treatAsSlide)
        #expect(store.rolls[0].assets.allSatisfy { $0.isSlide == true } && store.rolls[0].isSlide == nil)
        #expect(store.statusNotice.parts.first?.key == "studio.slideCount")
        #expect(try library.saved().allSatisfy { $0.isSlide == true && !$0.isConverted })
        library.undo()
        #expect(store.rolls.map(\.assets) == before.map(\.assets))
        // Nothing of the new kind is written for a library without slides.
        _ = try library.saved()
        let text = try String(contentsOf: library.root.appendingPathComponent("library.json"), encoding: .utf8)
        #expect(!text.contains("isSlide") && !text.contains("otherDevelopment"))
    }

    @Test func copiesOfAPhotoAreTheSameFilm() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.perform(.virtualCopy)
        let family = store.copyFamily(of: library.asset)
        #expect(family.count == 2)
        store.perform(.treatAsSlide)
        #expect(store.rolls[0].assets.filter { $0.isSlide == true }.count == 2)
        #expect(store.rolls[0].assets.first { $0.filename == "B.png" }?.isSlide == nil)
        library.undo()
        #expect(store.rolls[0].assets.allSatisfy { $0.isSlide == nil })
    }

    @Test func theKindOfFilmCountsForExportsAndNewRolls() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store, roll = store.rolls[0].id
        store.perform(.treatAsSlide, source: .roll(roll))
        try await library.export(store.allAssets)
        #expect(library.state(0) == .current && library.state(1) == .current)

        // The new roll goes on with the film of the old one.
        #expect(store.perform(.splitRoll, source: .photo(store.filteredAssets[1].id)))
        await store.applyMove()
        #expect(store.rolls.count == 2 && store.rolls.allSatisfy { $0.isSlide == true && $0.assets.allSatisfy { $0.isSlide == true } })
        #expect(store.allAssets.allSatisfy { store.exportState(of: $0) == .current })

        store.perform(.treatAsNegative, source: .roll(roll))
        #expect(library.state(0) == .changed && library.state(1) == .current)
    }

    @Test func aRollOfSlidesLeavesTheBatchAndTheCounts() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { assets in
            for index in assets.indices { assets[index].isConverted = false }
        }
        defer { library.close() }
        let store = library.store, roll = store.rolls[0].id
        #expect(store.canPerform(.convertRoll, source: .roll(roll)) && store.exportScope(of: store.allAssets).ready.isEmpty)
        store.perform(.treatAsSlide)
        #expect(store.exportScope(of: store.allAssets).ready.map(\.id) == [store.selectedAssetID], "one slide can be exported")
        var pending = LibraryFilter()
        pending.developmentState = .unconverted
        #expect(store.filteredAssets.filter { pending.matches($0) }.count == 2)
        store.startBatchConversion()
        try await waitUntil { !store.isBatchRunning && store.statusNotice.parts.first?.key == "studio.converted" }
        #expect(store.statusNotice.parts.last?.key == "studio.skippedSlides" && store.statusNotice.parts.last?.arguments == ["1"])
        #expect(store.rolls[0].assets.filter(\.isConverted).count == 2)
        store.perform(.treatAsSlide, source: .roll(roll))
        #expect(store.rolls[0].isSlide == true && store.rolls[0].assets.allSatisfy { $0.isSlide == true && !$0.isConverted })
        #expect(store.isOn(.treatAsSlide, source: .roll(roll)) == true)
        #expect(!store.canPerform(.convertRoll, source: .roll(roll)) && !store.canPerform(.consistency, source: .roll(roll)))
        store.startBatchConversion()
        #expect(!store.isBatchRunning && store.statusNotice.parts.map(\.key) == ["studio.nonePending", "studio.skippedSlides"])
        library.undo()
        #expect(store.rolls[0].isSlide == nil && store.rolls[0].assets.filter(\.isConverted).count == 2)
    }

    @Test func photosAddedToARollOfSlidesAreSlides() throws {
        var roll = FilmRoll(name: "Ektachrome", assets: [])
        roll.isSlide = true
        roll.appendImportedSources([FilmAsset(url: URL(fileURLWithPath: "/scan/new.tif"))])
        #expect(roll.assets[0].isSlide == true && roll.assets[0].adjustments == .neutral && roll.assets[0].otherDevelopment == nil)
        #expect(!roll.assets[0].isEdited)
        let decoded = try JSONDecoder().decode(FilmRoll.self, from: JSONEncoder().encode(roll))
        #expect(decoded == roll)
    }

    @Test func aTurnedCropComesBackWhereItWas() throws {
        let start = FrameCrop(aspect: .free, rect: NormalizedRect(x: 0.2, y: 0.25, width: 0.5, height: 0.4))
        var photo = FilmAsset(url: URL(fileURLWithPath: "/scan/a.tif"), isConverted: true)
        photo.filmAnalysis = .fallback
        photo.filmAnalysis?.aperture = NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        photo.adjustments.crop = start
        let before = photo
        photo.treatAsSlide(true, aspect: 1.5)
        #expect(photo.adjustments.crop?.rect != start.rect, "the crop is measured on the whole scan now")
        photo.treatAsSlide(false, aspect: 1.5)
        #expect(photo.adjustments == before.adjustments && photo.filmAnalysis == before.filmAnalysis && photo.isConverted)
    }

    @Test func aSnapshotBringsItsKindOfFilmBack() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        library.platform.answers = ["负片"]
        store.perform(.saveSnapshot)
        let id = try #require(library.asset.snapshots?.first?.id)
        store.perform(.treatAsSlide)
        try await library.settle()
        store.applySnapshot(id)
        #expect(library.asset.isConverted && library.asset.isSlide == nil)
        library.undo()
        #expect(library.asset.isSlide == true && !library.asset.isConverted)
    }

    @Test func aPresetLeavesASlideASlide() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.perform(.treatAsSlide)
        let preset = try #require(store.allDevelopmentPresets.first { $0.adjustments.exposure != 0 || $0.adjustments.contrast != 0 })
        store.perform(.applyPreset(preset.id))
        #expect(library.asset.isSlide == true && !library.asset.isConverted && library.asset.isEdited)
        #expect(library.asset.adjustments.contrast == preset.adjustments.contrast)
    }
}
