import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<800 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

/// A store on its own temporary library, one per test.
@MainActor
final class DarkroomLibrary {
    let root: URL
    let platform: TestPlatform
    let engine = TestEngine()
    let store: LibraryStore
    private let environment: [String: String]

    init(_ names: [String] = ["A.png"], root existing: URL? = nil, looks: [ColorLook] = [],
         probe: SourceProbe = SourceProbe(), prepare: (inout [FilmAsset]) -> Void = { _ in }) async throws {
        let folder = try existing ?? temporaryFolder()
        root = folder
        environment = [
            "JNL_LIBRARY_PATH": folder.appendingPathComponent("library.json").path,
            "JNL_PRESETS_PATH": folder.appendingPathComponent("presets.json").path,
            "JNL_FILM_STRIP_TEMPLATES_PATH": folder.appendingPathComponent("templates.json").path,
            "JNL_COLOR_LOOKS_PATH": folder.appendingPathComponent("looks.json").path,
            "JNL_SMART_ALBUMS_PATH": folder.appendingPathComponent("albums.json").path,
            "JNL_PHOTO_ALBUMS_PATH": folder.appendingPathComponent("photo-albums.json").path,
            "JNL_EXPORT_QUEUE_PATH": folder.appendingPathComponent("queue.json").path,
            "JNL_EXPORT_DESTINATION_PATH": folder.appendingPathComponent("exports").path,
            "JNL_DEFAULTS_SUITE": "JNLDarkroomTests." + UUID().uuidString,
        ]
        if existing == nil {
            var assets = try names.map { name -> FilmAsset in
                let url = folder.appendingPathComponent(name)
                try Data("fixture \(name)".utf8).write(to: url)
                return FilmAsset(url: url, isConverted: true)
            }
            prepare(&assets)
            try JSONEncoder().encode([FilmRoll(name: "测试", sourceFolder: folder, assets: assets)])
                .write(to: folder.appendingPathComponent("library.json"))
            try JSONEncoder().encode(ColorLookDocument(looks: looks)).write(to: folder.appendingPathComponent("looks.json"))
        }
        platform = TestPlatform(environment: environment)
        platform.sourceProbe = probe
        store = LibraryStore(platform: platform, makeEngine: { [engine] in engine })
        store.undoManager = history
        try await settle()
    }

    let history = StudioUndoHistory()

