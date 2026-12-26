import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
@Suite("Shared range of a roll", .serialized)
struct SharedRangeStoreTests {
    /// `densest` is the density of white in red; the light of frame 6 is weaker.
    private static func scan(_ index: Int) -> DensityStatistics {
        let densest = [1.2, 1.25, 1.3, 0.6, 1.2, 1.2][index], light = index == 5 ? 0.8 : 1.0
        func signal(_ density: Double) -> RGBValue {
            RGBValue(red: light * 0.5 * pow(10, -density), green: light * 0.3 * pow(10, -density * 1.15), blue: light * 0.2 * pow(10, -density * 1.3))
        }
        return DensityStatistics(
            filmBaseLinear: signal(0), maximumDensityLinear: signal(densest), apertureSampleCount: 1_000,
            filmBaseSampleCount: 200, filmBaseSource: .filmBorder, apertureHighlightLinear: signal(0.2))
    }

    private func library(_ edit: (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary((1...6).map { "F\($0).png" }) { assets in
            for index in assets.indices {
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = Self.scan(index)
                assets[index].filmAnalysis = analysis
                assets[index].adjustments.negativeConversionMethod = .densityV1
            }
            edit(&assets)
        }
        for index in 0..<6 { await library.engine.record(developed: Self.scan(index), forFile: "F\(index + 1).png") }
        return library
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private func calibration(_ store: LibraryStore, _ index: Int) -> DensityCalibration? {
        store.rolls[0].assets[index].adjustments.densityCalibration
    }

    private func shared(_ store: LibraryStore) -> [Int] {
        store.rolls[0].assets.indices.filter { calibration(store, $0)?.filmBase?.isRollWhite == true }
    }

    @Test func aRollSharesItsRangeInOneStep() async throws {
        let library = try await library { assets in
            assets[1].adjustments.densityCalibration = DensityCalibration(filmBase: DensityReference(linearRGB: RGBValue(red: 0.5, green: 0.3, blue: 0.2)))
            assets[2].isLocked = true
        }
        defer { library.close() }
        let store = library.store, before = store.rolls
        #expect(store.canPerform(.sharedRange) && store.isOn(.sharedRange) == false)
        #expect(store.perform(.sharedRange))
        // Not the sampled one, the locked one and the one under another light.
        #expect(shared(store) == [0, 3, 4] && store.isOn(.sharedRange) == true)
        #expect(calibration(store, 1) == before[0].assets[1].adjustments.densityCalibration)
        #expect(calibration(store, 2) == nil && calibration(store, 5) == nil)
        #expect(calibration(store, 0)?.maximumDensity?.linearRGB == calibration(store, 3)?.maximumDensity?.linearRGB)
        let after = store.rolls
        library.history.undo()
        #expect(store.rolls[0].sharedRange == nil && shared(store).isEmpty && store.rolls[0].assets == before[0].assets)
        store.perform(.redo)
        #expect(store.rolls[0].sharedRange == after[0].sharedRange && shared(store) == [0, 3, 4])
        // Off again: every frame has its own.
        #expect(store.perform(.sharedRange))
        #expect(store.rolls[0].sharedRange == nil && shared(store).isEmpty && calibration(store, 3) == nil)
    }

    @Test func onePhotoCanLeaveAndComeBack() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.ownRange))
        store.perform(.sharedRange)
        await store.selectAsset(store.rolls[0].assets[3].id)
        try await library.settle()
        #expect(store.densityInspector.sharedRange == .shared && store.canPerform(.ownRange) && store.isOn(.ownRange) == false)
        #expect(store.perform(.ownRange))
        #expect(shared(store) == [0, 1, 2, 4] && calibration(store, 3) == nil)
        #expect(store.densityInspector.sharedRange == .alone && store.isOn(.ownRange) == true)
        #expect(store.sharedRangeSummary(of: store.rolls[0]) == SharedRangeSummary(isOn: true, shared: 4, alone: 2))
        library.history.undo()
        #expect(shared(store) == [0, 1, 2, 3, 4] && store.rolls[0].sharedRange?.leftOut == nil)
        store.perform(.redo)
        #expect(shared(store) == [0, 1, 2, 4])
        #expect(store.perform(.ownRange))
        #expect(shared(store) == [0, 1, 2, 3, 4])
        // Automatic is its own for a frame that shares.
        store.clearDensityCalibration()
        #expect(shared(store) == [0, 1, 2, 4])
        await store.selectAsset(store.rolls[0].assets[5].id)
        try await library.settle()
        #expect(store.densityInspector.sharedRange == .different && !store.canPerform(.ownRange))
    }

    @Test func aPhotoDevelopedLaterTakesTheRange() async throws {
        let library = try await library { $0[4].isConverted = false; $0[4].filmAnalysis = nil }
        defer { library.close() }
        let store = library.store
        store.perform(.sharedRange)
        #expect(shared(store) == [0, 1, 2, 3])
        await store.selectAsset(store.rolls[0].assets[4].id)
        try await library.settle()
        store.convertSelected()
        try await waitUntil { shared(store) == [0, 1, 2, 3, 4] }
        #expect(calibration(store, 4)?.maximumDensity?.linearRGB == calibration(store, 0)?.maximumDensity?.linearRGB)
    }

    @Test func copiedAdjustmentsKeepTheRangeOfTheirFrame() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.perform(.sharedRange)
        await store.selectAsset(store.rolls[0].assets[5].id)
        store.copyAdjustments()
        await store.selectAsset(store.rolls[0].assets[0].id)
        store.pasteAdjustments()
        #expect(calibration(store, 0)?.filmBase?.isRollWhite == true)
        store.copyAdjustments()
        await store.selectAsset(store.rolls[0].assets[5].id)
        store.pasteAdjustments()
        #expect(calibration(store, 5)?.filmBase == nil)
    }

    @Test func tooFewFramesSayWhy() async throws {
        let library = try await library { for index in 2..<6 { $0[index].isConverted = false } }
        defer { library.close() }
        let store = library.store, before = store.rolls
        #expect(!store.canPerform(.sharedRange))
        #expect(store.sharedRangeRefusal(ofRoll: nil)?.text.contains("3 张") == true)
        store.toggleSharedRange()
        #expect(store.rolls == before && store.statusNotice.text.contains("3 张"))
    }

    @Test func itIsStoredWithTheRoll() async throws {
        let library = try await library()
        library.store.perform(.sharedRange)
        let range = library.store.rolls[0].sharedRange
        defer { library.close() }
        let photos = try library.saved()
        #expect(photos.map { $0.adjustments.densityCalibration?.filmBase?.isRollWhite == true } == [true, true, true, true, true, false])
        let stored = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library.root.appendingPathComponent("library.json")))
        #expect(range != nil && stored[0].sharedRange == range)
    }
}
