import Foundation
import JNLCore
@testable import JNLStudio
import Testing

@MainActor
struct LinearDNGStoreTests {
    @Test func olderRecipesRoundTripAndDraftSettingsSurvive() throws {
        let old = Data(#"{"format":"jpeg","bitDepth":8,"colorSpace":"displayP3","jpegQuality":0.87,"filenameSuffix":"-proof"}"#.utf8)
        var recipe = try JSONDecoder().decode(ExportRecipe.self, from: old)
        #expect(!recipe.isNegativeMaster && !recipe.isLinearDNG)
        recipe.grayscale = true
        recipe.frame = .init()
        recipe.sharpening = .init()
        recipe.filenameTemplate = "{seq}-{name}"
        recipe.maxLongEdge = 1600
        let finished = recipe
        recipe.outputPicture = .linearDNG
        let stored = try JSONEncoder().encode(recipe)
        #expect(try JSONDecoder().decode(ExportRecipe.self, from: stored) == recipe)
        let job = recipe.normalized
        #expect(job.fileExtension == "dng" && job.filenameSuffix == "-negative")
        #expect(job.bitDepth == .sixteen && job.colorSpace == .sRGB && job.maxLongEdge == 1600)
        #expect(job.frame == nil && job.sharpening == nil && job.grayscale == nil)
        #expect(job.normalized == job && !job.isFlatMaster)
        recipe.outputPicture = .flatMaster
        #expect(recipe.normalized.fileExtension == "tif" && !recipe.isLinearDNG)
        recipe.outputPicture = .finished
        #expect(recipe == finished)
        #expect(try !String(decoding: JSONEncoder().encode(recipe), as: UTF8.self).contains("linearDNG"))
    }

    @Test func mixedPlanAndOriginalDNGCollision() async throws {
        let library = try await DarkroomLibrary(["A.dng", "A-negative.dng", "slide.png"]) { photos in
            photos[0].adjustments.exposure = 1.5
            photos[2].isConverted = false
            photos[2].isSlide = true
        }
        defer { library.close() }
        let store = library.store
        let first = library.photo(0), second = library.photo(1)
        let bytes = try Data(contentsOf: second.url)
        store.exportDestinationFolder = library.root
        store.exportSameName = .replace
        store.exportPlans.usesSubfolders = false
        store.saveExportPlan("Scan", ExportRecipe(embedsMetadata: false, linearDNG: true))
        let plan = try #require(store.exportPlans.plans.last)
        store.selectExportPlan(plan.id, true)
        store.beginExport([first, library.photo(2)])
        #expect(store.exportDraftFileCount == 3)
        store.enqueueExportDraft()
        store.exportRecipe = .archivalTIFF
        store.setExposure(-1)
        await store.exportQueueTask?.value
        store.loadExportQueue()
        let job = try #require(store.exportJobs.first { $0.recipe.isLinearDNG })
        #expect(job.status == .completed && job.filename == "A-negative-2.dng")
        #expect(job.asset.adjustments.exposure == 1.5 && !job.recipe.resolvedEmbedsMetadata)
        #expect(store.exportJobs.count == 3 && store.exportJobs.filter { $0.recipe.format == .jpeg }.count == 2)
        #expect(try Data(contentsOf: second.url) == bytes)
        #expect(try Data(contentsOf: first.url) == Data("fixture A.dng".utf8))
    }

    @Test func exportsAlongsideScansDoNotReappearAsNewOriginals() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let file = library.root.appendingPathComponent("renamed.dng")
        try Data().write(to: file)
        let recipe = ExportRecipe(embedsMetadata: false, linearDNG: true)
        _ = try LinearDNG.write(to: file, recipe: recipe, metadata: nil) { append in
            try append(0, 256, 128, Data(count: 256 * 128 * 8))
        }
        try Data("camera original".utf8).write(to: library.root.appendingPathComponent("C-negative.dng"))
        await store.findNewPhotos(ofRoll: store.rolls[0].id)?.value
        #expect(store.newPhotosDraft?.files.map(\.name) == ["C-negative.dng"])
    }

    @Test func noLongerEligibleBeforeConfirmation() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        store.exportRecipe = ExportRecipe(linearDNG: true)
        store.rolls[0].assets[0].isConverted = false
        store.rolls[0].assets[0].isSlide = true
        store.enqueueExportDraft()
        #expect(store.exportJobs.isEmpty && !store.isShowingExportSetup)
    }

    #if DEBUG
    @Test func changedInputDuringEncodeIsNeverPublished() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let source = library.asset.url
        store.beforeExportCommit = { _ in try Data("changed".utf8).write(to: source, options: .atomic) }
        store.exportSelection()
        store.exportRecipe = ExportRecipe(linearDNG: true)
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(job.status == .failed && !FileManager.default.fileExists(atPath: job.destinationURL.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: job.rootFolder.path).isEmpty)
    }

    @Test func cancellationSpacePauseAndRetry() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        store.exportRecipe = ExportRecipe(linearDNG: true)
        store.beforeExportCommit = { _ in store.cancelPendingExports() }
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(job.status == .cancelled && !FileManager.default.fileExists(atPath: job.destinationURL.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: job.rootFolder.path).isEmpty)
        store.beforeExportCommit = { _ in throw POSIXError(.ENOSPC) }
        store.retryExportJob(job.id)
        await store.exportQueueTask?.value
        #expect(store.exportPause?.reason == .space)
        store.beforeExportCommit = nil
        store.loadExportQueue()
        store.resumeExportQueue()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .completed && store.exportJobs.first?.recipe == job.recipe)
        #expect(try FileManager.default.contentsOfDirectory(atPath: job.rootFolder.path) == [job.filename])
    }
    #endif
}