    func settle() async throws {
        // Only stops a hang (about four minutes). A build machine that runs every suite at once can starve a preview.
        for _ in 0..<48_000 {
            if store.selectedAssetID != nil, store.previewImage != nil, !store.isRendering { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.previewImage != nil && !store.isRendering)
        await store.awaitPreview()
    }

    var asset: FilmAsset { store.selectedAsset! }
    func undo() { store.perform(.undo) }

    func saved() throws -> [FilmAsset] {
        _ = store.flushPendingSave()
        let data = try Data(contentsOf: root.appendingPathComponent("library.json"))
        return try JSONDecoder().decode([FilmRoll].self, from: data).flatMap(\.assets)
    }

    func close() {
        _ = store.flushPendingSave()
        platform.defaults.removePersistentDomain(forName: platform.suite)
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite(.serialized)
@MainActor
struct DarkroomStoreTests {
    @Test func snapshotsArePersistentNamedAndUndoable() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.setExposure(1)
        try await library.settle()
        library.platform.answers = ["  色卡校准后\n"]
        #expect(store.routeShortcut("s") == false)
        #expect(store.perform(.saveSnapshot))
        #expect(library.platform.prompts == [.saveSnapshot])
        let first = try #require(store.selectedSnapshots.first)
        #expect(first.name == "色卡校准后" && first.adjustments.exposure == 1 && first.isConverted)
        #expect(store.activeSnapshotID == first.id)

        store.setExposure(-1)
        try await library.settle()
        #expect(store.activeSnapshotID == nil)
        #expect(store.saveSnapshot(named: "色卡校准后") == nil && store.alert != nil)
        #expect(store.saveSnapshot(named: " \n ") == nil)
        let second = try #require(store.saveSnapshot(named: "终版"))
        #expect(try library.saved().first?.snapshots?.map(\.name) == ["色卡校准后", "终版"])

        #expect(store.perform(.applySnapshot(first.id)))
        #expect(library.asset.adjustments.exposure == 1 && store.activeSnapshotID == first.id)
        #expect(store.selectedSnapshots.count == 2)
        store.perform(.undo)
        #expect(library.asset.adjustments.exposure == -1)

        store.setExposure(0.5)
        #expect(store.perform(.updateSnapshot(second)))
        #expect(store.selectedSnapshots.last?.adjustments.exposure == 0.5 && store.selectedSnapshots.last?.updatedAt != nil)
        library.platform.answers = ["交付版"]
        #expect(store.perform(.renameSnapshot(second)))
        #expect(store.selectedSnapshots.last?.name == "交付版")
        #expect(store.perform(.deleteSnapshot(first.id)))
        #expect(store.selectedSnapshots.map(\.name) == ["交付版"])
        store.perform(.undo)
        #expect(store.selectedSnapshots.count == 2)
        try await library.settle()

        // A new process reads the same snapshots back.
        _ = store.flushPendingSave()
        let kept = try library.saved().first?.snapshots
        #expect(kept?.map(\.name) == ["色卡校准后", "交付版"])
        store.resetSelected()
        #expect(store.selectedSnapshots.count == 2)
    }

    @Test func snapshotsFollowApertureLooksAndRawOrientation() async throws {
        let cube = try CubeLUT(title: "A", size: 2, values: Array(repeating: RGBValue(red: 0.5, green: 0.4, blue: 0.2), count: 8))
        let look = ColorLook(name: "暖调", sourceFilename: "warm.cube", cube: cube)
        let library = try await DarkroomLibrary(looks: [look])
        defer { library.close() }
        let store = library.store
        store.applyColorLook(look.id)
        try await library.settle()
        let aperture = NormalizedRect(x: 0.2, y: 0.2, width: 0.5, height: 0.6)
        store.setManualAperture(aperture)
        store.finishManualApertureEditing()
        try await library.settle()
        let id = try #require(store.saveSnapshot(named: "手动画幅"))
        store.restoreAutomaticAperture()
        try await library.settle()
        #expect(library.asset.filmAnalysis?.manualAperture == nil)
        store.applySnapshot(id)
        try await library.settle()
        #expect(abs((library.asset.filmAnalysis?.effectiveAperture.width ?? 0) - aperture.width) < 0.001)
        #expect(store.activeSnapshotID == id)
        store.deleteColorLook(look)
        #expect(store.selectedSnapshots.first?.adjustments.colorLookID == nil)
        store.perform(.undo)
        #expect(store.selectedSnapshots.first?.adjustments.colorLookID == look.id)

        // Reinterpreting the RAW turns a saved picture with its photo.
        var raw = FilmAsset(url: URL(fileURLWithPath: "/r.dng"), rawSourceOrientation: .sensor, rawEXIFOrientation: 6)
        raw.adjustments.applyOrientation(raw.defaultOrientation(for: .camera))
        raw.adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape, rect: .init(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        raw.snapshots = [DevelopmentSnapshot(name: "x", of: raw)]
        raw.changeRAWOrientation(from: .camera, to: .ignore)
        #expect(raw.snapshots?.first?.adjustments == raw.adjustments)
    }

    @Test func proposalsAndQueuedJobsStayOutOfSnapshots() async throws {
        var asset = FilmAsset(url: URL(fileURLWithPath: "/a.png"))
        let kept = HealSpot(points: [.center])
        var proposal = HealSpot(points: [.center], origin: .automatic, isEnabled: false)
        proposal.isPendingReview = true
        asset.adjustments.healSpots = [kept, proposal]
        let snapshot = DevelopmentSnapshot(name: "x", of: asset)
        #expect(snapshot.adjustments.healSpots == [kept] && snapshot.matches(asset))
        asset.snapshots = [snapshot]
        let job = ExportJob(asset: asset, destinationURL: asset.url, recipe: .standardJPEG)
        #expect(job.asset.snapshots == nil)
        #expect(DevelopmentSnapshot.cleanName(String(repeating: "长", count: 80)).count == DevelopmentSnapshot.nameLimit)
    }

    @Test func comparisonsKeepTheFramingAndOnlyChangeTheDevelopment() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        let first = try #require(store.filteredAssets.first)
        await store.selectAsset(first.id)
        try await library.settle()
        store.setPreserveSprockets(false)
        store.setExposure(1)
        try await library.settle()
        let snapshot = try #require(store.saveSnapshot(named: "一"))
        store.rotateSelection(clockwise: true)
        store.setExposure(-1)
        store.setPreserveSprockets(true)
        try await library.settle()

        #expect(store.routeShortcut("y") && store.isComparing)
        #expect(store.comparisonLayout == .wipe && store.comparisonReference == .original)
        store.setComparisonReference(.snapshot(snapshot))
        let render = try #require(store.comparisonRender(store.comparisonReference, for: library.asset))
        #expect(render.asset.adjustments.exposure == 1)
        #expect(render.asset.adjustments.rotationQuarterTurns == library.asset.adjustments.rotationQuarterTurns)
        #expect(render.asset.adjustments.preserveSprockets)
        // Changing the development leaves the pinned side alone; turning the photo turns both.
        store.setExposure(0.3)
        #expect(store.comparisonRender(store.comparisonReference, for: library.asset) == render)
        store.rotateSelection(clockwise: true)
        #expect(store.comparisonRender(store.comparisonReference, for: library.asset) != render)

        // The negative is cut to the picture the developed frame shows.
        let original = try #require(store.comparisonRender(.original, for: library.asset))
        #expect(original.isOriginal && !original.asset.isConverted && original.asset.sourceCrop == nil)
        store.setPreserveSprockets(false)
        try await library.settle()
        let cut = try #require(store.comparisonRender(.original, for: library.asset))
        #expect(cut.asset.sourceCrop == library.asset.filmAnalysis?.effectiveAperture)

        #expect(store.routeShortcut("\\") && store.comparison?.isSwapped == true && !store.isShowingOriginal)
        store.perform(.deleteSnapshot(snapshot))
        #expect(store.comparisonReference == .original)

        // Tools suspend the comparison and hand it back.
        store.toggleCropEditing()
        #expect(!store.isComparing && store.comparison != nil)
        store.finishSpatialEditing()
        #expect(store.isComparing)
        #expect(store.perform(.finishEditing) && store.comparison == nil)
    }

    @Test func photosCompareSideBySideAndExchangeTheirRoles() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        let ids = store.filteredAssets.map(\.id)
        await store.selectAsset(ids[0])
        try await library.settle()
        #expect(store.routeShortcut("c"))
        #expect(store.comparisonReference == .photo(ids[1]) && store.comparisonLayout == .sideBySide)
        store.setComparisonReference(.photo(ids[2]))
        // Different frames never overlap in a wipe: it shows before and after.
        store.beginComparison(.wipe, with: .photo(ids[2]))
        #expect(store.comparisonLayout == .sideBySide)
        store.toggleComparison(.wipe)
        #expect(store.comparisonLayout == .wipe && store.comparisonReference == .original)
        store.beginComparison(.sideBySide, with: .photo(ids[2]))
        store.activateComparisonPhoto()
        #expect(store.selectedAssetID == ids[2] && store.comparisonReference == .photo(ids[0]))
        #expect(store.comparison?.isSwapped == true)
        // Browsing onto the pinned photo pairs it with a neighbour.
        await store.selectAsset(ids[0])
        #expect(store.comparisonReference == .photo(ids[1]))
        try await library.settle()
        let render = try #require(store.comparisonRender(store.comparisonReference, for: library.asset))
        #expect(render.asset.id == ids[1])
        _ = try await store.comparisonImage(render, maxDimension: 96)
        #expect(ComparisonReference(token: "photo:" + ids[1].uuidString) == .photo(ids[1]))
        #expect(ComparisonReference(token: "photo:x") == nil && ComparisonReference(token: "original") == .original)
    }

    @Test func blackAndWhiteIsUndoablePasteableAndLeavesNoTrace() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        let untouched = library.asset.adjustments
        #expect(!store.control(.filter).isEnabled(in: store) && !store.monochromeSettings.isEnabled)
        store.setMonochrome(true)
        #expect(library.asset.adjustments.activeMonochrome == MonochromeSettings())
        #expect(store.control(.filter).isEnabled(in: store) && !store.control(.filterStrength).isEnabled(in: store))
        store.setMonochrome(false)
        #expect(library.asset.adjustments == untouched)

        store.setMonochrome(true)
        store.setMonochromeFilter(.red)
        store.control(.filterStrength).set(4, in: store)
        store.control(.filterStrength).set(0.6, in: store)
        store.setMonochromeToning(.sepia)
        store.control(.paperWarmth).set(0.4, in: store)
        let print = MonochromeSettings(filter: .red, filterStrength: 0.6, toning: .sepia, paperWarmth: 0.4)
        #expect(library.asset.adjustments.monochrome == print)
        // Both strength changes are one step, every other control its own.
        library.history.undo(); library.history.undo(); library.history.undo()
        #expect(library.asset.adjustments.monochrome == MonochromeSettings(filter: .red))
        library.history.redo(); library.history.redo(); library.history.redo()
        #expect(library.asset.adjustments.monochrome == print)

        // Switching off remembers the filter for the next time.
        store.setMonochrome(false)
        #expect(library.asset.adjustments.activeMonochrome == nil && store.monochromeSettings.filter == .red)
        store.setMonochrome(true)

        store.copyAdjustments()
        await store.selectAsset(store.filteredAssets.first { $0.id != library.asset.id }!.id)
        try await library.settle()
        store.pasteAdjustments(groups: .tone)
        #expect(library.asset.adjustments.monochrome == nil)
        store.pasteAdjustments(groups: .monochrome)
        #expect(library.asset.adjustments.monochrome == print)
        #expect(try library.saved().allSatisfy { $0.adjustments.monochrome == print })
    }

    @Test func aCurveIsOneStepPerDragAndLeavesNoTrace() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        let untouched = library.asset.adjustments
        #expect(store.toneCurve.isNeutral && !store.canResetToneCurve && store.curveChannels == CurveChannel.allCases)

