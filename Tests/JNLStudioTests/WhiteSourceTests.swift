import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
@Suite("White from another roll", .serialized)
struct WhiteSourceTests {
    /// White has the density 1.2, 1.4, 1.6; `blue` 0.7 is a warm scene. The
    /// exposure of the scan is `light`.
    private static func scan(blue: Double, light: Double = 1) -> DensityStatistics {
        func signal(_ red: Double, _ green: Double, _ blue: Double) -> RGBValue {
            RGBValue(red: light * 0.5 * pow(10, -red), green: light * 0.3 * pow(10, -green), blue: light * 0.2 * pow(10, -blue))
        }
        return DensityStatistics(
            filmBaseLinear: signal(0, 0, 0), maximumDensityLinear: signal(1.2, 1.4, blue), apertureSampleCount: 1_000,
            filmBaseSampleCount: 200, filmBaseSource: .filmBorder, apertureHighlightLinear: signal(0.2, 0.2, 0.2))
    }

    /// Roll 0 shows only warm scenes, roll 1 is the same film with whites,
    /// roll 2 another film with whites, roll 3 has too few frames.
    private func library(_ edit: (inout [FilmRoll]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let root = try temporaryFolder()
        func roll(_ name: String, _ stock: String, _ count: Int, _ blue: Double, light: Double = 1) throws -> FilmRoll {
            let assets = try (1...count).map { index -> FilmAsset in
                let url = root.appendingPathComponent("\(name)\(index).png")
                try Data("fixture \(name)\(index)".utf8).write(to: url)
                var asset = FilmAsset(url: url, isConverted: true)
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = Self.scan(blue: blue, light: light)
                asset.filmAnalysis = analysis
                asset.adjustments.negativeConversionMethod = .densityV1
                return asset
            }
            var roll = FilmRoll(name: name, sourceFolder: root, assets: assets)
            roll.filmStock = stock
            return roll
        }
        var rolls = [try roll("Warm", "Gold 200", 4, 0.7), try roll("White", "Gold 200", 4, 1.6, light: 0.5),
                     try roll("Other", "Portra 400", 5, 1.5), try roll("Few", "Gold 200", 2, 1.6)]
        edit(&rolls)
        try JSONEncoder().encode(rolls).write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        for roll in rolls {
            for asset in roll.assets { if let scan = asset.filmAnalysis?.densityStatistics { await library.engine.record(developed: scan, forFile: asset.url.lastPathComponent) } }
        }
        return library
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private func open(_ store: LibraryStore) async throws {
        #expect(store.perform(.whiteSource, source: .roll(store.rolls[0].id)))
        try await waitUntil { store.whiteSource?.isSearching == false }
    }

    private func white(_ store: LibraryStore, _ index: Int) -> DensityReference? {
        store.rolls[0].assets[index].adjustments.densityCalibration?.maximumDensity
    }

    /// Blue over red density of the white of a frame; 1.6 / 1.2 on this film.
    private func lean(_ store: LibraryStore, _ index: Int) -> Double? {
        white(store, index).map { log10(0.2 / $0.linearRGB.blue) / log10(0.5 / $0.linearRGB.red) }
    }

    @Test func theSameFilmComesFirstAndLendsItsWhite() async throws {
        let sample = DensityReference(linearRGB: RGBValue(red: 0.03, green: 0.012, blue: 0.03))
        let library = try await library { rolls in
            rolls[0].assets[1].adjustments.densityCalibration = DensityCalibration(maximumDensity: sample)
            rolls[0].assets[2].isLocked = true
        }
        defer { library.close() }
        let store = library.store, before = store.rolls
        try await open(store)
        let session = try #require(store.whiteSource)
        #expect(session.choices.map(\.white.name) == ["White", "Other"])
        #expect(session.choices.map(\.hasSameStock) == [true, false] && session.choices.allSatisfy(\.hasSameCamera))
        #expect(session.selected == store.rolls[1].id && session.changes == 2)
        #expect(session.samples == [before[0].assets[0].id, before[0].assets[3].id])
        // Looking changes nothing.
        #expect(store.rolls == before && !library.history.canUndo)
        store.applyWhiteSource()
        #expect(store.whiteSource == nil && store.rolls[0].borrowedWhite?.name == "White")
        for index in [0, 3] { #expect(abs(try #require(lean(store, index)) - 1.6 / 1.2) < 0.001) }
        #expect(white(store, 1) == before[0].assets[1].adjustments.densityCalibration?.maximumDensity && white(store, 2) == nil)
        #expect(store.rolls[1] == before[1])
        library.history.undo()
        #expect(store.rolls == before)
        store.perform(.redo)
        #expect(white(store, 0)?.isRollWhite == true && store.rolls[0].borrowedWhite != nil)
        #expect(try library.saved()[0].adjustments.densityCalibration?.maximumDensity?.isRollWhite == true)
        let stored = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library.root.appendingPathComponent("library.json")))
        #expect(stored[0].borrowedWhite == store.rolls[0].borrowedWhite && stored[1].borrowedWhite == nil)
    }

    @Test func itStaysWithoutItsSourceAndCanBeGivenBack() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, before = store.rolls[0].assets.map(\.adjustments)
        try await open(store)
        store.applyWhiteSource()
        let taken = store.rolls[0]
        store.rolls.remove(at: 1)
        await store.selectAsset(taken.assets[0].id)
        try await library.settle()
        #expect(store.rolls[0].borrowedWhite == taken.borrowedWhite && white(store, 0) == taken.assets[0].adjustments.densityCalibration?.maximumDensity)
        #expect(store.densityInspector.maximumTitle.contains("White") && store.densityInspector.rollWhite)
        try await open(store)
        // The source is gone, so nothing is chosen for it.
        #expect(store.whiteSource?.current == "White" && store.whiteSource?.choices.map(\.white.name) == ["Other"] && store.whiteSource?.selected == nil)
        store.removeWhiteSource()
        #expect(store.rolls[0].borrowedWhite == nil && store.rolls[0].assets.map(\.adjustments) == before)
        library.history.undo()
        #expect(store.rolls[0].borrowedWhite == taken.borrowedWhite && lean(store, 0) != nil)
    }

