import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
@Suite(.serialized)
struct MeasuredFilmEdgeStoreTests {
    @Test func cancelledReadEvenAfterDecodeLeavesNoUndoStep() async throws {
        let library = try await DarkroomLibrary(["A.png"]) { $0[0].filmAnalysis = .fallback }
        defer { library.close() }
        let store = library.store, id = library.asset.id
        let before = store.editPosition
        await library.engine.record(edge: testFilmEdge(of: id), forFile: "A.png")
        await TestEngine.$beforeEdge.withValue({
            #expect(store.filmEdgeMeasurement.phase == .measuring)
            store.cancelFilmEdgeMeasurement()
        }) {
            store.measureFilmEdgeSource(id)
            await store.filmEdgeMeasurementTask?.value
        }
        #expect(store.filmEdgeMeasurement.phase == .cancelled)
        #expect(store.rolls[0].filmEdgeSource == nil && store.editPosition == before)
    }

    @Test func aSourceCannotCrossRollOrBecomeASlideOrStripChild() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) {
            for i in $0.indices { $0[i].filmAnalysis = .fallback }
            $0[1].isSlide = true
            $0[2].sourceCrop = .init(x: 0.2, y: 0, width: 0.5, height: 1)
        }
        defer { library.close() }
        let store = library.store, id = library.photo(0).id
        let other = FilmAsset(url: library.root.appendingPathComponent("foreign.tif"), isConverted: true)
        store.rolls.append(FilmRoll(name: "Other", sourceFolder: library.root, assets: [other]))
        for (source, expected) in [(other.id, "outsideRoll"), (library.photo(1).id, "slide"), (library.photo(2).id, "noCandidate")] {
            store.measureFilmEdgeSource(source)
            #expect(store.filmEdgeMeasurement.phase == .refused && store.filmEdgeMeasurement.reason == expected)
        }
        await library.engine.record(edge: testFilmEdge(of: id), forFile: "A.png")
        await TestEngine.$beforeEdge.withValue({ store.mutateAsset(id) { $0.isSlide = true } }) {
            store.measureFilmEdgeSource(id)
            await store.filmEdgeMeasurementTask?.value
        }
        #expect(store.filmEdgeMeasurement.reason == "sourceChanged" && store.rolls[0].filmEdgeSource == nil)
    }

    @Test func protectedLibraryRejectsAnEdgeAndPhotoChange() async throws {
        let library = try await DarkroomLibrary(["A.png"]) { $0[0].filmAnalysis = .fallback }
        defer { library.close() }
        let store = library.store, before = library.asset
        await library.engine.record(edge: testFilmEdge(of: before.id), forFile: "A.png")
        store.libraryRecoveryInfo = .init(message: "Protected", backupDate: nil)
        defer { store.libraryRecoveryInfo = nil }
        store.setFilmEdgeChoice(.roll)
        store.measureFilmEdgeSource(before.id)
        await store.filmEdgeMeasurementTask?.value
        #expect(store.filmEdgeMeasurement.phase == .refused)
        #expect(store.rolls[0].filmEdgeSource == nil)
        #expect(library.asset.adjustments.resolvedFilmEdgeChoice == before.adjustments.resolvedFilmEdgeChoice)
    }

    @Test func removingWhileAReplacementIsReadCannotBringTheEdgeBack() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[0].filmAnalysis = .fallback }
        defer { library.close() }
        let store = library.store, roll = store.rolls[0], id = roll.assets[0].id
        #expect(store.setFilmEdgeSource(testFilmEdge(of: roll.assets[1].id), ofRoll: roll.id))
        await library.engine.record(edge: testFilmEdge(of: id), forFile: "A.png")
        await TestEngine.$beforeEdge.withValue({ store.removeFilmEdgeSource() }) {
            store.measureFilmEdgeSource(id)
            await store.filmEdgeMeasurementTask?.value
        }
        #expect(store.rolls[0].filmEdgeSource == nil)
        #expect(store.filmEdgeMeasurement.phase == .idle)
    }

    @Test func stripVariantsIncludeTheChosenMount() async throws {
        let library = try await DarkroomLibrary(["A.png"]) { $0[0].adjustments.setFilmEdgeChoice(.roll) }
        defer { library.close() }
        let store = library.store, roll = store.rolls[0], edge = testFilmEdge(of: library.asset.id)
        try #require(store.setFilmEdgeSource(edge, ofRoll: roll.id))
        await library.engine.record(picture: { _ in
            PrintRaster(width: FilmEdgeRenderContext.source?.assetID == edge.assetID ? 100 : 80,
                        height: 60, color: .init(red: 0, green: 0, blue: 0))
        }, forFile: "A.png")
        store.openTestStrip()
        let values = try #require(store.testStrip?.values)
        let variant = try await store.testStripImage(values)
        #expect(variant.width == 100)
        let bare = try await store.variantImage(of: library.asset, maxDimension: 128)
        #expect(bare.width == 80)
    }

    @Test func queuedEdgeAndRecordKeepTheSourceAtConfirmation() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[0].adjustments.setFilmEdgeChoice(.roll) }
        defer { library.close() }
        let store = library.store, roll = store.rolls[0]
        let first = testFilmEdge(of: roll.assets[0].id), second = testFilmEdge(of: roll.assets[1].id)
        try #require(store.setFilmEdgeSource(first, ofRoll: roll.id))
        var rendered: UUID?
        await TestEngine.$beforeExport.withValue({ rendered = FilmEdgeRenderContext.source?.assetID }) {
            store.enqueueExports([roll.assets[0]], recipe: .standardJPEG, folder: library.root.appendingPathComponent("out"))
            // Both changes happen on the main actor before the queue can start.
            #expect(store.setFilmEdgeSource(second, ofRoll: roll.id))
            await store.exportQueueTask?.value
        }
        #expect(rendered == first.assetID)
        #expect(library.photo(0).lastExport?.filmEdge == first.identity)
        #expect(library.state(0) == .changed)
    }

    @Test func staleApertureCannotReplaceAnEdge() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[0].filmAnalysis = .fallback }
        defer { library.close() }
        let store = library.store, roll = store.rolls[0], id = roll.assets[0].id
        let old = testFilmEdge(of: roll.assets[1].id)
        #expect(store.setFilmEdgeSource(old, ofRoll: roll.id))
        await library.engine.record(edge: testFilmEdge(of: id), forFile: "A.png")
        await TestEngine.$beforeEdge.withValue({
            store.mutateAsset(id) { $0.filmAnalysis?.manualAperture = .init(x: 0.2, y: 0.2, width: 0.6, height: 0.6) }
        }) {
            store.measureFilmEdgeSource(id)
            await store.filmEdgeMeasurementTask?.value
        }
        #expect(store.rolls[0].filmEdgeSource?.assetID == old.assetID)
        #expect(store.filmEdgeMeasurement.phase == .refused)
    }
}