        // One drag is one step, however often the pointer moves.
        let drag = try #require(CurveDrag(at: CurvePoint(0.3, 0.3), in: store.toneCurve.master, reach: 0.05))
        store.withBridgeGesture(UUID().uuidString) {
            store.setCurvePoints(drag.points(at: CurvePoint(0.3, 0.26)).points, channel: .master)
        }
        let group = UUID().uuidString
        for step in 1...4 {
            let height = 0.26 - Double(step) / 50
            store.withBridgeGesture(group) {
                store.setCurvePoints(drag.points(at: CurvePoint(0.3, height)).points, channel: .master)
            }
        }
        #expect(library.asset.adjustments.toneCurve?.master.count == 3)
        #expect(library.asset.isEdited && store.canResetToneCurve)
        library.history.undo()
        let first = try #require(library.asset.adjustments.toneCurve?.master[1])
        #expect(abs(first.y - 0.26) < 1e-9)
        library.history.undo()
        #expect(library.asset.adjustments == untouched)

        // A style replaces the master curve only.
        store.setCurvePoints([CurvePoint(0, 0.1), CurvePoint(1, 1)], channel: .blue)
        store.applyCurveStyle(.faded)
        let curve = ToneCurve(master: CurveStyle.faded.points, blue: [CurvePoint(0, 0.1), CurvePoint(1, 1)])
        #expect(library.asset.adjustments.toneCurve == curve)
        store.setMonochrome(true)
        #expect(store.curveChannels == [.master])
        store.setMonochrome(false)

