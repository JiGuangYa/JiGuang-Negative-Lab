import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct ScanCheckStoreTests {
    /// Film whose clear parts reach `light` in red.
    private func film(_ light: Float) throws -> ScanMap {
        var pixels: [Float] = []
        for y in 0..<200 {
            for x in 0..<300 {
                let through: Float = (x / 10 + y / 10).isMultiple(of: 2) ? 1 : 0.3
                pixels += [min(1, light * through), min(1, light * 0.5 * through), min(1, light * 0.3 * through), 1]
            }
        }
        return try #require(ScanMap(width: 300, height: 200, rgba: pixels))
    }

    private func checkAll(_ store: LibraryStore) async throws {
        store.lastUndoRegistration = .distantPast
        for _ in 0..<400 {
            if await store.checkNextScan() { continue }
            if !store.isRendering { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("The checks never ended.")
    }

    @Test func overexposedScansAreMarkedOnceAndKeepWorking() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        await library.engine.scan(try film(0.6), forFile: "A.png")
        await library.engine.scan(try film(1.8), forFile: "B.png")
        await library.engine.scan(try film(0.6), forFile: "C.png")
        try await library.settle()
        try await checkAll(store)
        let photos = store.rolls[0].assets
        #expect(photos.map { store.scanWarnings(of: $0) } == [[], [.clipped], []])
        #expect(store.scanWarningText(of: photos[0]) == nil)
        #expect(store.assetDescription(photos[1], index: 1).contains("翻拍过曝"))
        // It is known now, and nothing about it is stored or undone.
        let count = await library.engine.scanMaps
        #expect(await store.checkNextScan() == false)
        #expect(await library.engine.scanMaps == count && !library.history.canUndo)
        // A version of the photo is the same scan.
        await store.selectAsset(ids[1])
        #expect(store.perform(.virtualCopy))
        #expect(store.rolls[0].assets.filter { store.scanWarnings(of: $0) == [.clipped] }.count == 2)
        #expect(store.canPerform(.convert))
    }

    @Test func aSlideMayBeWhiteAndAnotherFrameIsMeasuredAgain() async throws {
        let library = try await DarkroomLibrary(["A.png"]) { $0[0].isSlide = true }
        defer { library.close() }
        let store = library.store
        await library.engine.scan(try film(1.8), forFile: "A.png")
        try await library.settle()
        try await checkAll(store)
        #expect(store.scanWarnings.isEmpty)
        store.mutateAsset(store.rolls[0].assets[0].id) { $0.isSlide = nil }
        try await checkAll(store)
        #expect(store.scanWarnings(of: store.rolls[0].assets[0]) == [.clipped])
    }

    @Test func theChecksWaitWhileTheUserWorks() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        store.lastUndoRegistration = .now.addingTimeInterval(60)
        #expect(await store.checkNextScan() == false)
        #expect(await library.engine.scanMaps == 0)
    }
}
