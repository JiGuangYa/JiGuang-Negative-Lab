import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
@Suite("Faded colour tool", .serialized)
struct FadeStoreTests {
    /// Greys from dark to light on film whose yellow layer kept `blue`.
    private nonisolated static func picture(blue: Double) -> @Sendable (FilmAdjustments) -> PrintRaster {
        { adjustments in
            let curve = adjustments.toneCurve ?? ToneCurve(), width = 200, height = 100
            let row = (0..<width).flatMap { x -> [UInt8] in
                let light = 0.9 * exp(-4 * Double(x) / Double(width))
                let color = [(light, curve.red), (light, curve.green), (pow(light, blue), curve.blue)]
                return color.map { UInt8((255 * ToneCurve.values($0.1, at: [ColorScience.encodeSRGB($0.0)])[0]).rounded()) } + [255]
            }
            return PrintRaster(width: width, height: height, rgba: (0..<height).flatMap { _ in row })!
        }
    }

    /// Yellow is as faded in B as in A and C; D is one flat colour.
    private func open(_ prepare: (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"], prepare: prepare)
        for (name, blue) in [("A.png", 0.6), ("B.png", 0.7), ("C.png", 0.65)] {
            await library.engine.record(preview: Self.picture(blue: blue), forFile: name)
        }
        library.store.perform(.restoreFade)
        try await settle(library.store)
        return library
    }

    private func settle(_ store: LibraryStore) async throws {
        for _ in 0..<3_000 where store.fade?.isBusy == true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.fade?.isBusy != true)
        await store.awaitPreview()
    }

    private func curves(_ store: LibraryStore) -> [ToneCurve?] { store.allAssets.map(\.adjustments.toneCurve) }

    @Test func onePhotoIsRestoredInOneStep() async throws {
        let master = CurveStyle.soft.points
        let library = try await open { $0[0].adjustments.toneCurve = ToneCurve(master: master) }
        defer { library.close() }
        let store = library.store
        #expect(store.spatialEditingMode == .fade && store.fade?.phase == .ready)
        let full = store.toneCurve
        #expect(full.master == master && ToneCurve.isLine(full.red) && !ToneCurve.isLine(full.blue))
        store.setFadeStrength(0.5)
        #expect(ToneCurve.values(store.toneCurve.blue, at: [0.4])[0] > ToneCurve.values(full.blue, at: [0.4])[0])
        store.setFadeStrength(0)
        #expect(ToneCurve.isLine(store.toneCurve.blue))
        store.setFadeStrength(1)
        #expect(store.toneCurve == full)
        #expect(store.routeShortcut("return"))
        #expect(store.fade == nil && store.spatialEditingMode == .none && store.toneCurve == full)
        #expect(store.statusNotice.parts.first?.key == "studio.fadeKept")
        library.undo()
        #expect(store.toneCurve == ToneCurve(master: master) && !library.history.canUndo)
        #expect(curves(store).dropFirst().allSatisfy { $0 == nil })
    }

    @Test func escapeTakesItBack() async throws {
        let library = try await open()
        defer { library.close() }
        #expect(curves(library.store)[0] != nil)
        #expect(library.store.routeShortcut("escape"))
        #expect(curves(library.store) == [nil, nil, nil, nil] && library.store.fade == nil && !library.history.canUndo)
    }

    @Test func theRollTakesTheMiddleOfItsPhotos() async throws {
        let bent = ToneCurve(red: CurveStyle.bright.points)
        let library = try await open { $0[1].adjustments.toneCurve = bent }
        defer { library.close() }
        let store = library.store
        #expect(store.fadeGroup.count == 4 && store.fadeTargets.isEmpty)
        store.estimateFadeOfGroup()
        #expect(store.fade?.isBusy == true)
        try await settle(store)
        // D says nothing about it, B keeps its own curves.
        #expect(store.fade?.group?.unclear == ["D.png"])
        #expect(store.fadeSummary.contains("按 3 张估算") && store.fadeSummary.contains("1 张"))
        #expect(store.fadeTargets.map(\.filename) == ["A.png", "C.png", "D.png"])
        store.applyFadeToGroup()
        let after = curves(store)
        #expect(after[0] != nil && after[0] == after[2] && after[0] == after[3] && after[1] == bent)
        #expect(store.fade == nil && store.spatialEditingMode == .none)
        #expect(store.statusNotice.parts.first?.key == "studio.fadeAppliedSome")
        library.undo()
        #expect(curves(store) == [nil, bent, nil, nil] && !library.history.canUndo)
        store.perform(.redo)
        #expect(curves(store) == after)
    }

    @Test func withoutGreysNothingChanges() async throws {
        let library = try await open()
        defer { library.close() }
        let store = library.store
        store.finishSpatialEditing()
        await store.selectAsset(store.allAssets[3].id)
        try await library.settle()
        store.perform(.restoreFade)
        try await settle(store)
        #expect(store.fade?.phase == .unclear && curves(store)[3] == nil && store.fadeSummary.contains("灰色太少"))
        store.setFadeStrength(0.5)
        #expect(curves(store)[3] == nil)
        store.finishSpatialEditing()
        #expect(store.statusNotice.parts.first?.key == "studio.fadeNothing")
    }

    @Test func leavingThePhotoStopsMeasuring() async throws {
        let library = try await open()
        defer { library.close() }
        let store = library.store
        store.estimateFadeOfGroup()
        await store.selectAsset(store.allAssets[1].id)
        try await library.settle()
        #expect(store.fade == nil && store.spatialEditingMode == .none && curves(store)[1] == nil)
    }

    @Test func existingCurvesAreAskedAboutAndBlackAndWhiteHasNoDyes() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) {
            $0[0].adjustments.toneCurve = ToneCurve(red: CurveStyle.bright.points)
            $0[1].adjustments.monochrome = MonochromeSettings()
        }
        defer { library.close() }
        let store = library.store
        store.perform(.restoreFade)
        #expect(library.platform.prompts == [.replaceChannelCurves] && store.fade == nil)
        library.platform.answers = [""]
        store.perform(.restoreFade)
        #expect(store.fade != nil)
        store.discardFade()
        await store.selectAsset(store.allAssets[1].id)
        #expect(!store.canPerform(.restoreFade) && store.refusal(of: .restoreFade)?.parts.first?.key == "studio.fadeMono")
    }
}