        store.copyAdjustments()
        await store.selectAsset(store.filteredAssets.first { $0.id != library.asset.id }!.id)
        try await library.settle()
        store.pasteAdjustments(groups: .tone)
        #expect(library.asset.adjustments.toneCurve == nil)
        store.pasteAdjustments(groups: .toneCurve)
        #expect(library.asset.adjustments.toneCurve == curve)
        #expect(try library.saved().allSatisfy { $0.adjustments.toneCurve == curve })
        store.resetToneCurve()
        #expect(library.asset.adjustments.toneCurve == nil)
    }

    @Test func aPhotoIsLevelledWithOneKeyAndOneUndo() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        #expect(store.canPerform(.autoLevel))
        await library.engine.tilt(-2.34, forFile: "A.png")
        await store.levelSelection()?.value
        #expect(library.asset.adjustments.straightenDegrees == 2.3)
        #expect(store.asset(id: store.allAssets[1].id)?.adjustments.straightenDegrees == nil)
        // Once level, a second look changes nothing.
        await store.levelSelection()?.value
        #expect(library.asset.adjustments.straightenDegrees == 2.3)
        library.undo()
        #expect(library.asset.adjustments.straightenDegrees == nil)

        await library.engine.tilt(nil, forFile: "A.png")
        await store.levelSelection()?.value
        #expect(library.asset.adjustments.straightenDegrees == nil)
        #expect(store.statusNotice.parts.first?.key == "studio.levelUnknown")
    }

    /// Also when drawing the photo takes so long that its state has replaced
    /// the newer answer by the time the earlier action is done.
    @Test(arguments: [false, true]) func anEarlierActionNeverCoversANewerAnswer(slowly: Bool) async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.answerHold = slowly ? .zero : .seconds(600)
        store.setExposure(0.5)
        library.undo()
        #expect(store.statusNotice.parts.first?.key == "studio.undone")
        // The undo is still redrawing the photo and its thumbnails.
        let newer = StudioMessage("studio.levelUnknown", "没有找到可靠的水平或竖直线，可以画线拉直")
        store.statusNotice = newer
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(5))
            #expect(store.statusNotice.parts.first?.key != "studio.undone")
            if !slowly { #expect(store.statusNotice == newer) }
        }
        // An answer comes with the action, not only once the photo is drawn.
        store.applyDevelopmentPreset(store.allDevelopmentPresets[0].id)
        #expect(store.statusNotice.parts.first?.key == "studio.appliedPreset")
    }

    @Test func aRollIsLookedOverBeforeItIsLevelled() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"]) { assets in
            assets[3].adjustments.straightenDegrees = 0.5
        }
        defer { library.close() }
        let store = library.store, ids = store.allAssets.map(\.id)
        for (name, tilt) in [("A.png", 1.5), ("B.png", 0.0), ("C.png", nil), ("D.png", -3.0)] as [(String, Double?)] {
            await library.engine.tilt(tilt, forFile: name)
        }
        store.perform(.levelRoll)
        try await waitUntil { store.level?.pending == 0 }
        let session = try #require(store.level)
        #expect(session.frames.map(session.status) == [.tilted, .level, .unknown, .tilted])
        // Work done by hand is not replaced unasked.
        #expect(session.included.map(\.id) == [ids[0]])
        #expect(session.frames.map(store.levelLines).map(\.isEmpty) == [false, false, true, false])
        #expect(store.levelLabel(session.frames[0]) == "−1.5°")
        #expect(library.asset.adjustments.straightenDegrees == nil)

        store.includeAllLevelFrames(true)
        #expect(store.level?.included.count == 2)
        store.includeLevelFrame(ids[0], false)
        store.includeLevelFrame(ids[1], true)
        #expect(store.level?.included.map(\.id) == [ids[3]])
        store.setLevelReference(.frame)
        #expect(store.level?.count(.unknown) == 4 && store.level?.included.isEmpty == true)
        store.setLevelReference(.automatic)
        store.includeLevelFrame(ids[0], true)
        store.applyLevel()
        #expect(store.level == nil)
        #expect(store.allAssets.map(\.adjustments.straightenDegrees) == [-1.5, nil, nil, 3])
        library.undo()
        #expect(store.allAssets.map(\.adjustments.straightenDegrees) == [nil, nil, nil, 0.5])

        // Several selected photos are looked over as well; closing changes nothing.
        store.perform(.selectAll)
        store.perform(.autoLevel)
        #expect(store.level?.frames.count == 4)
        store.endLevel()
        #expect(store.level == nil && store.allAssets[0].adjustments.straightenDegrees == nil)
    }

    @Test func theDensitometerReadsThePhotoWithoutTouchingIt() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, before = try library.saved()
        #expect(!store.showsDensitometer && store.canPerform(.densitometer))
        #expect(store.routeShortcut("d"))
        #expect(store.showsDensitometer)
        try await waitUntil { store.densitometerScan?.map != nil && !store.densitometer.zones.isEmpty }
        #expect(store.isDensitometerReady)

        // Clear film below, a tenth of its light above.
        let above = NormalizedPoint(x: 0.5, y: 0.2), below = NormalizedPoint(x: 0.5, y: 0.85)
        let dense = try #require(store.densityReading(at: above)?.meanDensity)
        let clear = try #require(store.densityReading(at: below)?.meanDensity)
        #expect(abs(dense - 1) < 1e-6 && abs(clear) < 1e-6)
        store.moveDensitometer(to: above)
        #expect(store.densitometerReading == store.densityReading(at: above))
        store.moveDensitometer(to: NormalizedPoint(x: 1.2, y: 0.5))
        #expect(store.densitometerReading == nil)

        let first = try #require(store.addDensitometerSpot(at: above))
        store.addDensitometerSpot(at: below)
        #expect(store.densitometerSpots.map(\.number) == [1, 2])
        #expect(store.densitometerRange?.density.map { abs($0 - 1) < 1e-6 } == true)

        // A spot stays on its subject when the photo is turned.
        store.rotateSelection(clockwise: true)
        try await waitUntil { store.isDensitometerReady && store.densitometerPicture?.image.width == 64 }
        let turned = try #require(store.densitometerSpots.first)
        #expect(abs(turned.point.x - 0.8) < 0.01 && abs(turned.point.y - 0.5) < 0.01)
        #expect(turned.reading?.meanDensity.map { abs($0 - 1) < 1e-6 } == true)
        library.undo()
        try await waitUntil { store.isDensitometerReady && store.densitometerPicture?.image.width == 96 }

        store.moveDensitometerSpot(first, to: NormalizedPoint(x: -1, y: 0.4))
        #expect(store.densitometerSpots.first.map { $0.point.x < 0.01 && abs($0.point.y - 0.4) < 0.01 } == true)
        for step in 0..<9 { store.addDensitometerSpot(at: NormalizedPoint(x: Double(step) / 10, y: 0.5)) }
        #expect(store.densitometerSpots.count == LibraryStore.maximumDensitometerSpots)
        store.highlightDensitometerZone(5)
        #expect(store.densitometer.zone == 5 && store.densitometerOverlayID != nil)
        let layer = await store.densitometerOverlay()
        #expect(layer?.width == store.previewImage?.width)
        store.highlightDensitometerZone(5)
        #expect(store.densitometer.zone == nil && store.densitometerOverlayID == nil)

        // Every photo has its own spots, and tools come first.
        let photo = library.asset.id
        store.perform(.next)
        try await waitUntil { store.isDensitometerReady && store.selectedAssetID != photo }
        #expect(store.densitometerSpots.isEmpty)
        store.perform(.previous)
        try await waitUntil { store.isDensitometerReady && store.selectedAssetID == photo }
        #expect(store.densitometerSpots.count == LibraryStore.maximumDensitometerSpots)
        store.perform(.heal)
        #expect(!store.isDensitometerReady && store.densityReading(at: above) == nil)
        store.perform(.finishEditing)
        #expect(store.showsDensitometer && store.isDensitometerReady)
        store.removeDensitometerSpot(first)
        #expect(store.densitometerSpots.count == LibraryStore.maximumDensitometerSpots - 1)
        store.clearDensitometerSpots()
        #expect(store.densitometerSpots.isEmpty)
        store.perform(.finishEditing)
        #expect(!store.showsDensitometer && !store.canPerform(.finishEditing))
        #expect(try library.saved().map(\.adjustments.exposure) == before.map(\.adjustments.exposure))
    }

    @Test func galleryCaptionsUseTheRollAndTheFrameNumber() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        let photos = store.filteredAssets
        #expect(photos.map { store.frameNumber(of: $0) } == [1, 2, 3])
        await store.selectAsset(photos[1].id)
        try await library.settle()
        store.createVirtualCopies()
        // A version keeps the number of its negative and moves no other.
        let copy = try #require(store.filteredAssets.first { $0.isVirtualCopy })
        #expect(store.frameNumber(of: copy) == 2)
        #expect(store.frameNumber(of: photos[2]) == 3)

        store.exportRecipe.frame = ExportFrame()
        store.exportSelection()
        #expect(store.missingCaptionFields == [.stock, .camera, .lens])
        #expect(store.exportRecipe.captionLines(store.exportMetadata(for: photos[2])).map(\.text) == ["№ 3"])
        store.exportRecipe.embedsMetadata = false
        store.exportDestinationFolder = library.root.appendingPathComponent("exports")
        store.enqueueExportDraft()
        // Queued jobs carry the sheet and its caption, also without XMP.
        let job = try #require(store.exportJobs.first)
        #expect(job.recipe.frame == ExportFrame() && job.metadata?.frameNumber == 2)
        #expect(job.recipe.captionLines(job.metadata).map(\.text) == ["№ 2"])
        #expect(store.exportRecipe.summary.contains("等宽边纯白"))
    }

    @Test func virtualCopiesShareTheFrameAndKeepTheirOwnDevelopment() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        let ids = store.filteredAssets.map(\.id)
        await store.selectAsset(ids[0])
        try await library.settle()
        #expect(store.perform(.virtualCopy))
        try await library.settle()
        let first = library.asset
        #expect(first.copyOf == ids[0] && first.copyIndex == 1 && first.url == store.asset(withID: ids[0])?.url)
        #expect(store.filteredAssets.map(\.id) == [ids[0], first.id, ids[1]])
        store.perform(.virtualCopy)
        try await library.settle()
        let second = library.asset
        #expect(second.copyOf == ids[0] && second.copyIndex == 2)
        #expect(store.filteredAssets.map(\.id) == [ids[0], first.id, second.id, ids[1]])
        #expect(store.selectedVersions.map(\.id) == [ids[0], first.id, second.id])
        #expect(Set(store.filteredAssets.map(\.filename)).count == 4)

        // Development is separate, the frame and the dust repairs are not.
        let exposure = first.adjustments.exposure
        store.setExposure(1.25)
        store.rotateSelection(clockwise: true)
        store.setManualAperture(NormalizedRect(x: 0.1, y: 0.1, width: 0.7, height: 0.7))
        for id in [ids[0], first.id] {
            let other = try #require(store.asset(withID: id))
            #expect(other.adjustments.exposure == exposure && other.adjustments.rotationQuarterTurns == 1)
            #expect(other.filmAnalysis?.manualAperture == library.asset.filmAnalysis?.manualAperture)
        }
        #expect(store.asset(withID: ids[1])?.adjustments.rotationQuarterTurns == nil)

        // A turn of several versions turns them once.
        await store.selectAsset(ids[0])
        await store.selectAsset(first.id, mode: .toggle)
        store.rotateSelection(clockwise: true)
        #expect([ids[0], first.id, second.id].allSatisfy { store.asset(withID: $0)?.adjustments.rotationQuarterTurns == 2 })

        // Resetting one version leaves the shared frame alone.
        await store.selectAsset(second.id)
        store.resetSelected()
        #expect(library.asset.adjustments.exposure == FilmAdjustments().exposure && library.asset.adjustments.rotationQuarterTurns == 2)
        #expect(store.asset(withID: ids[0])?.adjustments.rotationQuarterTurns == 2)
        #expect(store.asset(withID: ids[0])?.isConverted == true && !library.asset.isConverted)

        let saved = try library.saved()
        #expect(saved.filter { $0.copyOf == ids[0] }.count == 2)
    }

    @Test func virtualCopiesSurviveTheirMasterAndCountOnceForTheRollBase() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        let master = library.asset
        store.perform(.virtualCopy)
        try await library.settle()
        let copy = library.asset
        #expect(store.comparisonPhotos.first?.id == master.id && store.allowsOverlay(.photo(master.id)))
        let undone = try #require(library.store.undoManager)
        undone.undo()
        #expect(store.asset(withID: copy.id) == nil && store.selectedAssetID == master.id)
        undone.redo()
        try await library.settle()
        await store.selectAsset(master.id)
        store.moveSelectionToTrash()
        #expect(store.selectedVersions.map(\.id) == [copy.id])
        await store.selectSection(.trash)
        library.platform.answers = [""]
        store.emptyTrashWithConfirmation()
        for _ in 0..<400 where store.selectedAssetID != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.asset(withID: master.id) == nil && store.selectedAssetID == nil)
        await store.selectSection(.allPhotos)
        await store.selectAsset(copy.id)
        store.perform(.virtualCopy)
        #expect(library.asset.copyIndex == 2 && library.asset.familyID == master.id)
        #expect(library.asset.filename.hasPrefix("A-") && library.asset.filename.hasSuffix("2.png"))
        #expect(library.asset.filename.filter { $0 == "-" }.count == 1)
    }
}

