import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// The edge of a 3:2 scan with the opening in its middle and holes above and below it.
func testFilmEdge(of asset: UUID) -> FilmEdgeSourceSnapshot {
    let size = FilmEdgePixelSize(width: 3600, height: 2400)
    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [NormalizedPoint] {
        [.init(x: x, y: y), .init(x: x + w, y: y), .init(x: x + w, y: y + h), .init(x: x, y: y + h)]
    }
    let holes = (0..<8).flatMap { i in [0.03, 0.89].map { FilmEdgeHole(contour: box(0.08 + 0.11 * Double(i), $0, 0.05, 0.08), pixelSize: size) } }
    return FilmEdgeSourceSnapshot(assetID: asset, fingerprint: "", corners: box(0.15, 0.15, 0.7, 0.7), sourceSize: size, matte: .init(size: size, holes: holes))
}

@Suite(.serialized)
@MainActor
struct FilmEdgeStoreTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    @Test func theChoiceIsOneStepForTheSelectionAndLeavesSlidesAndLockedPhotosAlone() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png", "E.png"]) { assets in
            assets[2].isSlide = true
            assets[3].isLocked = true
        }
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        func choices() -> [FilmEdgeChoice] { store.rolls[0].assets.map(\.adjustments.resolvedFilmEdgeChoice) }
        let before = choices()
        await store.selectAsset(ids[1])
        for id in [ids[2], ids[3], ids[0]] { await store.selectAsset(id, mode: .toggle) }
        store.linkDevelopment = false
        store.setFilmEdgeChoice(.roll)
        #expect(choices().filter { $0 == .roll }.count == 1 && store.selectedAsset?.adjustments.resolvedFilmEdgeChoice == .roll)
        store.perform(.undo)
        #expect(choices() == before)

        store.linkDevelopment = true
        store.setFilmEdgeChoice(.roll)
        #expect(choices() == [.roll, .roll, before[2], before[3], before[4]])
        #expect(store.rolls[0].assets[0].adjustments.preserveSprockets == false)
        store.perform(.undo)
        #expect(choices() == before)
    }

    @Test func aPhotoCanChooseBeforeItIsDeveloped() async throws {
        let library = try await DarkroomLibrary(["A.png"]) { $0[0].isConverted = false }
        defer { library.close() }
        let store = library.store, id = library.asset.id
        #expect(store.setFilmEdgeSource(testFilmEdge(of: id), ofRoll: store.rolls[0].id))
        store.setFilmEdgeChoice(.roll)
        #expect(library.asset.adjustments.resolvedFilmEdgeChoice == .roll && store.filmEdge(around: library.asset) == nil && store.stageFilmEdge == nil)
    }

    @Test func aReadEdgeGoesToItsOwnRollAndRedrawsOnlyPhotosThatShowIt() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { assets in
            assets[0].filmAnalysis = .fallback
            assets[1].adjustments.setFilmEdgeChoice(.roll)
        }
        defer { library.close() }
        let store = library.store, assets = store.rolls[0].assets
        store.rolls.append(FilmRoll(name: "另一卷", sourceFolder: library.root, assets: [FilmAsset(url: library.root.appendingPathComponent("Z.png"), isConverted: true)]))
        await store.selectAsset(assets[0].id)
        for asset in assets { _ = await store.loadThumbnail(for: asset) }
        let prints = store.rolls[0].assets.map { store.thumbnailFingerprint(for: $0) }
        await library.engine.record(edge: testFilmEdge(of: assets[0].id), forFile: "A.png")
        await library.engine.forgetThumbnails()

        // The owner goes on to another roll while the scan is read.
        let other = store.rolls[1].assets[0].id
        await TestEngine.$beforeEdge.withValue({ store.selectAssetWithoutWaiting(other) }) { store.measureFilmEdgeSource(assets[0].id) }
        #expect(store.filmEdgeMeasurement.phase == .measuring)
        try await waitUntil { store.filmEdgeMeasurement.phase == .ready }
        #expect(store.rolls[0].filmEdgeSource?.assetID == assets[0].id && store.rolls[1].filmEdgeSource == nil)
        #expect(zip(store.rolls[0].assets, prints).map { store.thumbnailFingerprint(for: $0) != $1 } == [false, true, false])
        _ = await store.loadThumbnail(for: store.rolls[0].assets[1])
        let drawn = await library.engine.thumbnails.filter { $0.name == "B.png" }
        #expect(!drawn.isEmpty && drawn.allSatisfy { $0.edge == assets[0].id })
        #expect(await library.engine.thumbnails.allSatisfy { $0.name == "B.png" || $0.edge == nil })
        store.perform(.undo)
        #expect(store.rolls[0].filmEdgeSource == nil && store.thumbnailFingerprint(for: store.rolls[0].assets[1]) == prints[1])
    }

    @Test func aFrameWithoutHolesIsRefusedAndCancellingKeepsTheRollAsItWas() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { assets in
            for i in assets.indices { assets[i].filmAnalysis = .fallback }
        }
        defer { library.close() }
        let store = library.store, assets = store.rolls[0].assets, old = testFilmEdge(of: assets[0].id)
        #expect(store.setFilmEdgeSource(old, ofRoll: store.rolls[0].id))
        store.measureFilmEdgeSource(assets[1].id)
        try await waitUntil { store.filmEdgeMeasurement.phase == .refused }
        #expect(store.filmEdgeMeasurement.reason == "noWholeHolesOnBothSides" && store.rolls[0].filmEdgeSource == old)

        await library.engine.record(edge: testFilmEdge(of: assets[1].id), forFile: "B.png")
        let gate = RenderPause()
        defer { gate.resume() }
        TestEngine.$beforeEdge.withValue({ await gate.pause() }) { store.measureFilmEdgeSource(assets[1].id) }
        let measurement = try #require(store.filmEdgeMeasurementTask)
        try await waitUntil { gate.isWaiting }
        store.cancelFilmEdgeMeasurement()
        // The engine returns a valid edge even after cancellation.
        gate.resume()
        await measurement.value
        #expect(store.filmEdgeMeasurement.phase == .cancelled && store.rolls[0].filmEdgeSource == old)
        store.removeFilmEdgeSource()
        #expect(store.rolls[0].filmEdgeSource == nil)
    }

    @Test func theFrameOfAStraightenedPhotoIsFoundOnTheCrookedScan() async throws {
        let level = ScanLevel(aspect: 1.5, degrees: 2)
        let library = try await DarkroomLibrary(["A.png"]) { assets in
            var analysis = FilmAnalysis.fallback
            analysis.manualAperture = NormalizedRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
            analysis.manualApertureLevel = level
            assets[0].filmAnalysis = analysis
        }
        defer { library.close() }
        let store = library.store, id = library.asset.id
        await library.engine.record(edge: testFilmEdge(of: id), forFile: "A.png")
        store.measureFilmEdgeSource(id)
        try await waitUntil { store.filmEdgeMeasurement.phase == .ready }
        let corners = try #require(store.rolls[0].filmEdgeSource?.corners), canvas = ScanCanvas(level)
        // On the upright scan the frame is level again.
        let upright = corners.map(canvas.point(forScanPoint:))
        #expect(abs(upright[0].x - 0.2) < 1e-9 && abs(upright[2].y - 0.8) < 1e-9 && abs(upright[0].y - upright[1].y) < 1e-9)
        #expect(abs(corners[0].y - corners[1].y) > 0.01)
    }

    @Test func theStageShowsTheFilmAroundThePictureUntilAToolNeedsTheSpace() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, assets = store.rolls[0].assets
        #expect(store.setFilmEdgeSource(testFilmEdge(of: assets[1].id), ofRoll: store.rolls[0].id))
        await store.selectAsset(assets[0].id)
        try await library.settle()
        #expect(store.stageFilmEdge == nil)
        store.setFilmEdgeChoice(.roll)
        try await library.settle()
        let mount = try #require(store.stageFilmEdge), picture = try #require(store.previewImage)
        #expect(mount.picture == .init(width: picture.width, height: picture.height) && mount.holes.count == 16)
        store.isShowingOriginal = true
        #expect(store.stageFilmEdge == nil)
        store.isShowingOriginal = false
        store.beginCropEditing()
        #expect(store.stageFilmEdge == nil)
    }
}
