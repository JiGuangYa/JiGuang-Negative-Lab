import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct VisibleDustStoreTests {
    /// The fake deliberately returns a proposal at the centre even after cancellation.
    private func pauseSearch(_ store: LibraryStore, _ gate: RenderPause, after completed: Int = 0) async throws -> Task<Void, Never> {
        TestEngine.$beforeDust.withValue({
            if store.batchState.completed == completed { await gate.pause() }
        }) { store.detectDust() }
        let task = try #require(store.dustDetectionTask)
        let deadline = ContinuousClock.now + .seconds(20)
        while !gate.isWaiting && ContinuousClock.now < deadline { await Task.yield() }
        try #require(gate.isWaiting)
        return task
    }

    @Test func aRepairMadeDuringSearchTakesPrecedence() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, gate = RenderPause()
        defer { gate.resume() }
        store.beginHealSpotEditing()
        let search = try await pauseSearch(store, gate)
        store.addHealSpot(points: [.center])
        let pick = try #require(store.healSourceTasks.values.first)
        await pick.value
        let id = try #require(store.selectedHealSpotID)
        let source = NormalizedPoint(x: 0.44, y: 0.43)
        store.setHealSpotSource(id, source: source)
        gate.resume()
        await search.value
        let spots = library.asset.adjustments.resolvedHealSpots
        #expect(spots.count == 1 && spots[0].origin == .manual && spots[0].id == id)
        #expect(spots.first?.source == source && spots.first?.isSourceManual == true)
        #expect(store.healProposalCount == 0)
        library.undo()
        #expect(library.asset.adjustments.resolvedHealSpots.first?.isSourceManual == false)
        library.undo()
        #expect(library.asset.adjustments.resolvedHealSpots.isEmpty)
    }

    @Test func undoCancelsOnlyTheOldGeneration() async throws {
        let previous = HealSpot(points: [.init(x: 0.25, y: 0.31)], origin: .automatic, isEnabled: false, isPendingReview: false)
        let library = try await DarkroomLibrary { $0[0].adjustments.healSpots = [previous] }
        defer { library.close() }
        let store = library.store, old = RenderPause(), current = RenderPause()
        defer { old.resume(); current.resume() }
        #expect(store.dustDetectionTask == nil && store.dustDetectionSensitivity == 0)
        let before = library.asset.adjustments.exposure
        store.setExposure(1)
        let obsolete = try await pauseSearch(store, old)
        library.undo()
        try await library.settle()
        #expect(library.asset.adjustments.exposure == before && !store.isDetectingDust)
        let fresh = try await pauseSearch(store, current)
        old.resume()
        await obsolete.value
        #expect(old.wasCancelled && store.isDetectingDust && store.healProposalCount == 0)
        #expect(library.asset.adjustments.resolvedHealSpots == [previous])
        current.resume()
        await fresh.value
        #expect(!store.isDetectingDust && store.healProposalCount == 1)
        store.acceptHealProposals()
        let accepted = library.asset.adjustments.resolvedHealSpots
        #expect(accepted.first == previous && accepted.last?.isEnabled == true)
        library.undo()
        #expect(store.healProposalCount == 1)
        library.undo()
        #expect(try library.saved().first?.adjustments.resolvedHealSpots == [previous])
        store.perform(.redo)
        store.discardHealProposals()
        #expect(library.asset.adjustments.resolvedHealSpots == [previous])
    }

    @Test func cancellingABatchKeepsOnlyCompletedWorkInOneUndoStep() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store, gate = RenderPause()
        defer { gate.resume() }
        store.selectedAssetIDs = Set(store.allAssets.map(\.id))
        let search = try await pauseSearch(store, gate, after: 1)
        store.cancelBatchOperation()
        gate.resume()
        await search.value
        #expect(gate.wasCancelled && !store.isBatchRunning && !store.isDetectingDust)
        let spots = store.allAssets.flatMap(\.adjustments.resolvedHealSpots)
        #expect(spots.count == 1 && spots[0].needsReview && !spots[0].isEnabled)
        library.undo()
        #expect(store.allAssets.flatMap(\.adjustments.resolvedHealSpots).isEmpty)
    }
}