@MainActor
@Suite("Contact sheets")
struct ContactSheetStoreTests {
    @Test func printsTheRollWithItsLabelAndKeepsOtherFiles() async throws {
        let library = try await DarkroomLibrary((1...37).map { "F\($0).png" }) { assets in
            for index in assets.indices {
                assets[index].capturedAt = Date(timeIntervalSince1970: 1_777_600_000 + Double(index) * 7200)
            }
        }
        defer { library.close() }
        let store = library.store
        #expect(store.canPerform(.contactSheet))
        #expect(store.perform(.contactSheet))
        let session = try #require(store.contactSheet)
        #expect(session.assetIDs.count == 37 && session.title == "测试" && session.details.contains(" – "))

        // The preview fills in as pictures are developed in the background.
        let first = try await store.contactSheetPreview(ContactSheetRecipe(), page: 0, maxDimension: 297)
        #expect(first.width == 210 && first.height == 297)
        for _ in 0..<400 where store.contactSheet?.previewRevision == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.contactSheet?.previewRevision ?? 0 > 0)

        // Cancelling the panel changes nothing.
        store.printContactSheetWithPanel()
        #expect(store.contactSheet?.isPrinting == false)

        let folder = library.root.appendingPathComponent("prints")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pdf = folder.appendingPathComponent("roll.pdf")
        await store.printContactSheet(to: pdf)?.value
        #expect(store.contactSheet?.files == [pdf] && store.contactSheet?.printed == nil)
        #expect(String(decoding: try Data(contentsOf: pdf), as: UTF8.self).contains("/Count 2"))

        // Two pages become two files, next to one that already has the name.
        let taken = folder.appendingPathComponent("roll-2.jpg")
        try Data("mine".utf8).write(to: taken)
        store.contactSheetRecipe.format = .jpeg
        await store.printContactSheet(to: folder.appendingPathComponent("roll.jpg"))?.value
        #expect(store.contactSheet?.files.map(\.lastPathComponent) == ["roll 2-1.jpg", "roll 2-2.jpg"])
        #expect(try Data(contentsOf: taken) == Data("mine".utf8))

        // A cancelled sheet leaves nothing behind.
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        store.contactSheetRecipe.format = .tiff
        let task = store.printContactSheet(to: folder.appendingPathComponent("half.tif"))
        store.cancelContactSheet()
        await task?.value
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == before)
        #expect(store.contactSheet?.isPrinting == false && store.contactSheet?.files.isEmpty == true)

        store.endContactSheet()
        #expect(store.contactSheet == nil)
        // The last settings return with the next launch.
        let other = LibraryStore(platform: library.platform, makeEngine: { library.engine })
        #expect(other.contactSheetRecipe.format == .tiff)
    }

    @Test func severalSelectedPhotosReplaceTheWholeRoll() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        let ids = store.filteredAssets.map(\.id)
        await store.selectAsset(ids[2])
        store.selectedAssetIDs = [ids[2], ids[0]]
        store.perform(.contactSheet)
        #expect(store.contactSheet?.assetIDs == [ids[0], ids[2]])
        store.endContactSheet()
        let roll = try #require(store.rolls.first)
        #expect(store.canPerform(.contactSheet, source: .roll(roll.id)))
        store.perform(.contactSheet, source: .roll(roll.id))
        #expect(store.contactSheet?.assetIDs == ids)
    }
}

@MainActor
@Suite("Shared recipes", .serialized)
struct RecipeStoreTests {
    private static let look = FilmAdjustments(
        exposure: 0.4, contrast: 0.1, highlights: 0, shadows: 0, whites: 0, blacks: 0, temperature: -300, tint: 0,
        gamma: 0.9, colorGrading: ThreeWayColorGrading(shadows: .init(hueDegrees: 210, amount: 0.2)),
        monochrome: MonochromeSettings(filter: .red)
    )

    @Test func aCardCarriesTheLookToAnotherLibrary() async throws {
        let sender = try await DarkroomLibrary(["A.png"]) { assets in
            assets[0].isConverted = true
            assets[0].adjustments = Self.look
            assets[0].adjustments.rotationQuarterTurns = 1
            assets[0].adjustments.healSpots = [HealSpot(points: [.center])]
        }
        defer { sender.close() }
        sender.store.setSelectedFilmStock(FilmStockProfileCatalog.builtIn[0].id)
        #expect(sender.store.perform(.shareRecipe))
        #expect(sender.store.recipe?.name == FilmStockProfileCatalog.builtIn[0].name + " 配方")
        sender.store.editRecipe(name: "偏青电影版", note: "阴天")
        let shared = try #require(sender.store.sharedRecipe)
        #expect(shared.adjustments.healSpots == nil && shared.adjustments.rotationQuarterTurns == nil)
        #expect(sender.store.recipeLines.map(\.title.text) == ["曝光", "对比度", "色温", "阴影着色", "黑白"])
        #expect(sender.store.recipeLines.map(\.value.text) == ["+0.40", "+10", "+300", "210° · 20", "红滤镜 · 100"])
        let preview = try await sender.store.recipeImage(.card, maxDimension: 600)
        #expect(max(preview.width, preview.height) <= 600)
        // A cancelled panel writes nothing.
        sender.store.saveRecipeCardWithPanel()
        #expect(sender.store.recipe?.isBusy == false)
        let card = sender.root.appendingPathComponent("card")
        await sender.store.saveRecipeCard(to: card)?.value
        let file = card.appendingPathExtension("jpg")
        #expect(sender.store.recipe?.file == file)
        #expect(try SharedRecipe(file: Data(contentsOf: file)) == shared)
        sender.store.editRecipe(includesFilmStock: false)
        #expect(sender.store.recipe?.file == nil && sender.store.sharedRecipe?.filmStock == "")

        let receiver = try await DarkroomLibrary(["B.png", "C.png"]) { $0[0].isConverted = false }
        defer { receiver.close() }
        let store = receiver.store
        store.updateAdjustment(\.preserveSprockets, false, actionName: "测试")
        #expect(store.perform(.importRecipe))
        await store.openRecipe(file: file)?.value
        #expect(store.recipe?.opened == shared && store.recipe?.failure == nil)
        #expect(!store.recipeIsForAnotherFilm)
        store.setSelectedFilmStock(FilmStockProfileCatalog.builtIn[1].id)
        #expect(store.recipeIsForAnotherFilm)
        for picture in [RecipePicture.before, .after] { _ = try await store.recipeImage(picture, maxDimension: 200) }
        #expect(store.selectedAsset?.isConverted == false)

        store.saveOpenedRecipeAsPreset()
        #expect(store.recipe?.preset == "偏青电影版")
        #expect(store.customDevelopmentPresets.map(\.summary) == ["阴天"])
        store.applyRecipe()
        #expect(store.recipe == nil)
        let applied = try #require(store.selectedAsset)
        #expect(applied.isConverted && applied.adjustments.monochrome == MonochromeSettings(filter: .red))
        #expect(applied.adjustments.exposure == 0.4 && !applied.adjustments.preserveSprockets)
        store.perform(.undo)
        #expect(store.selectedAsset?.isConverted == false && store.selectedAsset?.adjustments.monochrome == nil)

        // The same name again becomes a second preset.
        store.beginOpeningRecipe()
        store.openRecipe(text: "看这个 " + shared.link)
        store.saveOpenedRecipeAsPreset()
        #expect(store.customDevelopmentPresets.map(\.name) == ["偏青电影版", "偏青电影版 2"])
    }

