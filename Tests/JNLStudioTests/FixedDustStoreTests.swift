import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
@Suite("Fixed dust of a roll")
struct FixedDustStoreTests {
    /// Another scene for each seed; specks are at the same places of the scan.
    private static func scan(_ seed: Int, specks: [(x: Double, y: Double)] = [(90, 60), (260, 170)], width: Int = 360) -> ScanMap {
        let height = 240, a = Double(seed) * 1.7, b = 0.012 + 0.007 * Double(seed % 3), c = 0.03 - 0.006 * Double(seed % 4)
        var noise = UInt64(seed + 1) &* 0x9E37_79B9_7F4A_7C15 | 1, rgba: [Float] = []
        for y in 0..<height {
            for x in 0..<width {
                noise ^= noise << 13; noise ^= noise >> 7; noise ^= noise << 17
                var density = 0.7 + 0.2 * sin(b * Double(x) + a) + 0.2 * sin(c * Double(y) + a * 2) + Double(noise % 1000) / 1000 * 0.01
                for speck in specks { density += 0.15 * max(0, min(1, 3.5 - hypot(Double(x) + 0.5 - speck.x, Double(y) + 0.5 - speck.y))) }
                let light = Float(0.5 * pow(10, -density))
                rgba += [light, light * 0.6, light * 0.4, 1]
            }
        }
        return ScanMap(width: width, height: height, rgba: rgba)!
    }

    private static let names = ["A.png", "B.png", "C.png", "D.png", "E.png", "F.png"]

    private func library(_ names: [String] = names, prepare: (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(names, prepare: prepare)
        for (index, name) in names.enumerated() { await library.engine.record(Self.scan(index), forFile: name) }
        return library
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private func spots(_ store: LibraryStore) -> [Int] { store.allAssets.map { $0.adjustments.healSpots?.count ?? 0 } }

    @Test func aRollIsRepairedInOneStep() async throws {
        let library = try await library { assets in
            // Turns do not move what lies on the sensor.
            assets[1].adjustments.rotationQuarterTurns = 1
            assets[2].adjustments.straightenDegrees = 2
        }
        defer { library.close() }
        let store = library.store
        #expect(store.canPerform(.fixedDust))
        store.perform(.fixedDust)
        #expect(store.fixedDust?.phase == .looking && !store.fixedDustSummary.isEmpty)
        try await waitUntil { store.fixedDust?.phase != .looking }
        let session = try #require(store.fixedDust)
        #expect(session.phase == .found && session.finds.count == 2 && session.changes == 6 && session.leftOut == 0)
        // The map has its origin at the top.
        #expect(session.finds.contains { abs($0.center.x - 0.25) < 0.01 && abs($0.center.y - 0.25) < 0.01 })
        #expect(spots(store) == [0, 0, 0, 0, 0, 0])

        store.includeAllFixedDust(false)
        #expect(store.fixedDust?.changes == 0)
        store.applyFixedDust()
        #expect(store.fixedDust != nil && spots(store) == [0, 0, 0, 0, 0, 0])
        let first = try #require(session.finds.first { $0.center.x < 0.5 })
        store.includeFixedDust(first.id, true)
        store.applyFixedDust()
        #expect(store.fixedDust == nil && spots(store) == [1, 1, 1, 1, 1, 1])
        for asset in store.allAssets {
            let spot = try #require(asset.adjustments.healSpots?.first)
            #expect(abs(spot.anchor.x - 0.25) < 0.01 && abs(spot.anchor.y - 0.75) < 0.01)
            #expect(spot.isEnabled && !spot.needsReview && spot.source != spot.anchor)
        }
        library.undo()
        #expect(spots(store) == [0, 0, 0, 0, 0, 0])
        store.perform(.redo)

        // Places that are repaired are not offered again.
        store.perform(.fixedDust)
        try await waitUntil { store.fixedDust?.phase != .looking }
        #expect(store.fixedDust?.finds.count == 1)
        store.applyFixedDust()
        #expect(spots(store) == [2, 2, 2, 2, 2, 2])
        store.perform(.fixedDust)
        try await waitUntil { store.fixedDust?.phase != .looking }
        #expect(store.fixedDust?.phase == .repaired)
        store.endFixedDust()
        #expect(store.fixedDust == nil)
    }

    @Test func lockedPhotosAndOtherSizesStayAsTheyAre() async throws {
        let library = try await library { $0[0].isLocked = true }
        defer { library.close() }
        let store = library.store
        await library.engine.record(Self.scan(5, width: 200), forFile: "F.png")
        store.perform(.fixedDust, source: .roll(store.rolls[0].id))
        try await waitUntil { store.fixedDust?.phase != .looking }
        #expect(store.fixedDust?.changes == 4 && store.fixedDust?.leftOut == 1)
        store.applyFixedDust()
        #expect(spots(store) == [0, 2, 2, 2, 2, 0])
    }

    @Test func littleOrCleanFilmChangesNothing() async throws {
        let few = try await library(["A.png", "B.png", "C.png"])
        defer { few.close() }
        #expect(!few.store.canPerform(.fixedDust) && few.store.refusal(of: .fixedDust) != nil)
        few.store.perform(.fixedDust)
        #expect(few.store.fixedDust == nil)

        let library = try await library()
        defer { library.close() }
        let store = library.store
        for (index, name) in Self.names.enumerated() { await library.engine.record(Self.scan(index, specks: []), forFile: name) }
        store.perform(.fixedDust)
        try await waitUntil { store.fixedDust?.phase != .looking }
        #expect(store.fixedDust?.phase == .clean)
        store.endFixedDust()
        // Six times the same scene proves nothing.
        for name in Self.names { await library.engine.record(Self.scan(1), forFile: name) }
        store.perform(.fixedDust)
        try await waitUntil { store.fixedDust?.phase != .looking }
        #expect(store.fixedDust?.phase == .few)
        store.applyFixedDust()
        #expect(spots(store) == [0, 0, 0, 0, 0, 0])
        // Closing stops the search.
        store.endFixedDust()
        store.perform(.fixedDust)
        store.endFixedDust()
        #expect(store.fixedDust == nil && store.fixedDustTask == nil)
    }
}
