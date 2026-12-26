import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct ExportFolderTests {
    @Test func namesAreUniqueInSidebarOrderAndNestedAbovePlans() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store, root = library.root
        let photos = store.filteredAssets
        let first = FilmRoll(name: "2024 / 01", sourceFolder: root, assets: [photos[0], photos[1]])
        var second = FilmRoll(name: "2024 / 01", sourceFolder: root, assets: [photos[2]])
        store.rolls = [first, second]
        store.exportDraftAssets = [photos[2], photos[0], photos[1]]
        let plans = store.exportPlans.plans
        for plan in plans { store.selectExportPlan(plan.id, true) }
        var recipe = ExportRecipe.standardJPEG
        recipe.filenameTemplate = "{seq}"
        func requests() -> [ExportRequest] { store.exportRequests(recipe: recipe, folder: root, date: .now).map(\.request) }
        #expect(requests()[3].baseName == "002-JNL" && requests()[3].folder == root)
        store.usesRollFolders = true
        let jobs = requests()
        #expect(jobs.count == 9 && jobs[0].folder.lastPathComponent == "2024 01 (2)")
        #expect(jobs[1].folder.lastPathComponent == plans[0].name && jobs[1].folder.deletingLastPathComponent() == jobs[0].folder)
        #expect(jobs[3].folder.lastPathComponent == "2024 01" && jobs[3].baseName == "001-JNL" && jobs[6].baseName == "002-JNL")
        #expect(LibraryStore.storedExportPlans(library.platform.defaults).usesRollFolders == true)
        second.assets[0].lastExport = ExportRecord(date: .now, url: jobs[1].folder.appendingPathComponent("C.tif"), edits: "")
        store.rolls = [second, first]
        #expect(requests()[0].folder == jobs[0].folder)
        store.usesRollFolders = false
        #expect(requests()[3].folder == root)
    }

    @Test func reservedNamesAndEmptyRoll() async throws {
        for name in ["CON", "com1.jpg", "NuL", "LPT²", "aux .tif"] {
            #expect(ExportFilenameTemplate.sanitizedComponent(name) == "_" + name)
        }
        let library = try await DarkroomLibrary()
        defer { library.close() }
        library.store.rolls[0].name = " /.. "
        #expect(library.store.rollFolderNames(in: library.root).values.first == "JNL")
    }
}