    @Test func unreadableRecipesExplainThemselves() async throws {
        let library = try await DarkroomLibrary(["A.png"]) { $0[0].isConverted = false }
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.shareRecipe))
        store.beginOpeningRecipe()
        store.openRecipe(text: "Kodak")
        #expect(store.recipe?.failure?.parts.first?.key == "studio.recipeNotFound")
        store.openRecipe(text: "jnl-recipe:v9:e30")
        #expect(store.recipe?.failure?.parts.first?.key == "studio.recipeNewer")
        #expect(!store.canApplyRecipe)
        store.applyRecipe()
        #expect(store.selectedAsset?.isConverted == false)
        store.openRecipe(text: " ")
        #expect(store.recipe?.failure == nil)
        // The picture of the test engine has no code.
        await store.openRecipe(file: library.root.appendingPathComponent("A.png"))?.value
        #expect(store.recipe?.failure?.parts.first?.key == "studio.recipeNotFound" && store.recipe?.isBusy == false)
        await store.openRecipe(file: library.root.appendingPathComponent("gone.jpg"))?.value
        #expect(store.recipe?.failure != nil && store.recipe?.isBusy == false)

        // A LUT is found again by its file name.
        let link = SharedRecipe(name: "", colorLookFilename: "Teal.cube", adjustments: Self.look).link
        store.openRecipe(text: link)
        #expect(store.recipeLacksColorLook)
        let look = ColorLook(name: "Teal", sourceFilename: "TEAL.cube",
                             cube: try CubeLUT.parse(text: "LUT_3D_SIZE 2\n" + String(repeating: "0 0 0\n", count: 8)))
        store.customColorLooks = [look]
        #expect(!store.recipeLacksColorLook)
        store.applyRecipe()
        #expect(store.selectedAsset?.adjustments.colorLookID == look.id)
    }
}

/// Frames without anything white take their white point from the roll.
@MainActor
@Suite("White of the roll", .serialized)
struct RollWhiteStoreTests {
    /// `blue` is the density of the densest part in blue; 1.6 is white.
    private static func scan(blue: Double = 1.6) -> DensityStatistics {
        func light(_ red: Double, _ green: Double, _ blue: Double) -> RGBValue {
            RGBValue(red: 0.5 * pow(10, -red), green: 0.3 * pow(10, -green), blue: 0.2 * pow(10, -blue))
        }
        return DensityStatistics(
            filmBaseLinear: light(0, 0, 0), maximumDensityLinear: light(1.2, 1.4, blue), apertureSampleCount: 1_000,
            filmBaseSampleCount: 200, filmBaseSource: .filmBorder, apertureHighlightLinear: light(0.2, 0.2, 0.2))
    }

    private func library(converted: Bool, yellow: Set<Int> = [3], _ edit: @escaping (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary((1...6).map { "F\($0).png" }) { assets in
            for index in assets.indices {
                assets[index].isConverted = converted
                guard converted else { continue }
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = Self.scan(blue: yellow.contains(index) ? 0.7 : 1.6)
                assets[index].filmAnalysis = analysis
                assets[index].adjustments.negativeConversionMethod = .densityV1
            }
            edit(&assets)
        }
        for index in 0..<6 {
            await library.engine.record(developed: Self.scan(blue: yellow.contains(index) ? 0.7 : 1.6), forFile: "F\(index + 1).png")
        }
        return library
    }

    private func white(_ store: LibraryStore, _ index: Int) -> DensityReference? {
        store.rolls[0].assets[index].adjustments.densityCalibration?.maximumDensity
    }

    @Test func aBatchLendsTheWhiteOfTheRoll() async throws {
        let library = try await library(converted: false)
        defer { library.close() }
        let store = library.store
        store.startBatchConversion()
        for _ in 0..<2000 where store.isBatchRunning || store.rolls[0].assets.contains { !$0.isConverted } { try await Task.sleep(for: .milliseconds(5)) }
        let lent = try #require(white(store, 3))
        #expect(lent.isRollWhite == true && (0..<6).filter { white(store, $0) != nil } == [3])
        // The ratio of the others, at a density that clips nothing.
        #expect(abs(log10(0.2 / lent.linearRGB.blue) / log10(0.5 / lent.linearRGB.red) - 1.6 / 1.2) < 0.001)
        for _ in 0..<2000 where !store.statusNotice.text.contains("没有白色") { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.statusNotice.text.contains("1 张没有白色"))
        library.history.undo()
        #expect(store.rolls[0].assets.allSatisfy { !$0.isConverted } && white(store, 3) == nil)
    }

    @Test func earlierPhotosKeepTheirLookUntilAsked() async throws {
        let library = try await library(converted: true) { assets in
            assets[4].filmAnalysis?.densityStatistics = Self.scan(blue: 0.7)
            assets[4].adjustments.densityCalibration = DensityCalibration(maximumDensity: DensityReference(linearRGB: RGBValue(red: 0.03, green: 0.012, blue: 0.005)))
        }
        defer { library.close() }
        let store = library.store
        #expect(white(store, 3) == nil)
        store.showConsistency()
        #expect(store.consistency?.withoutWhite == 1)
        #expect(store.perform(.rollWhites))
        #expect(white(store, 3)?.isRollWhite == true)
        // Sampled by hand is sampled by hand.
        #expect(white(store, 4)?.isRollWhite == nil && white(store, 4) != nil)
        for _ in 0..<400 where store.consistency?.withoutWhite != 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.consistency?.withoutWhite == 0)
        let taken = white(store, 3)
        #expect(store.perform(.rollWhites) && white(store, 3) == taken)
        library.history.undo()
        #expect(white(store, 3) == nil)
    }

    @Test func aLentWhiteStaysWithItsFrame() async throws {
        let library = try await library(converted: true)
        defer { library.close() }
        let store = library.store
        store.takeRollWhites()
        await store.selectAsset(store.rolls[0].assets[3].id)
        try await library.settle()
        #expect(store.densityInspector.rollWhite && store.densityInspector.maximumTitle == "Dmax 同卷")
        #expect(!store.densityInspector.canSynchronize)
        store.synchronizeDensityCalibrationToCurrentRoll()
        #expect(white(store, 0) == nil)
        store.copyAdjustments()
        await store.selectAsset(store.rolls[0].assets[0].id)
        store.pasteAdjustments()
        #expect(white(store, 0) == nil)
        // Pasting the other way does not take it away either.
        store.copyAdjustments()
        await store.selectAsset(store.rolls[0].assets[3].id)
        store.pasteAdjustments()
        #expect(white(store, 3)?.isRollWhite == true)
        store.clearDensityCalibration()
        #expect(white(store, 3) == nil)
    }

    @Test func aPhotoDevelopedAloneComparesItselfWithItsRoll() async throws {
        let library = try await library(converted: true) { $0[3].isConverted = false; $0[3].filmAnalysis = nil }
        defer { library.close() }
        let store = library.store
        await store.selectAsset(store.rolls[0].assets[3].id)
        try await library.settle()
        store.convertSelected()
        for _ in 0..<1000 where white(store, 3) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(white(store, 3)?.isRollWhite == true)
    }
}

