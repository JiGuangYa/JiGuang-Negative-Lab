import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct CopyCheckStoreTests {
    @Test func explicitReadOnlyAndDeduplicated() async throws {
        // A virtual copy schedules thumbnail renders, which may save a
        // missing analysis. Start with a completely measured library so the
        // whole-roll equality check isolates writes made by this diagnostic.
        var measured = FilmAnalysis.fallback
        measured.manualAperture = .wholeFrame
        measured.rawDecodeRevision = .extendedHighlights
        measured.densityStatistics = DensityStatistics(
            filmBaseLinear: RGBValue(red: 0.4, green: 0.3, blue: 0.2),
            maximumDensityLinear: RGBValue(red: 0.04, green: 0.03, blue: 0.02),
            apertureSampleCount: 1_000, filmBaseSampleCount: 100, filmBaseSource: .filmBorder,
            rawDecodeRevision: .extendedHighlights)
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { assets in
            for i in assets.indices { assets[i].filmAnalysis = measured }
            assets[1].url = assets[0].url
            assets[2].isLocked = true
        }
        defer { library.close() }
        let store = library.store
        #expect(store.perform(.virtualCopy))
        try await library.settle()
        let before = store.rolls
        #expect(store.copyCheck == nil)
        store.openCopyCheck()
        #expect(store.copyCheck?.total == 0 && store.copyCheckTask == nil)
        let readings = await library.engine.scanMaps
        store.measureCopy(blank: false)
        #expect(store.copyCheck?.total == 2)
        await store.copyCheckTask?.value
        #expect(await library.engine.scanMaps - readings == 2)
        #expect(store.copyCheck?.result == "copyCheck.detail")
        #expect(store.rolls == before)
        store.closeCopyCheck()
        #expect(store.copyCheck == nil)
        library.undo()
        let copies = store.rolls[0].assets.filter { $0.isVirtualCopy }
        #expect(copies.isEmpty)
    }

    @Test func cancelAndChangedSourceNeverPublishOldWork() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.openCopyCheck()
        // Both changes run on the main actor before the scheduled read can resume.
        store.measureCopy(blank: false)
        let first = try #require(store.copyCheckTask)
        store.cancelCopyCheck()
        await first.value
        #expect(store.copyCheck?.result == "copyCheck.cancelled" && store.copyCheckTask == nil)
        store.measureCopy(blank: true)
        let second = try #require(store.copyCheckTask)
        store.mutateAsset(library.asset.id) { $0.adjustments.rotationQuarterTurns = 1 }
        await second.value
        #expect(store.copyCheck?.result == "copyCheck.changed")
        store.measureCopy(blank: true)
        let third = try #require(store.copyCheckTask)
        store.closeCopyCheck()
        await third.value
        #expect(store.copyCheck == nil && store.copyCheckTask == nil)
    }

    @Test func blankUsesTheActualApertureBeforeFinalCropAndShowsTheViewedSide() async throws {
        let library = try await DarkroomLibrary(["A.png"]) {
            var analysis = FilmAnalysis.fallback
            analysis.manualAperture = NormalizedRect(x: 0.15, y: 0.24, width: 0.7, height: 0.68)
            $0[0].filmAnalysis = analysis
            $0[0].adjustments.rotationQuarterTurns = 1
            $0[0].adjustments.crop = FrameCrop(rect: .init(x: 0.4, y: 0.45, width: 0.2, height: 0.1))
            $0[0].adjustments.preserveSprockets = true
        }
        defer { library.close() }
        var pixels = [Float]()
        for y in 0..<240 {
            for x in 0..<360 {
                let inside = (54..<306).contains(x) && (20..<182).contains(y)
                let value: Float = inside ? 0.25 * exp2(Float(x - 54) / 252) : 1
                pixels += [value, value, value, 1]
            }
        }
        let scan = try #require(ScanMap(width: 360, height: 240, rgba: pixels))
        await library.engine.scan(scan, forFile: "A.png")
        let store = library.store, before = store.rolls
        store.openCopyCheck()
        store.measureCopy(blank: true)
        await store.copyCheckTask?.value
        let result = try #require(store.copyCheck)
        #expect(result.result == "copyCheck.dimmer" && result.locations == ["copyCheck.top"])
        #expect(result.differenceEV == "0.75" && result.completed == 1)
        #expect(store.rolls == before && !library.history.canUndo)
    }

    @Test func aLateReadCannotReplaceAnotherRun() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.openCopyCheck()
        var reached = false
        await TestEngine.$beforeMetadata.withValue({ _ in
            guard !reached else { return }
            reached = true
            #expect(store.copyCheck?.total == 2)
            store.cancelCopyCheck()
            store.measureCopy(blank: true)
        }) {
            store.measureCopy(blank: false)
            await store.copyCheckTask?.value
        }
        await store.copyCheckTask?.value
        #expect(reached && store.copyCheck?.total == 1 && store.copyCheck?.result == "copyCheck.blankNeeded")
    }

    @Test func offlineAndReplacedFiles() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, url = library.asset.url
        store.openCopyCheck()
        await TestEngine.$beforeMetadata.withValue({ file in
            guard file == url else { return }
            do { try Data([1, 2, 3]).write(to: url, options: .atomic) } catch { Issue.record(error) }
        }) {
            store.measureCopy(blank: true)
            await store.copyCheckTask?.value
        }
        #expect(store.copyCheck?.result == "copyCheck.changed")
        try FileManager.default.removeItem(at: url)
        store.measureCopy(blank: true)
        await store.copyCheckTask?.value
        #expect(store.copyCheck?.result == "copyCheck.unreadable")
        #expect(!library.history.canUndo)
    }
}
