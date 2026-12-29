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

/// The keys of a lab printer.
@Suite(.serialized)
@MainActor
struct PrinterKeyTests {
    @Test func eachPressIsOneStepAndEachHoldOneUndo() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        let start = store.selectedAsset!.adjustments
        var now: FilmAdjustments { store.selectedAsset!.adjustments }
        #expect(!store.showsPrinterKeys && store.routeShortcut("k") && store.showsPrinterKeys)
        let steps = store.editPosition
        #expect(store.routeShortcut("q"))
        #expect(abs(now.exposure - start.exposure - 0.15) < 1e-9 && store.printer?.changed == .exposure)
        #expect(store.spatialEditingMode == .none, "Q is not the dust brush here")
        // A held key runs on, but not as fast as the keyboard repeats.
        #expect(store.routeShortcut("q", repeating: true) && abs(now.exposure - start.exposure - 0.15) < 1e-9)
        clock.advance(.milliseconds(100))
        #expect(store.routeShortcut("q", repeating: true) && abs(now.exposure - start.exposure - 0.3) < 1e-9)
        store.routeShortcutRelease("q")
        #expect(store.editPosition == steps + 1)
        for (key, control) in [("w", FineTuneControl.contrast), ("e", .tint), ("r", .temperature)] {
            let spec = store.control(control.id), before = spec.shown(control.stored(in: now))
            #expect(store.routeShortcut(key) && spec.shown(control.stored(in: now)) > before)
            store.routeShortcutRelease(key)
        }
        #expect(store.editPosition == steps + 4)
        // Three thirds are one step, and back is back.
        for _ in 0..<3 { store.routeShortcut("a", modifiers: .shift); store.routeShortcutRelease("a") }
        #expect(abs(now.exposure - start.exposure - 0.15) < 1e-9)
        store.routeShortcut("a")
        store.routeShortcutRelease("a")
        #expect(now.exposure == start.exposure)
        library.undo()
        #expect(abs(now.exposure - start.exposure - 0.15) < 1e-9)
        // Ratings and browsing go on as ever.
        #expect(store.routeShortcut("3") && store.selectedAsset?.rating == 3)
        await store.selectAsset(store.filteredAssets[1].id)
        #expect(store.showsPrinterKeys && store.printer?.changed == nil)
        #expect(store.routeShortcut("escape") && store.printer == nil && !store.routeShortcut("e"))
        try await library.settle()
    }

    @Test func printerRepeatCountsFromTheLastAcceptedStep() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        #expect(store.routeShortcut("k") && store.routeShortcut("q"))
        for count in 1...2 {
            clock.advance(.milliseconds(89))
            #expect(store.routeShortcut("q", repeating: true) && store.printer?.count == count)
            clock.advance(.milliseconds(1))
            #expect(store.routeShortcut("q", repeating: true) && store.printer?.count == count + 1)
        }
        store.routeShortcutRelease("q")
        try await library.settle()
    }

    /// Slider, keys, strip, recipe and comparison agree what warmer is.
    @Test func warmerIsTheSameEverywhere() async throws {
        let library = try await DarkroomLibrary { $0[0].adjustments.temperature = 0; $0[0].adjustments.tint = 0 }
        defer { library.close() }
        let store = library.store, warmth = store.control(.temperature), magenta = store.control(.tint)
        var now: FilmAdjustments { store.selectedAsset!.adjustments }
        warmth.set(150, in: store)
        magenta.set(3, in: store)
        #expect(now.temperature == -150 && now.tint == -3)
        let slider = now
        library.undo()
        library.undo()
        #expect(now.temperature == 0 && now.tint == 0)
        store.fineTune(.temperature, up: true)
        #expect(store.statusNotice.text == "色温 +150")
        store.fineTune(.tint, up: true)
        #expect(now.temperature == slider.temperature && now.tint == slider.tint)
        let strip = TestStripValues(now).cells(.color, .medium)
        #expect(warmth.shown(strip[5].values.temperature) == 400 && magenta.shown(strip[7].values.tint) == 11)
        store.beginSharingRecipe()
        let lines = store.recipeLines.map(\.value.text)
        #expect(lines.contains("+150") && lines.contains("+3"))
        store.recipe = nil
        warmth.reset(in: store)
        #expect(now.temperature == FilmAdjustments().temperature && !warmth.isModified(warmth.shown(now.temperature)))
        #expect(warmth.shown(0).sign == .plus, "no minus zero")
        // A mask was right all along.
        #expect(store.control(.localTemperature).shown(0.4) == 0.4)
        try await library.settle()
    }

    @Test func theEndOfASliderIsSaidAndLeavesNoStep() async throws {
        let library = try await DarkroomLibrary { $0[0].adjustments.tint = -99 }
        defer { library.close() }
        let store = library.store
        store.perform(.printerKeys)
        store.routeShortcut("e")
        #expect(store.selectedAsset?.adjustments.tint == -100 && store.printer?.isAtLimit == false)
        store.routeShortcutRelease("e")
        let steps = store.editPosition
        store.routeShortcut("e")
        #expect(store.printer?.isAtLimit == true && store.editPosition == steps)
        store.endPrinterKeys()
        store.perform(.fineTune(.tint, up: true))
        #expect(store.statusNotice.parts.first?.key == "studio.atMaximum")
        store.perform(.fineTune(.tint, up: false))
        #expect(store.selectedAsset?.adjustments.tint == -97 && store.statusNotice.text == "色调 +97")
        try await library.settle()
    }

    @Test func toolsTextAndTheLightboxKeepTheirKeys() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, start = store.selectedAsset!.adjustments
        store.perform(.printerKeys)
        #expect(!store.routeShortcut("a", editingText: true) && !store.routeShortcut("a", sheet: true))
        store.beginCropEditing()
        #expect(!store.showsPrinterKeys)
        #expect(!store.routeShortcut("w"))
        store.cancelCropEditing()
        #expect(store.showsPrinterKeys)
        store.toggleLightbox()
        #expect(store.routeShortcut("w") && store.selectedAsset?.isFavorite == true)
        store.closeLightbox()
        #expect(store.selectedAsset?.adjustments == start)
        // The selection follows as it does for the sliders.
        store.linkDevelopment = true
        store.selectAllVisible()
        store.routeShortcut("w")
        #expect(store.filteredAssets.allSatisfy { abs($0.adjustments.contrast - start.contrast - 0.06) < 1e-9 })
        try await library.settle()
    }

    @Test func aStepCanHaveAKeyOfItsOwn() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, start = store.selectedAsset!.adjustments.exposure
        let slot = try #require(ShortcutSpec.menu.first { $0.command == .fineTune(.exposure, up: true) }?.slot)
        #expect(store.menuShortcuts.first { $0.command == .fineTune(.exposure, up: true) }?.hasKey == false)
        store.setShortcut(slot, binding: .init(key: "u", modifiers: 1))
        #expect(store.shortcutIssue == nil && store.menuShortcuts.first { $0.command == .fineTune(.exposure, up: true) }?.key == "u")
        // A letter of the mode stays free for browsing.
        let rating = try #require(ShortcutSpec.workspace.first { $0.command == .rate(5) }?.slot)
        store.setShortcut(rating, binding: .init(key: "e", modifiers: 0))
        #expect(store.shortcutIssue == nil && store.routeShortcut("e") && store.selectedAsset?.rating == 5)
        store.perform(.fineTune(.exposure, up: true))
        #expect(abs(store.selectedAsset!.adjustments.exposure - start - 0.15) < 1e-9)
        try await library.settle()
    }
}
