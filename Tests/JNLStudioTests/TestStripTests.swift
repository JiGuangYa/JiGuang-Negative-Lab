import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct TestStripTests {
    @Test func theCellsLieAroundThePresentSetting() {
        let middle = TestStripValues(exposure: 0.1, contrast: 0.02, temperature: 200, tint: 2)
        let color = middle.cells(.color, .medium)
        #expect(color.count == 9 && color[4].values == middle && color.allSatisfy(\.isAvailable))
        #expect(color[3].values.temperature == 450 && color[5].values.temperature == -50, "warmer to the right is a lower stored value")
        #expect(color[1].values.tint == 10 && color[7].values.tint == -6)
        #expect(color.allSatisfy { $0.values.exposure == 0.1 && $0.values.contrast == 0.02 })
        let tone = middle.cells(.tone, .small)
        #expect(tone[3].values.exposure == 0 && tone[5].values.exposure == 0.2 && tone[8].values.contrast == 0.06)
        #expect(tone.allSatisfy { $0.values.temperature == 200 && $0.values.tint == 2 })
        // There and back is the same setting.
        #expect(tone[5].values.cells(.tone, .small)[3].values == middle)
    }

    @Test func nothingIsOfferedTwiceAtTheEndOfASlider() {
        let end = TestStripValues(exposure: 2, contrast: 0, temperature: -1_900, tint: 100)
        let tone = end.cells(.tone, .large)
        #expect(tone.map(\.isAvailable) == [true, true, false, true, true, false, true, true, false])
        let color = end.cells(.color, .large)
        #expect(color[5].values.temperature == -2_000 && color[5].isAvailable)
        #expect(color.prefix(3).allSatisfy { !$0.isAvailable })
    }

    @Test func aChoiceIsOneUndoStepAndEscapeLeavesNothing() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, start = library.asset.adjustments
        let steps = store.editPosition
        #expect(store.routeShortcut("t") && store.testStrip?.values == TestStripValues(start))
        #expect(store.testStrip?.page == .color && store.inspectorEditingDisabled && store.canPerform(.undo))
        store.routeShortcut("right")
        store.routeShortcut("down")
        store.routeShortcut("down", repeating: true)
        #expect(store.testStrip?.focus == 8)
        #expect(store.routeShortcut("return") && store.testStrip?.focus == 4 && store.testStrip?.isChanged == true)
        store.setTestStrip(page: .tone, step: .large)
        store.takeTestStripCell(5)
        #expect(library.asset.adjustments == start && !library.asset.isEdited && store.editPosition == steps)
        // Neither ratings nor tools happen behind the strip.
        #expect(store.routeShortcut("3") && store.routeShortcut("q"))
        #expect(library.asset.rating == 0 && store.spatialEditingMode == .none && store.testStrip != nil)
        #expect(store.routeShortcut("escape") && store.testStrip == nil)
        #expect(library.asset.adjustments == start && store.editPosition == steps)

        store.perform(.testStrip)
        #expect(store.testStrip?.page == .tone && store.testStrip?.step == .large, "as it was left")
        store.takeTestStripCell(5)
        store.takeTestStripCell(3)
        store.takeTestStripCell(5)
        #expect(store.routeShortcut("return") && store.testStrip == nil)
        #expect(abs(library.asset.adjustments.exposure - start.exposure - 0.5) < 1e-9 && library.asset.isEdited)
        #expect(store.editPosition == steps + 1)
        library.undo()
        #expect(library.asset.adjustments == start)
        // Undo takes back the picks, not the edit before them.
        store.setExposure(0.3)
        store.perform(.testStrip)
        store.takeTestStripCell(5)
        store.perform(.undo)
        #expect(store.testStrip == nil && library.asset.adjustments.exposure == 0.3)
        library.undo()
        // Closed without a choice: no step either.
        let now = store.editPosition
        store.perform(.testStrip)
        store.perform(.finishEditing)
        #expect(store.testStrip == nil && store.editPosition == now)
        try await library.settle()
    }

    @Test func otherWorkPutsTheStripAway() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, start = library.asset.adjustments
        store.perform(.testStrip)
        store.takeTestStripCell(3)
        store.perform(.rotateRight)
        #expect(store.testStrip == nil && TestStripValues(library.asset.adjustments) == TestStripValues(start))
        store.perform(.testStrip)
        store.takeTestStripCell(3)
        await store.selectAsset(store.filteredAssets[1].id)
        #expect(store.testStrip == nil && store.filteredAssets.allSatisfy { $0.adjustments.temperature == start.temperature })
        store.perform(.testStrip)
        store.setExposure(0.4)
        #expect(store.testStrip == nil && library.asset.adjustments.exposure == 0.4)
        try await library.settle()
    }

    @Test func linkedPhotosMoveWithTheChoice() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { $0[1].adjustments.exposure = 0.9 }
        defer { library.close() }
        let store = library.store
        await store.selectAsset(store.filteredAssets[1].id, mode: .toggle)
        await store.selectAsset(store.filteredAssets[0].id, mode: .toggle)
        await store.selectAsset(store.filteredAssets[0].id, mode: .toggle)
        store.linkDevelopment = true
        store.perform(.testStrip)
        store.setTestStrip(page: .color)
        store.takeTestStripCell(5)
        let warm = try #require(store.testStrip?.values.temperature)
        store.finishTestStrip()
        #expect(store.effectiveSelectionIDs.count == 2)
        for asset in store.filteredAssets {
            #expect((asset.adjustments.temperature == warm) == store.effectiveSelectionIDs.contains(asset.id))
        }
        #expect(store.filteredAssets[1].adjustments.exposure == 0.9, "what the strip did not change stays")
        try await library.settle()
    }

    @Test func onlyPagesThatChangeSomethingAreOffered() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) {
            $0[0].adjustments.monochrome = MonochromeSettings()
            $0[1].adjustments.pausedSections = [.tone]
            $0[2].adjustments.pausedSections = [.tone, .whiteBalance]
        }
        defer { library.close() }
        let store = library.store
        store.perform(.testStrip)
        #expect(store.testStrip?.pages == [.tone] && store.testStrip?.page == .tone)
        store.setTestStrip(page: .color)
        #expect(store.testStrip?.page == .tone)
        await store.selectAsset(store.filteredAssets[1].id)
        store.perform(.testStrip)
        #expect(store.testStrip?.pages == [.color])
        await store.selectAsset(store.filteredAssets[2].id)
        #expect(!store.canPerform(.testStrip) && store.routeShortcut("t") && store.testStrip == nil)
        #expect(store.statusNotice.parts.first?.key == "studio.testStripPaused")
        try await library.settle()
    }

    @Test func aLatePictureNeverReachesANewerStrip() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.perform(.testStrip)
        store.setTestStrip(page: .color, step: .small)
        let far = try #require(store.testStrip?.cells[0].values)
        _ = try await store.testStripImage(far)
        #expect(store.testStripImages.count == 1)
        _ = try await store.testStripImage(far)
        #expect(store.testStripImages.count == 1)
        let edge = try #require(store.testStrip?.cells[8].values)
        let late = Task { try await store.testStripImage(edge) }
        store.setTestStrip(step: .large)
        await #expect(throws: CancellationError.self) { try await late.value }
        await #expect(throws: CancellationError.self) { try await store.testStripImage(far) }
        store.cancelTestStrip()
        #expect(store.testStripImages.isEmpty)
    }
}
