import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// Photos brought to the look of the one in front.
@MainActor
@Suite("Match to a reference", .serialized)
struct MatchTests {
    /// Greys, or leaves, that answer exposure, temperature and tint like the
    /// renderers do: a higher temperature is bluer, a higher tint greener.
    private nonisolated static func picture(_ light: Double, warm: Double = 0, leaves: Bool = false) -> @Sendable (FilmAdjustments) -> PrintRaster {
        { adjustments in
            let width = 60, height = 40, gain = light * pow(2, adjustments.exposure)
            let kelvin = adjustments.temperature / 1_000, tint = adjustments.tint / 100
            var rgba: [UInt8] = []
            for index in 0..<(width * height) {
                let grey = 0.08 + 0.4 * Double(index % 13) / 12
                let paint = leaves ? (grey * 0.45, grey, grey * 0.12) : (grey, grey, grey)
                let colour = (paint.0 * (1 + warm - 0.07 * kelvin - 0.45 * tint), paint.1 * (1 + 0.2 * tint), paint.2 * (1 - warm + 0.13 * kelvin - 0.35 * tint))
                for value in [colour.0, colour.1, colour.2] {
                    rgba.append(UInt8((255 * min(1, max(0, ColorScience.encodeSRGB(value * gain)))).rounded()))
                }
                rgba.append(255)
            }
            return PrintRaster(width: width, height: height, rgba: rgba)!
        }
    }

    private static let names = ["Ref.png", "Dark.png", "Warm.png", "Leaves.png", "Raw.png"]

    private func library(edit: (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(Self.names) { assets in
            for index in assets.indices { assets[index].isConverted = index != 4 }
            edit(&assets)
        }
        let engine = library.engine
        await engine.record(picture: Self.picture(1), forFile: "Ref.png")
        await engine.record(picture: Self.picture(0.6), forFile: "Dark.png")
        await engine.record(picture: Self.picture(0.9, warm: 0.05), forFile: "Warm.png")
        await engine.record(picture: Self.picture(0.7, leaves: true), forFile: "Leaves.png")
        return library
    }

    private func open(_ store: LibraryStore, _ indices: [Int] = [0, 1, 2, 3, 4]) async throws {
        let ids = store.allAssets.map(\.id)
        await store.selectAsset(ids[indices[0]])
        store.selectedAssetIDs = Set(indices.map { ids[$0] })
        #expect(store.perform(.matchReference))
        for _ in 0..<1_000 where store.match?.pending != 0 { try await Task.sleep(for: .milliseconds(3)) }
        #expect(store.match?.pending == 0)
    }

    private func values(_ store: LibraryStore) -> [LookMatch.Values] { store.allAssets.map { LookMatch.Values($0.adjustments) } }

    @Test func aSelectionTakesTheLookOfTheReferenceInOneStep() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, before = store.allAssets.map(\.adjustments)
        try await open(store)
        let session = try #require(store.match)
        // The reference is not among them; the undeveloped one is counted.
        #expect(session.frames.count == 3 && session.leftOut == 1)
        let found = Dictionary(uniqueKeysWithValues: session.frames.map { ($0.id, session.status($0)) })
        #expect(store.allAssets.map { found[$0.id] } == [nil, .matched, .matched, .light, nil])
        #expect(store.allAssets.map(\.adjustments) == before)
        store.applyMatch()
        #expect(store.match == nil && store.statusNotice.text.contains("3 张"))
        let after = values(store)
        #expect(after[0] == LookMatch.Values(before[0]) && after[4] == LookMatch.Values(before[4]))
        #expect(abs(after[1].exposure - before[1].exposure - 0.74) < 0.12)
        #expect(abs(after[1].temperature - before[1].temperature) < 80)
        // Too warm, so a higher, bluer value.
        #expect(after[2].temperature > before[2].temperature + 150)
        #expect(after[3].temperature == before[3].temperature && after[3].tint == before[3].tint && after[3].exposure > before[3].exposure)
        // Nothing else was touched.
        for (now, then) in zip(store.allAssets.map(\.adjustments), before) {
            var now = now
            LookMatch.Values(then).apply(to: &now)
            #expect(now == then)
        }
        library.undo()
        #expect(store.allAssets.map(\.adjustments) == before)
    }

    @Test func switchesAndStrengthNeedNoNewComparison() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, start = values(store)
        try await open(store, [0, 1, 2])
        let count = await library.engine.variants
        let full = try #require(store.match?.values(store.match!.frames[1]))
        store.setMatch(strength: 0.5)
        let half = try #require(store.match?.values(store.match!.frames[1]))
        #expect(abs(half.temperature - (full.temperature + start[2].temperature) / 2) <= 1)
        store.setMatch(colour: false)
        #expect(store.match?.values(store.match!.frames[1])?.temperature == start[2].temperature)
        store.setMatch(brightness: false)
        #expect(store.match?.changes.isEmpty == true)
        store.applyMatch()
        #expect(store.match != nil)
        #expect(await library.engine.variants == count)
        store.endMatch()
        #expect(values(store) == start && library.history.canUndo == false)
    }

    @Test func itsPicturesFollowTheSwitches() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await open(store, [0, 1])
        let id = store.allAssets[1].id
        func lightness(_ side: MatchPicture) async throws -> Double {
            let image = try await store.matchPicture(side, of: id)
            return try #require(LookMatch.Look(library.engine.raster(image))).lightness
        }
        let before = try await lightness(.before), after = try await lightness(.after)
        #expect(after > before + 5)
        store.setMatch(brightness: false)
        #expect(try await abs(lightness(.after) - before) < 1)
        store.endMatch()
        await #expect(throws: CancellationError.self) { try await store.matchPicture(.before, of: id) }
    }

    @Test func monochromeAndPausedPhotosKeepTheirColour() async throws {
        let library = try await library { assets in
            assets[1].adjustments.monochrome = MonochromeSettings()
            assets[2].adjustments.pausedSections = [.tone]
        }
        defer { library.close() }
        let store = library.store, start = values(store)
        try await open(store, [0, 1, 2])
        let session = try #require(store.match)
        #expect(session.status(session.frames[0]) == .light)
        store.applyMatch()
        #expect(values(store)[1].temperature == start[1].temperature && values(store)[1].exposure > start[1].exposure)
        #expect(values(store)[2].exposure == start[2].exposure && values(store)[2].temperature != start[2].temperature)
    }

    @Test func aPhotoThatCannotBeReadIsLeftAlone() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, start = values(store)
        await library.engine.refuse(["Dark.png"])
        try await open(store, [0, 1, 2])
        #expect(store.match.map { $0.status($0.frames[0]) } == .failed)
        store.applyMatch()
        #expect(values(store)[1] == start[1] && values(store)[2] != start[2])
    }

    @Test func itSaysWhyItCannotStart() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, ids = store.allAssets.map(\.id)
        await store.selectAsset(ids[0])
        #expect(!store.canPerform(.matchReference) && store.refusal(of: .matchReference)?.parts.first?.key == "studio.matchSelect")
        store.selectedAssetIDs = [ids[0], ids[4]]
        #expect(store.refusal(of: .matchReference)?.parts.first?.key == "studio.matchNone")
        #expect(!store.canPerform(.matchReference, source: .photo(ids[1])))
        await store.selectAsset(ids[4])
        store.selectedAssetIDs = [ids[1], ids[4]]
        #expect(store.refusal(of: .matchReference)?.parts.first?.key == "studio.matchReference")
        #expect(store.consistencyMatchRefusal != nil)
        store.matchConsistencyOutliers()
        #expect(store.match == nil)
    }
}
