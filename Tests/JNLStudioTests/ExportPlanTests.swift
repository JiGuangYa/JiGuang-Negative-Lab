import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct ExportPlanTests {
    @Test func theSettingsAndEveryChosenPlanAreWritten() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        #expect(store.exportPlans.plans.map(\.name) == ["TIFF 16-bit", "JPEG 2048 px"] && store.exportPlans.active.isEmpty)
        store.selectExportPlan(store.exportPlans.plans[0].id, true)
        store.exportPlans.plans[0].name = "归档/底片"
        store.exportDraftAssets = store.filteredAssets
        store.exportDestinationFolder = library.root.appendingPathComponent("out", isDirectory: true)
        store.isExportQueuePausedForSave = true
        #expect(store.exportDraftFileCount == 4)
        store.enqueueExportDraft()
        // Photo by photo, each in every version.
        let files = store.exportJobs.map { $0.destinationURL.path.components(separatedBy: "/out/").last }
        #expect(files == ["A-JNL.jpg", "归档 底片/A-JNL.tif", "B-JNL.jpg", "归档 底片/B-JNL.tif"])
        #expect(store.exportJobs.map(\.recipe.format) == [.jpeg, .tiff, .jpeg, .tiff])
        #expect(LibraryStore.storedExportPlans(library.platform.defaults) == store.exportPlans)

        // Side by side in one folder no file replaces another.
        store.exportPlans.usesSubfolders = false
        store.exportPlans.plans[0].recipe = .standardJPEG
        store.exportDraftAssets = [store.filteredAssets[0]]
        store.enqueueExportDraft()
        #expect(store.exportJobs.suffix(2).map(\.destinationURL.lastPathComponent) == ["A-JNL-2.jpg", "A-JNL-3.jpg"])
    }

    @Test func plansAreSavedRenamedUpdatedAndDeleted() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        var recipe = ExportRecipe.standardJPEG
        recipe.maxLongEdge = 2_048
        // Cancelled, then taken as offered. The name becomes a folder, so it is unique.
        library.platform.answers = [nil, "JPEG 2048 px"]
        store.saveExportPlanWithPrompt(recipe)
        #expect(store.exportPlans.plans.count == 2)
        store.saveExportPlanWithPrompt(recipe)
        #expect(store.exportPlans.plans.last?.name == "JPEG 2048 px 2")
        let id = try #require(store.exportPlans.plans.last?.id)
        library.platform.answers = ["tiff 16-BIT", ""]
        store.renameExportPlanWithPrompt(id)
        #expect(store.exportPlans.plans.last?.name == "tiff 16-BIT 2")
        recipe.frame = ExportFrame()
        store.updateExportPlan(id, recipe)
        store.selectExportPlan(id, true)
        #expect(store.exportPlans.active.first?.recipe.frame != nil)
        store.deleteExportPlanWithConfirmation(id)
        #expect(store.exportPlans.plans.count == 2 && store.exportPlans.selected.isEmpty)
        #expect(library.platform.prompts == [.saveExportPlan, .saveExportPlan, .renameExportPlan, .deleteExportPlan])
    }

    @Test func damagedPlansFallBack() throws {
        let defaults = try #require(UserDefaults(suiteName: "JNLExportPlanTests." + UUID().uuidString))
        defaults.set(Data("{".utf8), forKey: LibraryStore.exportPlansDefaultsKey)
        #expect(LibraryStore.storedExportPlans(defaults).plans.count == 2)
        let plan = ExportPlan(name: String(repeating: "长", count: 99), recipe: .standardJPEG)
        let plans = ExportPlans(plans: [plan, plan], selected: [plan.id, UUID()]).normalized
        #expect(plans.plans.count == 1 && plans.plans[0].name.count == 60 && plans.selected == [plan.id])
    }
}
