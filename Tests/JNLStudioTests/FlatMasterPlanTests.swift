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
        store.enqueueExportDraft()
        #expect(store.exportJobs.isEmpty && !store.isShowingExportSetup)
        #expect(store.statusNotice == .skippedMasters(1))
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
