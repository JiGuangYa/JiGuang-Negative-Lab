import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct FlatMasterPlanTests {
    @Test func mixedPlanSkipsOnlyTheIneligibleMasters() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"]) { assets in
            assets[1].isConverted = false
            assets[1].isSlide = true
            assets[2].isConverted = false
            assets[2].isSlide = true
            assets[2].retouchedFrom = assets[0].id
            assets[3].isConverted = false
        }
        defer { library.close() }
        let store = library.store
        library.platform.isInFront = false
        var now: TimeInterval = 0
        store.uptime = { now += LibraryStore.noticeDelay + 1; return now }
        let draft = ExportRecipe(filenameSuffix: "-proof", frame: .init(), sharpening: .init(), picture: .flatMaster)
        store.saveExportPlan("Master", draft)
        let plan = try #require(store.exportPlans.plans.last)
        store.selectExportPlan(plan.id, true)
        store.selectAllVisible()
        store.exportSelection()
        #expect(store.exportDraftFileCount == 4)
        #expect(store.exportDraftSkipped.undeveloped.count == 1)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.map(\.filename) == ["A-JNL.jpg", "A-flat.tif", "B-JNL.jpg", "C-JNL.jpg"])
        #expect(store.statusNotice.parts.first?.key == "studio.done")
        #expect(store.statusNotice.parts.last?.key == "studio.skippedMasters")
        #expect(store.statusNotice.parts.last?.arguments == ["3"])
        #expect(library.platform.notices.last?.text.contains(StudioMessage.skippedMasters(3).text) == true)
        let plans = LibraryStore.storedExportPlans(library.platform.defaults)
        #expect(plans.active.first?.recipe == draft)
        store.loadExportQueue()
        #expect(store.exportJobs.filter { $0.recipe.isFlatMaster }.first?.recipe == draft.normalized)
        #expect(store.exportJobs.allSatisfy { $0.status == .completed })
    }

    @Test func slidesAloneGetNoFileAndAnExplicitCount() async throws {
        let library = try await DarkroomLibrary(["slide.png"]) { assets in
            assets[0].isConverted = false
            assets[0].isSlide = true
        }
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        store.exportRecipe.picture = .flatMaster
        #expect(store.exportDraftFileCount == 0)
        #expect(!store.canEnqueueExportDraft && store.exportFilenamePreview.isEmpty)
        store.enqueueExportDraft()
        #expect(store.exportJobs.isEmpty && !store.isShowingExportSetup)
        #expect(store.statusNotice == .skippedMasters(1))
    }

    @Test func quickMasterSkipsUnconvertedWithoutStartingConversion() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { assets in
            assets[1].isConverted = false
        }
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        store.exportRecipe.picture = .flatMaster
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        store.beginExport([library.photo(1)], previous: true)
        #expect(store.statusNotice == .skippedMasters(1))
        #expect(library.platform.prompts.isEmpty && store.exportJobs.count == 1)
    }

    @Test func legacyMasterKeepsItsSnapshotAndTakesTheRollBase() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"]) { assets in
            for i in assets.indices {
                let base = RGBValue(red: 0.8, green: 0.3, blue: 0.2)
                let light = RGBValue(red: 0.5, green: 0.2, blue: 0.1)
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = DensityStatistics(
                    filmBaseLinear: i == 3 ? light : base,
                    maximumDensityLinear: .init(red: 0.02, green: 0.01, blue: 0.006),
                    apertureSampleCount: 1000, filmBaseSampleCount: 500,
                    filmBaseSource: i == 3 ? .frameHighlight : .filmBorder, apertureHighlightLinear: light
                )
                assets[i].filmAnalysis = analysis
            }
            assets[0].isConverted = false
            assets[0].isSlide = true
            assets[3].adjustments.negativeConversionMethod = .adaptiveLegacy
            assets[3].adjustments.colorLookID = UUID()
            assets[3].adjustments.exposure = 1.3
        }
        defer { library.close() }
        let store = library.store, negative = library.photo(3)
        store.beginExport([library.photo(0), negative])
        store.exportRecipe = ExportRecipe(filenameTemplate: "{seq}-{name}", picture: .flatMaster)
        #expect(store.exportFilenamePreview == "002-D-flat.tif")
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(job.filename == "002-D-flat.tif")
        #expect(job.asset.adjustments == negative.adjustments)
        #expect(job.rollDensityReference?.contributingFrameCount == 2)
        #expect(job.failureMessage == nil && job.status == .completed)
        #expect(library.state(3) == .current)
    }

    @Test func aMasterDoesNotOverwriteTheFinishedDefaults() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let finished = ExportRecipe(colorSpace: .displayP3, jpegQuality: 0.74, filenameSuffix: "-proof",
                                    maxLongEdge: 2048, frame: .init(), sharpening: .init())
        store.exportSelection()
        store.exportRecipe = finished
        store.exportRecipe.picture = .flatMaster
        #expect(store.exportFilenamePreview == "A-flat.tif")
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        #expect(store.exportState(of: library.asset) == .current)
        store.loadExportQueue()
        #expect(store.exportRecipe.isFlatMaster)
        store.exportRecipe.picture = .finished
        #expect(store.exportRecipe == finished)
        #expect(try !String(decoding: JSONEncoder().encode(store.exportRecipe), as: UTF8.self).contains("picture"))
    }
}
