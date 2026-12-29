import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct PresetPreviewTests {
    @Test func lookingChangesNothingAndTheLastOneCounts() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, presets = store.builtInDevelopmentPresets
        let photo = library.asset, steps = store.editPosition, active = store.activeDevelopmentPresetID
        store.previewPreset(presets[1].id)
        let early = store.presetPreviewTask
        store.previewPreset(presets[2].id)
        await early?.value
        // On a busy machine the second one may be drawn by now.
        #expect(store.shownPresetPreview?.presetID != presets[1].id, "the first one was left too soon")
        await store.presetPreviewTask?.value
        #expect(store.shownPresetPreview?.presetID == presets[2].id)
        store.previewPreset(nil)
        #expect(store.shownPresetPreview == nil)
        #expect(library.asset == photo && store.editPosition == steps && store.activeDevelopmentPresetID == active)

        // A picture that arrives for another photo is not shown.
        store.previewPreset(presets[1].id)
        let late = store.presetPreviewTask
        await store.selectAsset(store.filteredAssets[1].id)
        await late?.value
        #expect(store.shownPresetPreview == nil)
        try await library.settle()
    }

    @Test func aClickAppliesInOneStepAndKeepsThePictureUntilThePhotoIsDrawn() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, preset = store.builtInDevelopmentPresets[1]
        let steps = store.editPosition, start = library.asset.adjustments
        store.previewPreset(preset.id)
        await store.presetPreviewTask?.value
        store.applyPresetFromList(preset.id)
        store.endPresetPreview()
        #expect(store.shownPresetPreview?.isApplied == true)
        #expect(store.activeDevelopmentPresetID == preset.id && store.editPosition == steps + 1)
        try await library.settle()
        for _ in 0..<600 where store.presetPreview != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.presetPreview == nil && store.presetPictures.isEmpty)
        library.undo()
        #expect(library.asset.adjustments == start)
        try await library.settle()
    }

    @Test func theSettingToolsAndTheStripTurnItOff() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, id = store.builtInDevelopmentPresets[1].id
        #expect(PresetHoverPreview.isOn(in: library.platform.defaults))
        library.platform.defaults.set(false, forKey: PresetHoverPreview.defaultsKey)
        store.previewPreset(id)
        #expect(store.presetPreviewTask == nil)
        library.platform.defaults.set(true, forKey: PresetHoverPreview.defaultsKey)
        store.perform(.testStrip)
        store.previewPreset(id)
        #expect(store.presetPreviewTask == nil)
        store.cancelTestStrip()
        store.previewPreset(id)
        #expect(store.presetPreviewTask != nil)
        store.endPresetPreview()
        // The small pictures are there either way, once each.
        _ = try await store.presetPicture(id, maxDimension: LibraryStore.presetThumbnailDimension)
        _ = try await store.presetPicture(id, maxDimension: LibraryStore.presetThumbnailDimension)
        #expect(store.presetPictures.count == 1)
        try await library.settle()
    }
}