@MainActor
@Suite("Roll consistency panel", .serialized)
struct ConsistencyStoreTests {
    /// The scan of a frame under a light of this brightness.
    private static func scan(light: Double = 1, thinner: Double = 0) -> DensityStatistics {
        func lit(_ density: Double) -> RGBValue {
            let level = light * pow(10, -density)
            return RGBValue(red: 0.5 * level, green: 0.3 * level, blue: 0.2 * level)
        }
        return DensityStatistics(
            filmBaseLinear: lit(0), maximumDensityLinear: lit(1.4 - thinner), apertureSampleCount: 1_000, filmBaseSampleCount: 200,
            filmBaseSource: .filmBorder, apertureHighlightLinear: lit(max(0, 0.3 - thinner))
        )
    }

    private func settled(_ store: LibraryStore) async throws {
        for _ in 0..<400 where store.consistency?.pending != 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.consistency?.pending == 0)
    }

    @Test func comparesTheRollAndSelectsWhatIsOutOfLine() async throws {
        let library = try await DarkroomLibrary((1...8).map { "F\($0).png" }) { assets in
            for index in assets.indices where index != 6 {
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = Self.scan(light: index == 2 ? 0.75 : 1, thinner: index == 4 ? 0.5 : 0)
                assets[index].filmAnalysis = analysis
            }
        }
        defer { library.close() }
        let store = library.store
        await library.engine.record(Self.scan(light: 1.4), forFile: "F7.png")
        #expect(store.canPerform(.consistency) && store.consistency == nil)
        #expect(store.perform(.consistency))
        #expect(store.consistency?.report.frames.map(\.number) == Array(1...8))
        try await settled(store)
        // Only the frame the library knew nothing about was measured, and the
        // library still does not know: its picture stays as it was.
        #expect(await library.engine.measurements == ["F7.png"])
        #expect(store.rolls[0].assets[6].filmAnalysis == nil)
        let report = try #require(store.consistency?.report)
        #expect(report.frames.map(\.issues) == [[], [], [.dimBase], [], [.underexposed], [], [.brightBase], []])
        #expect(store.consistencyNotes.map(\.text).first == "3 张画格与整卷不一致" && store.consistencyNotes.count == 2)
        #expect(store.consistencyFrame == report.frames[0].id)

        // All of them, one kind of them, one frame.
        store.selectConsistencyOutliers()
        #expect(store.selectedAssets.map(\.filename) == ["F3.png", "F5.png", "F7.png"])
        #expect(store.consistencyFrame == report.frames[2].id)
        store.selectConsistencyOutliers(.underexposed)
        #expect(store.selectedAssets.map(\.filename) == ["F5.png"])
        store.searchText = "F1"
        store.libraryFilter.favoritesOnly = true
        store.selectConsistencyFrame(report.frames[6].id)
        #expect(store.selectedAsset?.filename == "F7.png" && store.filteredAssets.contains { $0.filename == "F7.png" })

        // A virtual copy is no other frame, and shows where its photo is.
        #expect(store.perform(.virtualCopy))
        try await library.settle()
        #expect(store.selectedAsset?.copyOf != nil && store.consistency?.report.frames.count == 8)
        #expect(store.consistencyFrame == report.frames[6].id)

        // Trashed frames leave the comparison, and the numbers move up.
        store.selectConsistencyFrame(report.frames[2].id)
        #expect(store.perform(.trash))
        for _ in 0..<400 where store.consistency?.report.frames.count != 7 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.consistency?.report.outliers.map(\.number) == [4, 6])
        store.perform(.undo)
        for _ in 0..<400 where store.consistency?.report.frames.count != 8 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.consistency?.report.outliers.map(\.number) == [3, 5, 7])

        #expect(store.perform(.consistency))
        #expect(store.consistency == nil && !store.showsConsistency)
    }

    @Test func followsTheOpenedRoll() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        var other = FilmRoll(name: "另一卷")
        other.assets = (1...3).map { FilmAsset(url: library.root.appendingPathComponent("X\($0).png")) }
        for asset in other.assets { try Data("x".utf8).write(to: asset.url) }
        store.rolls.append(other)
        #expect(store.canPerform(.consistency, source: .roll(other.id)))
        #expect(store.perform(.consistency, source: .roll(other.id)))
        for _ in 0..<400 where store.consistency?.rollID != other.id { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.selectedRollID == other.id && store.consistency?.rollID == other.id)
        try await settled(store)
        // The fake engine finds nothing to compare in these files.
        #expect(store.consistency?.report.measuredCount == 0)
        #expect(store.consistencyNotes.map(\.text) == ["至少要有 3 张用同一台相机翻拍的画格才能比较"])
        await store.selectRoll(store.rolls[0].id)
        for _ in 0..<400 where store.consistency?.rollID == other.id { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.consistency?.rollID == store.rolls[0].id)
        store.endConsistency()
    }

    @Test func valuesReadAsPhotographersWriteThem() {
        #expect(RollConsistencyFrame.text(baseDensity: 0.0523) == "+0.05 D")
        #expect(RollConsistencyFrame.text(baseDensity: -0.001) == "0.00 D")
        #expect(RollConsistencyFrame.text(exposure: -1.25) == "−1.2 EV" || RollConsistencyFrame.text(exposure: -1.25) == "−1.3 EV")
        #expect(RollConsistencyFrame.text(warmth: 41.7) == "+42 mired")
        #expect(RollConsistencyFrame.text(tint: -12.2) == "−12 CC")
        #expect(RollConsistencyIssue.allCases.map(\.title).allSatisfy { !$0.isEmpty })
    }
}

@MainActor
struct LightboxStoreTests {
    private func names(_ store: LibraryStore) -> String? { store.selectedAsset?.filename }

    @Test func looksThroughThePhotosWithOneHand() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        #expect(!store.canPerform(.lightboxBackdrop) && store.routeShortcut("c") && store.isComparing)
        #expect(store.routeShortcut("f") && store.lightbox != nil && !store.isComparing)
        #expect(store.lightboxPosition == 1 && store.lightboxPhotos.count == 4 && store.lightboxImage != nil)
        #expect(!store.canPerform(.previous) && store.canPerform(.next))

        // Left hand, right hand and a presenter's remote.
        #expect(store.routeShortcut("d", repeating: true) && names(store) == "B.png")
        #expect(store.routeShortcut("a") && names(store) == "A.png")
        #expect(store.routeShortcut("a") && names(store) == "A.png")
        #expect(store.routeShortcut("right") && store.routeShortcut("pagedown") && names(store) == "C.png")
        #expect(store.routeShortcut("end") && names(store) == "D.png" && !store.canPerform(.next))
        #expect(store.routeShortcut("home") && names(store) == "A.png")

