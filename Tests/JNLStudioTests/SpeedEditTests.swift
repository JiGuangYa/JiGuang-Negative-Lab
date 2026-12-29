import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// A letter held down with the wheel, a drag or the arrows.
@Suite(.serialized)
@MainActor
struct SpeedEditTests {
    private func values(_ store: LibraryStore, _ path: KeyPath<FilmAdjustments, Double>) -> [Double] {
        store.filteredAssets.map { ($0.adjustments[keyPath: path] * 1000).rounded() / 1000 }
    }

    @Test func theWholeSelectionMovesAndOneHoldIsOneStep() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) {
            $0[1].adjustments.exposure = 0.5
            $0[2].isLocked = true
        }
        defer { library.close() }
        let store = library.store, start = values(store, \.exposure), steps = store.editPosition
        let moved = ((start[0] + 0.21) * 1000).rounded() / 1000
        store.selectAllVisible()
        #expect(store.pressSpeedEdit("e"))
        for _ in 0..<4 { store.turnSpeedEdit(bySteps: 1) }
        store.turnSpeedEdit(bySteps: 1, fine: true)
        // A quarter step is rounded to what the slider shows.
        #expect(values(store, \.exposure) == [moved, 0.71, start[2]])
        #expect(store.speedEditReadout == .exposure && store.speedEditCount == 2)
        #expect(store.speedEditText?.value == String(format: "%+.2f", store.selectedAsset!.adjustments.exposure))
        #expect(store.releaseSpeedEdit("e") && store.speedEditHold == nil)
        #expect(store.editPosition == steps + 1)
        // The next hold is a step of its own, however soon it comes.
        #expect(store.pressSpeedEdit("e"))
        store.turnSpeedEdit(bySteps: 1)
        #expect(store.releaseSpeedEdit("e") && store.editPosition == steps + 2)
        store.perform(.undo)
        #expect(values(store, \.exposure) == [moved, 0.71, start[2]])
        store.perform(.undo)
        #expect(values(store, \.exposure) == start)
        try await library.settle()
    }

    @Test func smallMovementsAddUpAndTheEndTurnsRoundAtOnce() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) {
            $0[0].adjustments.whites = 0.9
            $0[1].adjustments.whites = 0
        }
        defer { library.close() }
        let store = library.store, hold = UUID()
        store.selectAllVisible()
        for _ in 0..<100 { store.speedEdit(.whites, by: 0.002, hold: hold) }
        #expect(values(store, \.whites) == [1, 0.2])
        store.speedEdit(.whites, by: 50, hold: hold)
        #expect(values(store, \.whites) == [1, 1])
        // The way back starts at once and keeps the distance.
        store.speedEdit(.whites, by: -1, hold: hold)
        #expect(values(store, \.whites) == [0.9, 0])
        #expect(store.filteredAssets.allSatisfy { $0.adjustments.toneModel == .levelsV1 })
        store.speedEdit(.whites, by: .nan, hold: hold)
        #expect(values(store, \.whites) == [0.9, 0])
        try await library.settle()
    }

    /// More is warmer, as on the slider, although it is stored the other way.
    @Test func warmerIsUp() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, spec = store.control(.temperature)
        let start = spec.shown(store.selectedAsset!.adjustments.temperature)
        store.speedEdit(.temperature, by: 120, hold: UUID())
        #expect(spec.shown(store.selectedAsset!.adjustments.temperature) == start + 120)
        try await library.settle()
    }

    @Test func aTapKeepsItsMeaningAndTwoResetWhereItHasNone() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        store.setExposure(0.8)
        store.setContrast(0.3)
        // Nothing happens on one tap of a free letter.
        #expect(store.pressSpeedEdit("e") && store.releaseSpeedEdit("e"))
        #expect(store.selectedAsset?.adjustments.exposure == 0.8)
        clock.advance(.milliseconds(399))
        #expect(store.pressSpeedEdit("e") && store.releaseSpeedEdit("e"))
        #expect(store.selectedAsset?.adjustments.exposure == FilmAdjustments().exposure)
        store.perform(.undo)
        #expect(store.selectedAsset?.adjustments.exposure == 0.8)

        // P marks a favourite. Shared with contrast it still does.
        store.setShortcut("speedEdit.contrast", binding: .init(key: "p", modifiers: 0))
        #expect(store.shortcutIssue == nil && store.speedEditControl(for: "x") == nil)
        for favorite in [true, false] {
            #expect(store.pressSpeedEdit("p") && store.releaseSpeedEdit("p"))
            #expect(store.selectedAsset?.isFavorite == favorite)
        }
        #expect(store.selectedAsset?.adjustments.contrast == 0.3, "two taps are two marks, not a reset")
        #expect(store.pressSpeedEdit("p"))
        store.turnSpeedEdit(bySteps: 1)
        #expect(store.releaseSpeedEdit("p") && store.selectedAsset?.isFavorite == false)
        #expect(abs(store.selectedAsset!.adjustments.contrast - 0.32) < 1e-9)
        #expect(store.pressSpeedEdit("p"))
        store.resetHeldSpeedEdit()
        #expect(store.releaseSpeedEdit("p") && store.selectedAsset?.isFavorite == false)
        #expect(store.selectedAsset?.adjustments.contrast == FilmAdjustments().contrast)
        try await library.settle()
    }

    @Test func speedEditMeasuresHoldsAndDoubleTapsAtRelease() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, clock = TestInputClock(store)
        store.setShortcut("speedEdit.contrast", binding: .init(key: "p", modifiers: 0))
        #expect(store.pressSpeedEdit("p"))
        clock.advance(.milliseconds(349))
        #expect(store.releaseSpeedEdit("p") && library.asset.isFavorite)
        #expect(store.pressSpeedEdit("p"))
        clock.advance(.milliseconds(350))
        #expect(store.releaseSpeedEdit("p") && library.asset.isFavorite)

        // The second press starts within 400 ms but its release falls on the cutoff.
        store.setExposure(0.8)
        #expect(store.pressSpeedEdit("e") && store.releaseSpeedEdit("e"))
        clock.advance(.milliseconds(380))
        #expect(store.pressSpeedEdit("e"))
        clock.advance(.milliseconds(20))
        #expect(store.releaseSpeedEdit("e") && library.asset.adjustments.exposure == 0.8)
        clock.advance(.milliseconds(399))
        #expect(store.pressSpeedEdit("e") && store.releaseSpeedEdit("e"))
        #expect(library.asset.adjustments.exposure == FilmAdjustments().exposure)
        try await library.settle()
    }

    @Test func resetAndGoingOnIsStillOneStep() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.setTint(20)
        let steps = store.editPosition
        #expect(store.pressSpeedEdit("n"))
        store.turnSpeedEdit(bySteps: 3)
        store.resetHeldSpeedEdit()
        store.turnSpeedEdit(bySteps: 1)
        #expect(store.releaseSpeedEdit("n") && store.editPosition == steps + 1)
        store.perform(.undo)
        #expect(store.selectedAsset?.adjustments.tint == 20)
        try await library.settle()
    }

    @Test func anotherSelectionStartsFromItsOwnValues() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) {
            $0[0].adjustments.blacks = 0.1
            $0[1].adjustments.blacks = -0.4
        }
        defer { library.close() }
        let store = library.store, hold = UUID()
        await store.selectAsset(store.filteredAssets[0].id, mode: .single)
        store.speedEdit(.blacks, by: 0.2, hold: hold)
        await store.selectAsset(store.filteredAssets[1].id, mode: .single)
        store.speedEdit(.blacks, by: 0.2, hold: hold)
        #expect(values(store, \.blacks) == [0.3, -0.2])
        try await library.settle()
    }

    @Test func staysOutOfToolsLockedPhotosAndTheTrash() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[0].isLocked = true }
        defer { library.close() }
        let store = library.store
        await store.selectAsset(store.filteredAssets[0].id, mode: .single)
        #expect(store.pressSpeedEdit("e"))
        store.turnSpeedEdit(bySteps: 2)
        #expect(store.statusNotice.parts.first?.key == "studio.photoLocked")
        #expect(store.selectedAsset?.adjustments.exposure == FilmAdjustments().exposure)
        store.endSpeedEdit()

        await store.selectAsset(store.filteredAssets[1].id, mode: .single)
        store.perform(.printerKeys)
        #expect(!store.pressSpeedEdit("e"), "the letters belong to the printer")
        store.endPrinterKeys()
        #expect(!store.pressSpeedEdit("e", repeating: true) && !store.pressSpeedEdit("l"))
        store.perform(.crop)
        #expect(store.isSpatialEditing && !store.pressSpeedEdit("e"))
        store.perform(.finishEditing)
        let count = store.editPosition
        store.perform(.trash)
        await store.selectSection(.trash)
        #expect(!store.pressSpeedEdit("e"))
        store.speedEdit(.exposure, by: 1, hold: UUID())
        #expect(store.editPosition == count + 1)
        try await library.settle()
    }

    @Test func blackAndWhiteHasNoSaturation() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.setMonochrome(true)
        store.speedEdit(.saturation, by: 0.1, hold: UUID())
        #expect(store.statusNotice.parts.first?.key == "studio.speedEditMono")
        let mono = store.selectedAssetID
        store.selectAllVisible()
        store.speedEdit(.saturation, by: 0.1, hold: UUID())
        #expect(store.filteredAssets.allSatisfy { $0.adjustments.saturation == ($0.id == mono ? 0 : 0.1) })
        try await library.settle()
    }

    @Test func keysAreSharedWithATapButNotWithAnotherHold() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, slot = "speedEdit.exposure"
        for (key, issue) in [("x", "shortcut.taken"), ("g", "shortcut.taken"), ("1", "shortcut.reserved")] {
            store.setShortcut(slot, binding: .init(key: key, modifiers: 0))
            #expect(store.shortcutIssue?.parts.first?.key == issue && store.shortcutOverrides.isEmpty)
        }
        store.setShortcut(slot, binding: .init(key: "e", modifiers: 4))
        #expect(store.shortcutIssue != nil)
        // The key of a tap goes to a letter that is held.
        let rating = try #require(ShortcutSpec.workspace.first { $0.command == .rate(5) }?.slot)
        store.setShortcut(rating, binding: .init(key: "e", modifiers: 0))
        #expect(store.shortcutIssue == nil && store.speedEditControl(for: "e") == .exposure)
        #expect(store.pressSpeedEdit("e") && store.releaseSpeedEdit("e") && store.selectedAsset?.rating == 5)
        store.setShortcut(slot, binding: .init(key: "u", modifiers: 0))
        store.shortcutOverrides = [:]
        store.restoreShortcuts()
        #expect(store.speedEditControl(for: "u") == .exposure && store.shortcutOverrides.count == 2)
        try await library.settle()
    }

    @Test func aSecondHeldLetterCannotReplaceTheFirstAndFocusLossEndsIt() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        #expect(!store.pressSpeedEdit("e", repeating: true))
        #expect(store.pressSpeedEdit("e"))
        #expect(store.pressSpeedEdit("e", repeating: true))
        #expect(store.pressSpeedEdit("x"))
        #expect(store.speedEditHold?.key == "e")
        #expect(store.releaseSpeedEdit("x"))
        store.turnSpeedEdit(bySteps: 1, fine: true)
        store.turnSpeedEdit(bySteps: 1)
        store.endSpeedEdit()
        #expect(store.speedEditHold == nil && store.speedEditReadout == nil)
        #expect(store.selectedAsset!.adjustments.exposure > 0)
        #expect(!store.releaseSpeedEdit("e"))
        try await library.settle()
    }

    @Test func undevelopedFramesAreSkippedWithTheConversionNotice() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[1].isConverted = false }
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        store.speedEdit(.saturation, by: 0.1, hold: UUID())
        #expect(store.filteredAssets[0].adjustments.saturation == 0.1)
        #expect(store.filteredAssets[1].adjustments.saturation == 0)
        #expect(store.statusNotice.parts.first?.key == "studio.convertFirst")
        try await library.settle()
    }
}
