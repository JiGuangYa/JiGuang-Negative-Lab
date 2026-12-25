import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
@Suite("Two-point grey tool", .serialized)
struct GreyPairTests {
    /// Darker to lighter from left to right, green in the shadows and magenta
    /// in the highlights. The curves act on it as in the renderers.
    private nonisolated static let picture: @Sendable (FilmAdjustments) -> PrintRaster = { adjustments in
        var bytes: [UInt8] = []
        let curve = adjustments.toneCurve ?? ToneCurve(), width = 200, height = 100
        let row = (0..<width).flatMap { x -> [UInt8] in
            let level = 0.1 + 0.8 * Double(x) / Double(width), lean = 0.05 * (0.5 - level)
            let color = [(level - lean, curve.red), (level + lean, curve.green), (level - lean, curve.blue)]
            return color.map { UInt8((255 * ToneCurve.values($0.1, at: [$0.0])[0]).rounded()) } + [255]
        }
        for _ in 0..<height { bytes += row }
        return PrintRaster(width: width, height: height, rgba: bytes)!
    }

    private func open(_ prepare: (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"], prepare: prepare)
        await library.engine.record(preview: Self.picture, forFile: "A.png")
        library.store.perform(.greyPair)
        try await settle(library.store)
        return library
    }

    private func settle(_ store: LibraryStore) async throws {
        for _ in 0..<1_000 where store.greyPair?.isMeasuring == true { try await Task.sleep(for: .milliseconds(3)) }
        // Measuring ends just before the points are solved.
        for _ in 0..<1_000 where store.greyPair?.points.count == 2 && store.greyPair?.solution == nil && store.greyPair?.refusal == nil {
            try await Task.sleep(for: .milliseconds(3))
        }
        await store.awaitPreview()
    }

    private func place(_ x: Double, on store: LibraryStore) async throws {
        store.placeGreyPoint(store.previewCoordinateMapper.sourcePoint(forDisplayPoint: .init(x: x, y: 0.5)))
        try await settle(store)
    }

    @Test func twoClicksInAnyOrderMakeOneStep() async throws {
        let library = try await open()
        defer { library.close() }
        let store = library.store, before = store.allAssets.map(\.adjustments)
        #expect(store.spatialEditingMode == .greyPair && store.greyPair?.points.isEmpty == true)
        try await place(0.88, on: store)
        #expect(store.allAssets.map(\.adjustments) == before && !library.history.canUndo)
        try await place(0.12, on: store)
        let solution = try #require(store.greyPair?.solution)
        #expect(store.greyPair?.darkIndex == 1 && solution.dark.cast == .green && solution.light.cast == .magenta)
        #expect(store.greyPairSummary.hasPrefix("暗部偏绿 ") && store.greyPairSummary.contains(" → 0，亮部偏洋红 "))
        let curve = store.toneCurve
        #expect(curve.master == ToneCurve.line && curve.green[1].y < curve.green[1].x && curve.green[2].y > curve.green[2].x)
        // The picture is measured before its curves, so dragging does not drift.
        let dark = store.greyPair!.points[1]
        store.moveGreyPoint(1, to: .init(x: dark.x + 0.05, y: dark.y))
        try await settle(store)
        #expect(store.toneCurve != curve)
        store.moveGreyPoint(1, to: dark)
        try await settle(store)
        #expect(store.toneCurve == curve)
        // A third click moves the nearest.
        try await place(0.2, on: store)
        #expect(store.greyPair?.points.count == 2 && store.greyPair?.points[1] != dark)
        #expect(store.routeShortcut("left") && store.greyPair != nil)
        try await settle(store)
        #expect(store.routeShortcut("return"))
        #expect(store.greyPair == nil && store.spatialEditingMode == .none && store.statusNotice.parts.first?.key == "studio.greyKept")
        #expect(store.allAssets.dropFirst().map(\.adjustments) == Array(before.dropFirst()))
        library.undo()
        #expect(store.allAssets.map(\.adjustments) == before && !library.history.canUndo)
    }

    @Test func escapeTakesEverythingBack() async throws {
        let master = CurveStyle.soft.points
        let library = try await open { $0[0].adjustments.toneCurve = ToneCurve(master: master) }
        defer { library.close() }
        let store = library.store, before = store.selectedAsset?.adjustments
        try await place(0.12, on: store)
        try await place(0.88, on: store)
        #expect(store.toneCurve.master == master && !ToneCurve.isLine(store.toneCurve.green))
        #expect(store.routeShortcut("escape"))
        #expect(store.selectedAsset?.adjustments == before && store.greyPair == nil && !library.history.canUndo)
        // Another edit in between stays.
        store.perform(.greyPair)
        try await settle(store)
        try await place(0.12, on: store)
        try await place(0.88, on: store)
        store.setCurvePoints(CurveStyle.strong.points, channel: .master)
        store.discardGreyPair()
        #expect(store.toneCurve == ToneCurve(master: CurveStyle.strong.points))
    }

    @Test func aBadPairIsRefusedAndLeavesNothing() async throws {
        let library = try await open()
        defer { library.close() }
        let store = library.store
        try await place(0.5, on: store)
        try await place(0.55, on: store)
        #expect(store.greyPair?.refusal == .tooClose && store.greyPairSummary == "两处的明暗太接近，请一处选暗、一处选亮")
        #expect(store.toneCurve == ToneCurve() && !library.history.canUndo && store.greyPairTargets.isEmpty)
        try await place(0.88, on: store)
        #expect(store.greyPair?.solution != nil)
        // Dragged too close again: the correction goes, and so does its step.
        store.moveGreyPoint(1, to: store.previewCoordinateMapper.sourcePoint(forDisplayPoint: .init(x: 0.52, y: 0.5)))
        try await settle(store)
        #expect(store.greyPair?.refusal == .tooClose && store.toneCurve == ToneCurve())
        store.finishSpatialEditing()
        #expect(store.toneCurve == ToneCurve() && !library.history.canUndo && store.greyPair == nil)
        // Outside the frame there is only film.
        store.perform(.greyPair)
        store.placeGreyPoint(.init(x: 0.01, y: 0.01))
        #expect(store.greyPair?.points.isEmpty == true && store.statusNotice.parts.first?.key == "studio.greyInside")
    }

    @Test func existingChannelCurvesAreAskedAbout() async throws {
        let library = try await DarkroomLibrary { $0[0].adjustments.toneCurve = ToneCurve(red: CurveStyle.bright.points) }
        defer { library.close() }
        let store = library.store
        store.perform(.greyPair)
        #expect(library.platform.prompts == [.replaceChannelCurves] && store.greyPair == nil)
        library.platform.answers = [""]
        store.perform(.greyPair)
        #expect(store.greyPair != nil && store.toneCurve.red == CurveStyle.bright.points)
    }

    @Test func theCurvesGoToTheOtherSelectedPhotos() async throws {
        let library = try await open {
            $0[1].adjustments.toneCurve = ToneCurve(master: CurveStyle.soft.points)
            $0[2].adjustments.monochrome = MonochromeSettings()
        }
        defer { library.close() }
        let store = library.store
        store.selectedAssetIDs = Set(store.allAssets.map(\.id))
        try await place(0.12, on: store)
        try await place(0.88, on: store)
        #expect(store.greyPairTargets.map(\.filename) == ["B.png"])
        let before = store.allAssets.map(\.adjustments)
        store.applyGreyPairToSelection()
        let after = store.allAssets.map(\.adjustments)
        #expect(after[0] == before[0] && after[2] == before[2] && store.greyPair == nil)
        #expect(after[1].toneCurve?.master == CurveStyle.soft.points && after[1].toneCurve?.green == after[0].toneCurve?.green)
        library.undo()
        #expect(store.allAssets.map(\.adjustments) == before)
    }

    @Test func itSaysWhyItCannotStart() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) {
            $0[0].adjustments.monochrome = MonochromeSettings()
            $0[1].adjustments.pausedSections = [.curve]
            $0[2].isConverted = false
        }
        defer { library.close() }
        let store = library.store
        for (asset, key) in zip(store.allAssets, ["studio.greyMono", "studio.greyPaused", "studio.convertFirst"]) {
            await store.selectAsset(asset.id)
            #expect(!store.canPerform(.greyPair) && store.refusal(of: .greyPair)?.parts.first?.key == key)
        }
    }

    @Test func anotherPhotoClosesTheTool() async throws {
        let library = try await open()
        defer { library.close() }
        let store = library.store
        try await place(0.12, on: store)
        try await place(0.88, on: store)
        let curve = store.toneCurve, first = store.allAssets[0].id
        await store.selectAsset(store.allAssets[1].id)
        #expect(store.greyPair == nil && store.spatialEditingMode == .none)
        #expect(store.asset(id: first)?.adjustments.toneCurve == curve)
    }
}