        // Keys of the hidden workspace do nothing and are not passed on.
        for key in ["r", "q", "c", "y", "k", "t"] { #expect(store.routeShortcut(key)) }
        #expect(!store.isSpatialEditing && !store.isComparing && store.lightbox != nil)
        #expect(!store.showsPrinterKeys && store.testStrip == nil)
        #expect(!store.routeShortcut("u") && !store.routeShortcut("4", editingText: true))

        try await library.settle()
        #expect(store.routeShortcut("\\") && store.lightbox?.showsOriginal == true && !store.isShowingOriginal)
        #expect(store.lightboxRender?.isOriginal == true && store.routeShortcut("d") && store.lightboxRender?.isOriginal == false)
        #expect(store.routeShortcut("a") && store.routeShortcut("b") && store.lightboxSettings.backdrop == .gray)
        #expect(store.routeShortcut("i") && !store.lightboxSettings.showsDetails)
        #expect(store.routeShortcut("z") && store.lightboxSettings.loupeScale == 2)
        #expect(LibraryStore.storedLightboxSettings(library.platform.defaults) == store.lightboxSettings)
        #expect(store.routeShortcut("escape") && store.lightbox == nil && store.previewPages.isEmpty)
        #expect(!store.routeShortcut("a") && names(store) == "A.png")

        // Anything else brings the workspace back first.
        store.openLightbox()
        #expect(store.perform(.crop) && store.lightbox == nil && store.isSpatialEditing)
        store.openLightbox()
        #expect(!store.isSpatialEditing && store.perform(.rotateRight) && store.lightbox != nil)
    }

    @Test func marksGoOnInTheOrderTheLightboxOpenedWith() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        store.sortOrder = .ratingDescending
        #expect(store.routeShortcut("f"))
        // Without auto-advance the photo stays.
        #expect(store.routeShortcut("3") && names(store) == "A.png")
        #expect(store.lightbox?.mark == LightboxMark(number: 1, filename: "A.png", rating: 3, colorLabel: 0, isFavorite: false))
        library.platform.defaults.set(true, forKey: AutoAdvance.defaultsKey)
        #expect(store.routeShortcut("6") && names(store) == "B.png")
        #expect(store.lightbox?.mark?.colorLabel == 1 && store.lightbox?.mark?.filename == "A.png")
        #expect(store.routeShortcut("5") && names(store) == "C.png")
        // B is first in the grid now, and still before C here.
        #expect(store.filteredAssets.map(\.filename) == ["B.png", "A.png", "C.png"])
        #expect(store.routeShortcut("a") && names(store) == "B.png" && store.routeShortcut("d"))
        // The last one stays, and is marked all the same.
        #expect(store.routeShortcut("w") && names(store) == "C.png" && store.selectedAsset?.isFavorite == true)
        #expect(store.lightbox?.mark?.number == 4)

        #expect(store.routeShortcut("delete") && names(store) == "B.png" && store.lightboxPhotos.count == 2)
        #expect(store.routeShortcut("delete") && names(store) == "A.png")
        #expect(store.routeShortcut("delete") && store.lightbox == nil)
    }

    @Test func selectedPhotosAreLookedThroughAloneAndSelectedAgain() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        let ids = store.filteredAssets.map(\.id)
        store.selectAssetWithoutWaiting(ids[1])
        store.selectAssetWithoutWaiting(ids[3], mode: .toggle)
        #expect(store.routeShortcut("f") && store.lightboxPhotos == [ids[1], ids[3]] && store.lightboxPosition == 2)
        #expect(store.selectedAssetCount == 1 && store.routeShortcut("4"))
        #expect(store.rolls[0].assets.map(\.rating) == [0, 0, 0, 4])
        #expect(store.routeShortcut("left") && store.selectedAssetID == ids[1])
        #expect(store.routeShortcut("f") && store.selectedAssetIDs == [ids[1], ids[3]] && store.selectedAssetID == ids[1])

        // Something else opened behind it: go on with what is there now.
        store.openLightbox()
        store.selectAssetWithoutWaiting(ids[0])
        #expect(store.lightboxPhotos == ids && store.lightboxPosition == 1)
        store.closeLightbox()
        #expect(store.selectedAssetIDs == [ids[0]])
    }

    @Test func neighboursAreRenderedAhead() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png", "E.png"])
        defer { library.close() }
        let store = library.store
        // Measurements of the photos arrive with their thumbnails.
        func isReady(_ index: Int) -> Bool { store.previewPage(for: store.filteredAssets[index]) != nil }
        try await waitUntil { store.filteredAssets.allSatisfy { $0.filmAnalysis != nil } }
        store.openLightbox()
        try await waitUntil { isReady(1) && isReady(2) }
        #expect(store.previewPages.count == 2)
        #expect(store.routeShortcut("d") && store.lightboxImage != nil && isReady(0))
        try await waitUntil { isReady(3) }
        store.routeShortcut("end")
        try await waitUntil { store.previewPages.count == 1 }
        #expect(isReady(3))
        // A picture of an older development is not shown.
        store.perform(.previous)
        try await waitUntil { isReady(4) }
        store.mutateAsset(store.filteredAssets[4].id) { $0.adjustments.exposure = 1 }
        #expect(!isReady(4))
    }

    @Test func theSlideshowGoesRoundOrStops() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.lightboxSettings.interval = 0.05
        #expect(store.perform(.slideshow) && store.lightbox?.isPlaying == true)
        try await waitUntil { names(store) == "B.png" }
        try await waitUntil { names(store) == "A.png" }
        #expect(store.routeShortcut("s") && store.lightbox?.isPlaying == false)
        let shown = store.selectedAssetID
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.selectedAssetID == shown && store.lightbox != nil)
        store.lightboxSettings.loops = false
        store.perform(.last)
        // Play on the last photo starts from the first and ends at the last.
        #expect(store.routeShortcut("s") && names(store) == "A.png")
        try await waitUntil { store.lightbox?.isPlaying == false }
        #expect(names(store) == "B.png")
        store.closeLightbox()
        #expect(store.slideshowTask == nil)
        // A 24-megapixel scan at 100%, a small one that is shown at 180% as it is.
        #expect(LightboxSettings.magnification(1, fitted: 0.6) == 1 && LightboxSettings.magnification(1, fitted: 1.8) == 3)
        #expect(LightboxSettings.magnification(4, fitted: 1.8) == 4)
        // A value this version does not offer.
        #expect(LibraryStore.storedLightboxSettings(library.platform.defaults).interval == 5)
    }

    /// A slow render ends after the key was pressed. Its report must not
    /// replace the answer to the key.
    @Test func theAnswerToAnActionOutlivesTheRenderBehindIt() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, report = store.statusNotice
        store.setExposure(1)
        let asked = ContinuousClock.now
        #expect(store.perform(.copy))
        let answer = store.statusNotice
        #expect(answer != report)
        await store.awaitPreview()
        // The answer stays for three seconds. A busy machine may need longer.
        if asked.duration(to: .now) < .seconds(3) { #expect(store.statusNotice == answer) }
        // The next photo speaks for itself, and work in progress ends.
        store.perform(.next)
        try await waitUntil { store.statusNotice == report }
        store.perform(.compare)
        #expect(store.statusNotice.text.hasSuffix("…"))
        try await waitUntil { !store.statusNotice.text.hasSuffix("…") }
    }

    @Test func aFrameSaysWhatItWasTakenWith() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.rolls[0].filmStock = "Kodak Portra 400"
        store.rolls[0].ratedISO = 320
        store.rolls[0].filmCamera = "Leica M6"
        #expect(store.lightboxDetails(for: library.asset) == ["测试", "Kodak Portra 400 @ 320", "Leica M6"])
    }
}
