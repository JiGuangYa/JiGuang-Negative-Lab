import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

/// Lets the batch develop one photo after another.
@MainActor
private final class Gate {
    var open = 0

    /// Runs `work`, in which a batch starts, and holds that batch.
    func hold(_ store: LibraryStore, _ work: () async throws -> Void) async rethrows {
        try await TestEngine.$beforeThumbnail.withValue({ @MainActor [weak store] asset in
            // The batch renders a photo as developed before it is stored.
            guard asset.isConverted, store?.asset(withID: asset.id)?.isConverted == false else { return }
            while self.open == 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            if self.open > 0 { self.open -= 1 }
        }) { try await work() }
    }
}

/// Photos that are done can be edited while the batch goes on, and undo takes
/// back the edit without the work of the batch.
@Suite(.serialized)
@MainActor
struct BatchEditingTests {
    private func library(_ count: Int = 5, prepare: (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        try await DarkroomLibrary((1...count).map { "\($0).png" }) { assets in
            for index in assets.indices {
                assets[index].isConverted = false
                assets[index].adjustments.exposure = 0
            }
            prepare(&assets)
        }
    }

    private func developed(_ store: LibraryStore) -> [Bool] { store.rolls[0].assets.map(\.isConverted) }
    private func exposures(_ store: LibraryStore) -> [Double] { store.rolls[0].assets.map(\.adjustments.exposure) }

    /// The batch has done the first `count` photos.
    private func run(_ library: DarkroomLibrary, _ gate: Gate, _ count: Int) async throws {
        let store = library.store, before = developed(store).count(where: { $0 })
        gate.open = count
        try await waitUntil { developed(store).count(where: { $0 }) == before + count && gate.open == 0 }
    }

    private func finish(_ store: LibraryStore, _ gate: Gate) async throws {
        gate.open = 100
        try await waitUntil { !store.isBatchRunning && store.batchTask == nil }
    }

    @Test func undoOfAnEditKeepsWhatTheBatchDidMeanwhile() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 1)
        store.setExposure(1)
        #expect(exposures(store) == [1, 0, 0, 0, 0] && store.isBatchRunning)
        try await run(library, gate, 2)
        store.perform(.undo)
        #expect(exposures(store) == [0, 0, 0, 0, 0])
        #expect(developed(store) == [true, true, true, false, false] && store.isBatchRunning)
        #expect(store.rolls[0].assets[2].filmAnalysis != nil)
        store.perform(.redo)
        #expect(exposures(store) == [1, 0, 0, 0, 0] && developed(store) == [true, true, true, false, false])
        store.perform(.undo)
        try await finish(store, gate)
        #expect(developed(store) == [true, true, true, true, true])
        store.perform(.redo)
        #expect(exposures(store) == [1, 0, 0, 0, 0] && developed(store) == [true, true, true, true, true])
        store.perform(.undo)
        #expect(developed(store) == [true, true, true, true, true] && exposures(store) == [0, 0, 0, 0, 0])
        store.perform(.undo)
        #expect(developed(store) == [false, false, false, false, false])
        #expect(store.undoManager?.canUndo == false)
        store.perform(.redo)
        store.perform(.redo)
        #expect(developed(store) == [true, true, true, true, true] && exposures(store) == [1, 0, 0, 0, 0])
    }

    @Test func undoAfterTheBatchKeepsAllOfIt() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 1)
        store.setExposure(1)
        store.setContrast(12)
        try await finish(store, gate)
        let colours = store.rolls[0].assets.map(\.adjustments.densityCalibration)
        store.perform(.undo)
        store.perform(.undo)
        #expect(developed(store).allSatisfy { $0 } && exposures(store) == [0, 0, 0, 0, 0])
        #expect(store.rolls[0].assets.dropFirst().map(\.adjustments.densityCalibration) == Array(colours.dropFirst()))
        let saved = try library.saved()
        #expect(saved.allSatisfy { $0.isConverted })
    }

    @Test func undoOfTheBatchItselfEndsIt() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 2)
        store.setExposure(1)
        store.perform(.undo)
        #expect(store.isBatchRunning)
        store.perform(.undo)
        try await finish(store, gate)
        #expect(developed(store) == [false, false, false, false, false])
        // Nothing of the end of the batch reached the photos either.
        #expect(store.rolls[0].assets.allSatisfy { !$0.isEdited && $0.adjustments.densityCalibration == nil })
        store.perform(.redo)
        #expect(developed(store) == [true, true, false, false, false])
        // The rest can be done later, as another step.
        await gate.hold(store) { store.perform(.batch) }
        try await finish(store, gate)
        #expect(developed(store).allSatisfy { $0 })
        store.perform(.undo)
        #expect(developed(store) == [true, true, false, false, false])
    }

    @Test func cancellingKeepsTheEditAndWhatIsDone() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 2)
        store.setExposure(1)
        store.perform(.cancelBatch)
        try await finish(store, gate)
        #expect(developed(store) == [true, true, false, false, false] && exposures(store)[0] == 1)
        store.perform(.undo)
        #expect(developed(store) == [true, true, false, false, false] && exposures(store)[0] == 0)
        // Photos that were still to come are free again.
        await store.selectAsset(store.rolls[0].assets[4].id)
        #expect(!store.isPhotoWaiting && store.canPerform(.convert))
    }

    @Test func aPhotoThatWaitsCannotChange() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store, photos = store.rolls[0].assets
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 1)
        #expect(!store.inspectorEditingDisabled && !store.previewToolsLocked && store.canPerform(.reset))
        await store.selectAsset(photos[4].id)
        #expect(store.isPhotoWaiting && store.inspectorEditingDisabled && !store.canPerform(.rotateLeft) && !store.canPerform(.reset))
        let steps = store.editHistory.count
        store.setExposure(1)
        store.rotateSelection(clockwise: true)
        #expect(store.editHistory.count == steps && store.rolls[0].assets[4] == photos[4])
        #expect(store.statusNotice.parts.first?.key == "studio.photoWaiting" && store.alert == nil)
        #expect(store.developmentRefusal?.parts.first?.key == "studio.photoWaiting")
        // Marks never had to wait.
        store.setRating(4)
        #expect(store.rolls[0].assets[4].rating == 4)
        // What changes the whole library still does.
        #expect(!store.canPerform(.trash) && !store.canPerform(.virtualCopy) && !store.canPerform(.importPhotos))
        try await finish(store, gate)
        #expect(store.canPerform(.reset) && store.rolls[0].assets[4].rating == 4)
    }

    @Test func thePhotoInViewComesNext() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store, photos = store.rolls[0].assets
        await gate.hold(store) { store.perform(.batch) }
        try await waitUntil { store.batchState.currentFilename == "1.png" }
        await store.selectAsset(photos[3].id)
        try await run(library, gate, 2)
        #expect(developed(store) == [true, false, false, true, false])
        #expect(store.batchState.completed == 2 && !store.isPhotoWaiting)
        // Its picture is the developed one, ready to be worked on.
        try await library.settle()
        store.setExposure(1)
        #expect(exposures(store)[3] == 1)
        try await finish(store, gate)
        #expect(developed(store).allSatisfy { $0 })
    }

    @Test func aPasteTakesWhatIsReadyAndCountsTheRest() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store, photos = store.rolls[0].assets
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 3)
        store.setExposure(0.5)
        store.perform(.copy)
        for photo in photos.dropFirst() { await store.selectAsset(photo.id, mode: .toggle) }
        store.pasteAdjustments()
        #expect(exposures(store) == [0.5, 0.5, 0.5, 0, 0])
        #expect(store.statusNotice.parts.map(\.key) == ["studio.pastedSome", "studio.leftWaiting"])
        try await run(library, gate, 1)
        store.perform(.undo)
        #expect(exposures(store) == [0.5, 0, 0, 0, 0] && developed(store) == [true, true, true, true, false])
        try await finish(store, gate)
        #expect(developed(store).allSatisfy { $0 })
    }

    @Test func aLinkedSliderLeavesWaitingPhotosAlone() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store, photos = store.rolls[0].assets
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 2)
        for photo in photos.dropFirst() { await store.selectAsset(photo.id, mode: .toggle) }
        await store.selectAsset(photos[0].id, mode: .toggle)
        await store.selectAsset(photos[0].id, mode: .toggle)
        store.linkDevelopment = true
        #expect(store.selectedAssetID == photos[0].id && store.selectedAssetIDs.count == 5)
        store.setExposure(1)
        #expect(exposures(store) == [1, 1, 0, 0, 0])
        try await finish(store, gate)
        #expect(exposures(store) == [1, 1, 0, 0, 0])
    }

    @Test func theEndOfTheBatchLeavesColoursSetByHandAlone() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 1)
        store.setTemperature(20)
        let edited = store.rolls[0].assets[0].adjustments
        try await finish(store, gate)
        #expect(store.rolls[0].assets[0].adjustments == edited)
    }

    @Test func copiesOfAPhotoWaitTogether() async throws {
        let library = try await library(3) { assets in
            assets[1].copyOf = assets[0].id
            assets[1].copyIndex = 1
        }
        let gate = Gate()
        defer { library.close() }
        let store = library.store
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 1)
        // The crop belongs to both, and the other version is still to come.
        #expect(store.isPhotoWaiting)
        try await run(library, gate, 1)
        #expect(!store.isPhotoWaiting)
        try await finish(store, gate)
    }

    @Test func onlyOtherRollsCanBeExportedMeanwhile() async throws {
        let library = try await library(), gate = Gate()
        defer { library.close() }
        let store = library.store
        let photos = Array(store.rolls[0].assets.suffix(2))
        store.rolls[0].assets.removeLast(2)
        var other = FilmRoll(name: "另一卷", sourceFolder: nil, assets: photos)
        for index in other.assets.indices { other.assets[index].isConverted = true }
        store.rolls.append(other)
        await store.selectRoll(store.rolls[0].id)
        await gate.hold(store) { store.perform(.batch) }
        try await run(library, gate, 1)
        #expect(!store.canPerform(.exportSelection) && store.refusal(of: .exportSelection)?.parts.first?.key == "studio.exportWaits")
        #expect(!store.canPerform(.exportRoll, source: .roll(store.rolls[0].id)))
        await store.selectRoll(other.id)
        #expect(store.canPerform(.exportSelection) && store.canPerform(.exportRoll, source: .roll(other.id)))
        store.setExposure(1)
        try await finish(store, gate)
        #expect(store.rolls[1].assets[0].adjustments.exposure == 1)
        #expect(store.rolls[0].assets.allSatisfy { $0.isConverted })
    }

    @Test func theLogAppliesOnlyWhatChanged() {
        var before = FilmAsset(url: URL(fileURLWithPath: "/a.png")), after = before
        after.isConverted = true
        after.adjustments.negativeConversionMethod = .densityV1
        var log = BatchLog()
        #expect(log.mark == nil)
        log.begin()
        let start = log.mark
        log.add(BatchChange(before: before, after: after))
        before.adjustments.exposure = 1
        before.rating = 3
        let rolls = [FilmRoll(name: "x", sourceFolder: nil, assets: [before])]
        let replayed = log.replaying(on: rolls, since: start)[0].assets[0]
        #expect(replayed.isConverted && replayed.adjustments.exposure == 1 && replayed.rating == 3)
        #expect(log.replaying(on: rolls, since: log.mark) == rolls && log.replaying(on: rolls, since: nil) == rolls)
        // Another batch does not disturb the marks of the first.
        log.begin()
        #expect(log.replaying(on: rolls, since: start)[0].assets[0].isConverted)
    }
}