    @Test func aPhotoDevelopedLaterTakesIt() async throws {
        let library = try await library { $0[0].assets[3].isConverted = false; $0[0].assets[3].filmAnalysis = nil }
        defer { library.close() }
        let store = library.store
        await library.engine.record(developed: Self.scan(blue: 0.7), forFile: "Warm4.png")
        try await open(store)
        store.applyWhiteSource()
        #expect(white(store, 3) == nil)
        await store.selectAsset(store.rolls[0].assets[3].id)
        try await library.settle()
        store.convertSelected()
        try await waitUntil { white(store, 3) != nil }
        #expect(abs(try #require(lean(store, 3)) - 1.6 / 1.2) < 0.001)
    }

    @Test func aSharedRangeTakesTheColourToo() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        #expect(store.perform(.sharedRange, source: .roll(store.rolls[0].id)))
        #expect(abs(try #require(lean(store, 0)) - 0.7 / 1.2) < 0.001)
        try await open(store)
        store.applyWhiteSource()
        for index in 0..<4 { #expect(abs(try #require(lean(store, index)) - 1.6 / 1.2) < 0.001) }
        #expect(store.sharesRange(store.rolls[0]))
    }

    @Test func picturesShowTheChoiceBeforeItIsMade() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await open(store)
        let id = try #require(store.whiteSource?.samples.first)
        _ = try await store.whiteSourcePicture(.before, of: id)
        _ = try await store.whiteSourcePicture(.after, of: id)
        #expect(await library.engine.variants == 2)
        store.endWhiteSource()
        await #expect(throws: CancellationError.self) { try await store.whiteSourcePicture(.after, of: id) }
    }

    @Test func withoutACandidateItSaysSo() async throws {
        let library = try await library { rolls in
            rolls.removeSubrange(1...2)
            for index in rolls[1].assets.indices { rolls[1].assets[index].isConverted = false }
        }
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.whiteSource, source: .roll(store.rolls[1].id)))
        #expect(store.whiteSourceRefusal(ofRoll: store.rolls[1].id) != nil)
        try await open(store)
        #expect(store.whiteSource?.choices.isEmpty == true && store.whiteSourceSummary.contains("3"))
        store.applyWhiteSource()
        #expect(store.whiteSource != nil && store.rolls[0].borrowedWhite == nil)
    }
}
