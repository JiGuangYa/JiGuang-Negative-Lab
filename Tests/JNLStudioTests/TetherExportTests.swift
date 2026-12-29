import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct TetherExportTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func setup(_ library: DarkroomLibrary, follows: Bool = false) async throws -> URL {
        let store = library.store
        let folder = library.root.appendingPathComponent("in", isDirectory: true)
        let output = library.root.appendingPathComponent("out", isDirectory: true)
        for url in [folder, output] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        store.exportDestinationFolder = output
        store.tetherSettings.followsNewest = follows
        store.tetherInterval = .seconds(3600) // Supply each directory listing and its time below.
        store.beginTether(into: store.rolls[0].id)
        await store.setTetherFolder(folder)?.value
        store.tetherDraft?.includesExisting = true
        store.tetherSettings.autoExport = true
        return folder
    }

    private func write(_ name: String, in folder: URL, size: Int = 10) throws -> WatchedFile {
        let url = folder.appendingPathComponent(name)
        try Data(repeating: 42, count: size).write(to: url)
        return WatchedFile(url: url, size: size, modified: start)
    }

    private func poll(_ store: LibraryStore, _ files: [WatchedFile]?, _ seconds: Double...) async throws {
        let id = try #require(store.tether?.id)
        for second in seconds { await store.pollTether(files, at: start + second, for: id) }
    }

    @Test func earlierSettingsAndDisabledConditions() async throws {
        let bytes = Data(#"{"converts":true,"carriesSettings":false,"playsSound":false,"followsNewest":true}"#.utf8)
        let settings = try JSONDecoder().decode(TetherSettings.self, from: bytes)
        #expect(settings.autoExport == nil && !settings.carriesSettings && !settings.playsSound)
        #expect(!String(decoding: try JSONEncoder().encode(settings), as: UTF8.self).contains("autoExport"))
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        _ = try await setup(library)
        #expect(LibraryStore.storedTetherSettings(library.platform.defaults).autoExport == true)
        store.tetherSettings.converts = false
        #expect(store.tetherExportProblem == .convert && !store.tetherAutoExports)
        store.tetherSettings.converts = true
        store.exportDestinationFolder = nil
        #expect(store.tetherExportProblem == .folder && !store.tetherAutoExports)
    }

    @Test(arguments: [true, false])
    func firstMeasurementFreezesOneRecipeWithoutTouchingAnOpenDraft(_ follows: Bool) async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library, follows: follows)
        let old = library.asset
        store.tetherSettings.exportPlanID = store.exportPlans.plans[0].id
        store.selectExportPlan(store.exportPlans.plans[1].id, true)
        store.startTether()
        if !follows { store.beginExport([old]) }
        let shot = try write("F.nef", in: folder)
        await library.engine.holdExports(true)
        try await TestEngine.$beforeThumbnail.withValue({ asset in
            if asset.url == shot.url && store.asset(id: asset.id)?.filmAnalysis == nil {
                #expect(store.exportJobs.isEmpty)
            }
        }) { try await poll(store, [shot], 0, 1) }
        let job = try #require(store.exportJobs.first)
        #expect(store.exportJobs.count == 1 && job.asset.id != old.id && job.asset.isDeveloped)
        #expect(job.asset.filmAnalysis?.densityStatistics != nil && job.recipe.format == .tiff)
        #expect(job.asset.adjustments.exposure == old.adjustments.exposure)
        if !follows { #expect(store.isShowingExportSetup && store.exportDraftAssets.map(\.id) == [old.id]) }
        store.mutateAsset(job.asset.id) { $0.adjustments.exposure = 1 }
        store.stopTether()
        await library.engine.holdExports(false)
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed && store.exportJobs.first?.asset == job.asset)
        #expect(FileManager.default.fileExists(atPath: job.destinationURL.path))
    }

    @Test func growthOfflinePairsUndoAndOldPhotosNeverRepeatAnExport() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        store.setExposure(0.4)
        store.startTether()
        let jpeg = try write("F.jpg", in: folder)
        try await poll(store, [jpeg], 0)
        try await poll(store, [jpeg, write("F.nef", in: folder, size: 1)], 1)
        let raw = try write("F.nef", in: folder)
        try await poll(store, [jpeg, raw], 2)
        #expect(store.exportJobs.isEmpty)
        try await poll(store, [jpeg, raw], 3)
        await store.exportQueueTask?.value
        library.undo()
        try await poll(store, nil, 4)
        #expect(store.tether?.isOffline == true)
        let second = try write("G.jpg", in: folder)
        try await poll(store, [raw, jpeg, second], 5, 25)
        // Even a RAW arriving later than the companion waiting period cannot export twice.
        try await poll(store, [raw, jpeg, second, write("G.nef", in: folder)], 26, 27)
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.asset.filename) == ["F.nef", "G.jpg"])
        #expect(store.tether?.exports.exported == 2 && store.tether?.isOffline == false)
        store.clearFinishedExports()
        #expect(store.tether?.exports.exported == 2)
    }

    @Test func wholeRollChangesNeedOneExplicitReexport() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        store.startTether()
        let shot = try write("F.nef", in: folder)
        try await poll(store, [shot], 0, 1)
        await store.exportQueueTask?.value
        let id = try #require(store.tether?.latestID)
        #expect(store.staleTetherExports.isEmpty)
        let white = RGBValue(red: 0.04, green: 0.02, blue: 0.01)
        var anchor = DensityReference(linearRGB: white, sourceAssetID: id, sourceFlatFieldRevision: nil)
        anchor.isRollWhite = true
        store.apply([id: RollAnchors(maximumDensity: anchor)])
        #expect(store.staleTetherExports.map(\.id) == [id] && store.exportJobs.count == 1)
        store.reexportTetherChanges()
        store.reexportTetherChanges()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.filename) == ["F-JNL.jpg", "F-JNL-2.jpg"])
        #expect(store.staleTetherExports.isEmpty && store.tether?.exports.exported == 1)
        store.apply([id: RollAnchors(filmBase: anchor, maximumDensity: anchor)])
        #expect(store.staleTetherExports.map(\.id) == [id] && store.exportJobs.count == 2)
    }

    @Test func anArrivalTakesItsRecipeAtAnalysisAndKeepsItsSequenceOnReexport() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        store.exportRecipe.filenameTemplate = "{seq}"
        store.startTether()
        try await poll(store, [write("A.nef", in: folder)], 0, 1)
        await store.exportQueueTask?.value
        let other = library.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try await TestEngine.$beforeThumbnail.withValue({ @MainActor asset in
            guard asset.filename == "B.nef" else { return }
            store.exportDestinationFolder = other
            store.exportRecipe.filenameTemplate = "new-{seq}"
        }) { try await poll(store, [write("B.nef", in: folder)], 2, 3) }
        await store.exportQueueTask?.value
        let second = try #require(store.tether?.latestID)
        #expect(store.exportJobs.map(\.filename) == ["001-JNL.jpg", "new-002-JNL.jpg"])
        #expect(store.exportJobs.last?.rootFolder == other.standardizedFileURL)
        store.mutateAsset(second) { $0.adjustments.exposure += 1 }
        store.reexportTetherChanges()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.last?.filename == "new-002-JNL-2.jpg" && store.tether?.exports.exported == 2)
    }

    @Test func deletingTheChosenPlanCannotSilentlySwitchToAnotherRecipe() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        store.tetherSettings.exportPlanID = store.exportPlans.plans[0].id
        #expect(LibraryStore.storedExportPlans(library.platform.defaults).plans[0].id == store.tetherSettings.exportPlanID)
        store.startTether()
        store.exportPlans = ExportPlans(plans: [])
        try await poll(store, [write("A.nef", in: folder)], 0, 1)
        #expect(store.tether?.received == 1 && store.exportJobs.isEmpty)
        #expect(!store.tetherAutoExports && store.tether?.exports.stopped != nil && store.tetherSettings.exportPlanID == nil)
        // The quick presets are still available without any saved plans.
        store.tetherSettings.exportFormat = .tiff
        store.setTetherAutoExport(true)
        try await poll(store, [write("B.nef", in: folder)], 2, 3)
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.filename) == ["B-JNL.tif"] && store.exportRecipe.format == .jpeg)
    }

    @Test func aSharedBaseArrivingLaterOnlyFlagsTheEarlierBorderlessFrame() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        store.tetherSettings.carriesSettings = false
        store.startTether()
        let highlight = RGBValue(red: 0.4, green: 0.25, blue: 0.15)
        let base = RGBValue(red: 0.8, green: 0.5, blue: 0.3)
        for index in 0...4 {
            let name = "N" + String(index) + ".nef"
            let scan = DensityStatistics(
                filmBaseLinear: index == 0 ? highlight : base,
                maximumDensityLinear: RGBValue(red: 0.02, green: 0.012, blue: 0.008),
                apertureSampleCount: 1_000, filmBaseSampleCount: index == 0 ? 0 : 1_000,
                filmBaseSource: index == 0 ? .frameHighlight : .filmBorder,
                apertureHighlightLinear: highlight
            )
            await library.engine.record(developed: scan, forFile: name)
            try await poll(store, [write(name, in: folder)], Double(2 * index), Double(2 * index + 1))
            await store.exportQueueTask?.value
        }
        #expect(store.exportJobs.count == 5 && store.exportJobs.first?.rollDensityReference == nil)
        #expect(store.staleTetherExports.map(\.filename) == ["N0.nef"])
        store.reexportTetherChanges()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.last?.rollDensityReference?.filmBaseLinear == base)
        #expect(store.staleTetherExports.isEmpty && store.tether?.exports.exported == 5)
    }

    #if !os(Windows)
    @Test func aLinkBelowTheWatchIsNotAValidOutputEvenWhenItPointsOutside() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        let output = try #require(store.exportDestinationFolder)
        let link = folder.appendingPathComponent("inside", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        store.startTether()
        library.platform.urls = [link]
        store.chooseExportDestinationFolder()
        #expect(store.exportDestinationFolder == output && store.alert != nil)
    }

    @Test func aLinkInsideTheWatchCannotLeadBackToExports() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        let output = try #require(store.exportDestinationFolder)
        let link = folder.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        _ = try write("export.jpg", in: output)
        #expect(FolderWatch.files(in: folder)?.isEmpty == true)
    }
    #endif

    @Test func watchAndExportTreesMustBeSeparateEvenWhenTheFolderChanges() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        let out = try #require(store.exportDestinationFolder)
        let link = library.root.appendingPathComponent("link", isDirectory: true)
        #if !os(Windows)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #endif
        var bad = [library.root, folder, folder.appendingPathComponent("child"), library.root.appendingPathComponent("IN")]
        #if !os(Windows)
        bad += [link, link.appendingPathComponent("child")]
        #endif
        for location in bad {
            store.exportDestinationFolder = location
            #expect(store.tetherDraft?.problem == .exportFolder)
            #expect(store.startTether() == nil && !store.tetherAutoExports)
        }
        store.exportDestinationFolder = out
        await store.setTetherFolder(folder)?.value
        store.tetherDraft?.includesExisting = true
        store.startTether()
        for location in bad {
            library.platform.urls = [location]
            store.chooseExportDestinationFolder()
            #expect(store.exportDestinationFolder == out && store.alert != nil)
        }
        store.exportDestinationFolder = folder
        store.beginExport([library.asset])
        store.enqueueExportDraft()
        try await poll(store, [write("F.nef", in: folder)], 1, 2)
        #expect(store.exportJobs.isEmpty && store.tether?.received == 1)
    }

    @Test(arguments: [SameNamePolicy.rename, .skip, .replace])
    func sameNameRuleStillApplies(_ policy: SameNamePolicy) async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        let occupied = try #require(store.exportDestinationFolder).appendingPathComponent("F-JNL.jpg")
        try Data([1]).write(to: occupied)
        store.exportSameName = policy
        store.startTether()
        try await poll(store, [write("F.nef", in: folder)], 0, 1)
        await store.exportQueueTask?.value
        #expect(store.tether?.exports.exported == (policy == .skip ? 0 : 1))
        #expect(try Data(contentsOf: occupied).count == (policy == .replace ? 10 : 1))
        if policy == .rename { #expect(store.exportJobs.first?.filename == "F-JNL-2.jpg") }
    }

    @Test func previousExportCannotRedirectACaptureIntoItsWatch() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        let output = try #require(store.exportDestinationFolder)
        store.previousExport = PreviousExport(recipe: .archivalTIFF, folder: folder, policy: .replace)
        store.startTether()
        store.beginExport([library.asset], previous: true)
        #expect(store.alert != nil && store.exportJobs.isEmpty)
        #expect(store.exportDestinationFolder == output && store.tetherAutoExports)
        #expect(store.exportSameName == .rename && store.exportRecipe.format == .jpeg)
        let file = try write("F.nef", in: folder)
        try await poll(store, [file], 0, 1)
        await store.exportQueueTask?.value
        #expect(store.tether?.exports.exported == 1)
        #expect(store.exportJobs.first?.destinationURL == output.appendingPathComponent("F-JNL.jpg"))
    }

    @Test func aNewDraftDoesNotBlockAJobFromTheLastSession() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        let output = try #require(store.exportDestinationFolder)
        await library.engine.holdExports(true)
        store.startTether()
        try await poll(store, [write("F.nef", in: folder)], 0, 1)
        store.stopTether()
        store.exportDestinationFolder = nil
        store.beginTether()
        await store.setTetherFolder(output)?.value
        #expect(store.tetherDraft?.problem == .exportFolder && store.startTether() == nil)
        await library.engine.holdExports(false)
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed && !store.isExportQueuePaused)
    }

    @Test func aPreviousDestinationCannotFeedItsExportsIntoAnotherSession() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        let output = try #require(store.exportDestinationFolder)
        store.startTether()
        try await poll(store, [write("F.nef", in: folder)], 0, 1)
        await store.exportQueueTask?.value
        store.stopTether()
        store.clearFinishedExports()
        store.exportDestinationFolder = folder
        store.beginTether()
        await store.setTetherFolder(output)?.value
        #expect(store.tetherDraft?.existing == 0)
        store.tetherDraft?.includesExisting = true
        store.startTether()
        _ = try write("G.nef", in: output)
        let files = try #require(FolderWatch.files(in: output))
        try await poll(store, files, 2, 4, 7)
        await store.exportQueueTask?.value
        #expect(store.tether?.received == 1 && store.exportJobs.map(\.asset.filename) == ["G.nef"])
    }

    @Test(arguments: [true, false])
    func restoredDestinationAllowsDeliberateRestart(_ full: Bool) async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        let output = try #require(store.exportDestinationFolder)
        store.startTether()
        if full { store.exportFreeSpace = { _ in 0 } }
        else { try FileManager.default.removeItem(at: output) }
        try await poll(store, [], 0)
        #expect(!store.tetherAutoExports && store.tetherExportProblem == (full ? .space : .folder))
        store.exportFreeSpace = { _ in 10_000_000 }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await poll(store, [write("A.nef", in: folder)], 1, 2)
        #expect(store.tetherExportProblem == nil && !store.tetherAutoExports && store.exportJobs.isEmpty)
        store.setTetherAutoExport(true)
        try await poll(store, [write("B.nef", in: folder)], 3, 4)
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.asset.filename) == ["B.nef"] && store.tether?.exports.stopped == nil)
    }

    @Test(arguments: [true, false])
    func aFullOrMissingDestinationStopsOnlyExport(_ full: Bool) async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        store.startTether()
        if full { store.exportFreeSpace = { _ in 0 } }
        else { try FileManager.default.removeItem(at: #require(store.exportDestinationFolder)) }
        try await poll(store, [write("F.nef", in: folder)], 0, 1)
        #expect(store.tether?.exports.stopped == (full ? .space : .folder))
        try await poll(store, [write("G.nef", in: folder)], 2, 3)
        #expect(store.tether?.received == 2 && store.exportJobs.isEmpty && !store.tetherAutoExports)
    }

    #if DEBUG
    @Test func aFailedPhotoCountsAndDiskExhaustionLeavesTheQueueResumable() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        store.startTether()
        store.beforeExportCommit = { _ in throw CocoaError(.fileWriteUnknown) }
        try await poll(store, [write("F.nef", in: folder)], 0, 1)
        await store.exportQueueTask?.value
        #expect(store.tether?.exports.failed == 1 && store.tetherAutoExports)
        store.beforeExportCommit = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        try await poll(store, [write("G.nef", in: folder)], 2, 3)
        await store.exportQueueTask?.value
        #expect(store.tether?.exports.stopped == .space && store.pendingExportCount == 1)
        try await poll(store, [write("H.nef", in: folder)], 4, 5)
        #expect(store.tether?.received == 3 && store.exportJobs.count == 2)
        store.beforeExportCommit = nil
        store.resumeExportQueue()
        await store.exportQueueTask?.value
        #expect(store.tether?.exports.exported == 1 && store.tether?.exports.failed == 1)
    }
    #endif

    @Test func aFlatMasterPlanSkipsSlidesAndLeavesTheComparisonAlone() async throws {
        let library = try await DarkroomLibrary()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library)
        var master = ExportRecipe.archivalTIFF
        master.picture = .flatMaster
        store.exportPlans.plans = [ExportPlan(name: "Master", recipe: master)]
        store.tetherSettings.exportPlanID = store.exportPlans.plans[0].id
        store.startTether()
        try await poll(store, [write("F.nef", in: folder)], 0, 1)
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(job.status == .completed && job.recipe.isFlatMaster && job.destinationURL.pathExtension == "tif")
        #expect(store.tether?.exports.exported == 1 && store.staleTetherExports.isEmpty)
        // A slide has no density master. Nothing is written and the bar says so.
        store.mutateAsset(job.asset.id) { $0.isSlide = true; $0.adjustments.exposure = 1 }
        #expect(store.staleTetherExports.map(\.id) == [job.asset.id])
        store.reexportTetherChanges()
        #expect(store.exportJobs.count == 1 && store.tether?.exports.failed == 1)
        #expect(store.statusNotice == .skippedMasters(1))
    }

    /// The first analysis learns the camera settings, the second one measures
    /// Dmax against the base of the roll. Only the second is the picture.
    @Test(arguments: [false, true])
    func aCropWaitsForTheBaseOfItsRoll(_ follows: Bool) async throws {
        func film(_ part: Double) -> RGBValue { RGBValue(red: 0.8 * part, green: 0.5 * part, blue: 0.3 * part) }
        let clear = film(1), thin = film(0.06)
        let settings = DensityScanSession(camera: "Camera", exposureTimeSeconds: 0.01, apertureFNumber: 8, isoSpeed: 100)
        func scan(_ maximum: Double, own: Bool = false, against base: RGBValue? = nil) -> DensityStatistics {
            DensityStatistics(
                filmBaseLinear: own ? clear : thin, maximumDensityLinear: film(maximum), apertureSampleCount: 1_000,
                filmBaseSampleCount: own ? 200 : 0, filmBaseSource: own ? .filmBorder : .frameHighlight,
                apertureHighlightLinear: own ? nil : thin, maximumDensityBaseLinear: base,
                scanSession: settings, rawDecodeRevision: .extendedHighlights, rollBaseRevision: DensityStatistics.currentRollBaseRevision
            )
        }
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { assets in
            for index in assets.indices {
                assets[index].isConverted = true
                assets[index].adjustments.negativeConversionMethod = .densityV1
                var analysis = FilmAnalysis.fallback
                analysis.rawDecodeRevision = .extendedHighlights
                analysis.densityStatistics = scan(0.01, own: true)
                assets[index].filmAnalysis = analysis
            }
        }
        defer { library.store.stopTether(); library.close() }
        let store = library.store, folder = try await setup(library, follows: follows)
        await library.engine.record(developed: scan(0.005), forFile: "F.nef")
        store.startTether()
        let shot = try write("F.nef", in: folder)
        let engine = library.engine
        try await TestEngine.$beforeThumbnail.withValue({ asset in
            guard asset.url == shot.url, asset.filmAnalysis?.densityStatistics != nil else { return }
            if !follows { #expect(store.exportJobs.isEmpty) }
            await engine.record(developed: scan(0.008, against: clear), forFile: "F.nef")
        }) { try await poll(store, [shot], 0, 1) }
        // The preview of the newest photo is measured by its own render. If
        // that is dropped, the end of the session still sends the photo off.
        if follows, store.exportJobs.isEmpty { store.exportWaitingArrivals() }
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(store.exportJobs.count == 1 && job.status == .completed && job.rollDensityReference?.filmBaseLinear == clear)
        if !follows {
            #expect(job.asset.filmAnalysis?.densityStatistics?.maximumDensityBaseLinear == clear)
            #expect(store.staleTetherExports.isEmpty)
        }
    }
}
