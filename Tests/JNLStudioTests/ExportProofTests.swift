import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite
struct ExportProofTests {
    @Test func nativePixelsAtEveryEdge() throws {
        let middle = try ExportProofCrop(width: 801, height: 601, x: 0.5, y: 0.5)
        #expect(middle.width == 320 && middle.height == 192)
        #expect(middle.left == 241 && middle.top == 205)
        let corner = try ExportProofCrop(width: 900, height: 600, x: 1, y: 1)
        #expect(corner.left == 580 && corner.top == 408)
        let tiny = try ExportProofCrop(width: 48, height: 24, x: 1, y: 1)
        #expect(tiny.left == 0 && tiny.top == 0 && tiny.width == 48 && tiny.height == 24)
        #expect(throws: (any Error).self) { try ExportProofCrop(width: 10, height: 100, x: -1, y: 0) }
        #expect(throws: (any Error).self) { try ExportProofCrop(width: Int.max, height: Int.max, x: 0, y: 0) }
    }
}

private enum ProofGate {
    @TaskLocal static var decode: (@MainActor @Sendable () async throws -> Void)?
}

extension TestEngine {
    func readExportProof(_ jpeg: Data, x: Double, y: Double) async throws -> (ExportProofCrop, StudioImage) {
        // A codec can still return success after being cancelled.
        try await ProofGate.decode?()
        let crop = try ExportProofCrop(width: 800, height: 600, x: x, y: y)
        return (crop, StudioImage(width: crop.width, height: crop.height, storage: jpeg))
    }
}

@MainActor
@Suite(.serialized)
struct ExportProofStoreTests {
    private func reach(_ pause: RenderPause) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !pause.isWaiting && ContinuousClock.now < deadline { await Task.yield() }
        try #require(pause.isWaiting)
    }

    private func start(_ store: LibraryStore, _ recipe: ExportRecipe = .standardJPEG, x: Double = 0.5) -> UUID {
        let token = UUID()
        store.requestExportProof(token: token, recipe: recipe, x: x, y: 0.5)
        return token
    }

    @Test func onePhotoOnlyWithPlansAndSkippedNames() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { photos in
            for index in photos.indices {
                photos[index].isConverted = false
                photos[index].isSlide = true
                photos[index].originalFileInfo = OriginalFileInfo(url: photos[index].url, metadata: .init(pixelWidth: 800, pixelHeight: 600))
            }
        }
        defer { library.close() }
        let store = library.store
        let plan = ExportPlan(name: "Other", recipe: .archivalTIFF)
        store.exportPlans = ExportPlans(plans: [plan], selected: [plan.id])
        store.exportSameName = .skip
        store.beginExport(store.allAssets)
        let folder = try #require(store.exportSetupFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = folder.appendingPathComponent("A-JNL.jpg")
        try Data([1, 2, 3]).write(to: existing)
        let original = store.exportRecipe, before = store.exportJobs
        store.proofDelay = .zero
        store.exportFreeSpace = { _ in 1 }
        var draft = ExportRecipe(jpegQuality: 0.78, sharpening: .init(target: .matte, strength: .high))
        draft.maxLongEdge = 800
        store.checkExport(recipe: draft)
        await store.exportCheckTask?.value
        let check = try #require(store.exportPreflight)
        #expect(check.files == 5 && check.skipped == 1 && check.isShortOfSpace)
        #expect(await library.engine.recipes.isEmpty)
        let token = start(store, draft)
        await store.exportProofTask?.value
        let initial = try #require(store.exportProof?.info)
        #expect(store.exportProof?.token == token && initial.assetID == store.exportDraftAssets.first?.id)
        let estimate = try #require(store.exportProofEstimate)
        #expect(estimate.files == 5 && estimate.skipped == 1 && estimate.sampleSkipped && estimate.rough == 3)
        #expect(estimate.kilobytes == 8_641)
        #expect(store.exportPreflight == check)
        #expect(initial.bytes == Data("fixture A.png".utf8).count)
        _ = start(store, draft, x: 1)
        await store.exportProofTask?.value
        #expect(store.exportProof?.info?.crop.left == 480)
        #expect(await library.engine.recipes == [draft])
        store.cancelExportProof()
        #expect(store.exportProofImage == nil && store.exportProof == nil && store.exportProofSample == nil)
        #expect(store.exportJobs == before && store.exportRecipe == original && store.exportSameName == .skip)
        #expect(!library.history.canUndo && store.previousExport == nil && store.allAssets.allSatisfy { $0.lastExport == nil })
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["A-JNL.jpg"])
        #expect(try Data(contentsOf: existing) == Data([1, 2, 3]))
    }

    @Test func onlyTheLatestWaiterSurvivesABlockedCodec() async throws {
        let lane = ExportProofLane()
        #expect(await lane.enter())
        var started = 0
        let old = Task {
            started = 1
            return await lane.enter()
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while started != 1 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(started == 1)
        let latest = Task {
            started = 2
            return await lane.enter()
        }
        while started != 2 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(started == 2)
        lane.leave()
        #expect(await !old.value)
        #expect(await latest.value)
        lane.leave()
    }

    @Test func lateDecodeCannotWinAfterAtoBtoAOrClosingThePanel() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        store.proofDelay = .zero
        let first = RenderPause(), last = RenderPause()
        defer { first.resume(); last.resume() }
        let old = ProofGate.$decode.withValue({ await first.pause() }) { start(store, x: 0) }
        try await reach(first)
        _ = start(store, ExportRecipe(jpegQuality: 0.2))
        let fresh = ProofGate.$decode.withValue({ await last.pause() }) { start(store, x: 1) }
        store.cancelExportProof(token: old)
        first.resume()
        try await reach(last)
        #expect(first.wasCancelled && store.exportProof?.token == fresh && store.exportProofImage == nil)
        last.resume()
        await store.exportProofTask?.value
        #expect(store.exportProof?.info?.crop.left == 480)
        #expect(await library.engine.recipes.count == 2)
        let close = RenderPause()
        defer { close.resume() }
        _ = ProofGate.$decode.withValue({ await close.pause() }) { start(store) }
        try await reach(close)
        let running = store.exportProofTask
        store.cancelExportSetup()
        close.resume()
        await running?.value
        #expect(close.wasCancelled && store.exportProof == nil && store.exportProofImage == nil)
        #expect(store.exportJobs.isEmpty && !library.history.canUndo)
    }

    @Test func replacesOriginalWhileDecoderIsHeld() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, pause = RenderPause()
        defer { pause.resume() }
        store.exportSelection()
        store.proofDelay = .zero
        _ = ProofGate.$decode.withValue({ await pause.pause() }) { start(store) }
        try await reach(pause)
        try Data("fixture B.png".utf8).write(to: library.asset.url, options: .atomic)
        pause.resume()
        await store.exportProofTask?.value
        #expect(store.exportProof?.failure == .changed && store.exportProofImage == nil && store.exportProofSample == nil)
        try FileManager.default.removeItem(at: library.asset.url)
        _ = start(store)
        await store.exportProofTask?.value
        #expect(store.exportProof?.failure == .offline && store.exportProofImage == nil)
    }

    @Test func selectionBusyAndReadOnlyRejectStaleWork() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, pause = RenderPause()
        defer { pause.resume() }
        store.exportSelection()
        store.proofDelay = .zero
        library.platform.isShortOfMemory = true
        #expect(store.exportProofBlock == .busy)
        _ = start(store)
        library.platform.isShortOfMemory = false
        store.protectedSideFiles[store.storage.exportQueue] = .literal("locked")
        #expect(store.exportProofBlock == .locked)
        _ = start(store)
        store.protectedSideFiles[store.storage.exportQueue] = nil
        _ = start(store, .archivalTIFF)
        #expect(store.exportProof == nil && store.exportProofTask == nil)
        _ = ProofGate.$decode.withValue({ await pause.pause() }) { start(store) }
        try await reach(pause)
        let selection = store.selectedAssetIDs
        store.selectedAssetIDs = []
        store.selectedAssetIDs = selection
        pause.resume()
        await store.exportProofTask?.value
        #expect(store.exportProofImage == nil && store.exportProof == nil && pause.wasCancelled)
        #expect(await library.engine.recipes.count == 1)
    }

    @Test func cleanupAfterFailedEncodeCancellationAndDecodeError() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let temp = library.root.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        let input = ExportProofInput(asset: library.asset, recipe: .standardJPEG, metadata: store.exportMetadata(for: library.asset))
        let pause = RenderPause()
        defer { pause.resume() }
        let work = TestEngine.$beforeExport.withValue({ await pause.pause() }) {
            Task { try await ExportProofSample.encode(input, engine: library.engine, expected: nil, temporary: temp) }
        }
        try await reach(pause)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path).count == 1)
        work.cancel()
        pause.resume()
        do { _ = try await work.value; Issue.record("Cancelled proof succeeded") }
        catch is CancellationError {}
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
        store.exportSelection()
        store.proofDelay = .zero
        _ = ProofGate.$decode.withValue({ throw CocoaError(.fileReadCorruptFile) }) { start(store) }
        await store.exportProofTask?.value
        #expect(store.exportProof?.failure == .failed && store.exportProofImage == nil && store.exportProofSample == nil)
        let file = library.asset.url
        do {
            _ = try await TestEngine.$beforeExport.withValue({ try? FileManager.default.removeItem(at: file) }) {
                try await ExportProofSample.encode(input, engine: library.engine, expected: nil, temporary: temp)
            }
            Issue.record("Failed encode returned a sample")
        } catch {
            #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
        }
    }

    @Test func aVisibleProofIsRetiredOnDiskChangeOrMemoryPressure() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.exportSelection()
        store.proofDelay = .zero
        _ = start(store)
        await store.exportProofTask?.value
        try #require(store.exportProofImage != nil)
        library.platform.release?()
        #expect(store.exportProof?.failure == .busy && store.exportProofSample == nil)
        _ = start(store)
        await store.exportProofTask?.value
        try #require(store.exportProofImage != nil)
        try Data("fixture B.png".utf8).write(to: library.asset.url, options: .atomic)
        await store.verifyExportProofSource()?.value
        #expect(store.exportProof?.failure == .changed && store.exportProofImage == nil && store.exportProofSample == nil)
    }

    @Test func bigHeaderRejectedBeforeFullDecode() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        await library.engine.record(ImageMetadata(pixelWidth: 60_000, pixelHeight: 50_000), for: library.asset.url)
        library.store.exportSelection()
        library.store.proofDelay = .zero
        _ = start(library.store)
        await library.store.exportProofTask?.value
        #expect(library.store.exportProof?.failure == .large)
        #expect(await library.engine.recipes.isEmpty)
    }
}

extension ExportProofTests {
    @Test func estimatesUseFinalPixelsKeepUnknownSizesAndNeverDiscountReplacements() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let crop = try ExportProofCrop(width: 800, height: 600, x: 0.5, y: 0.5)
        let sample = ExportProofInfo(assetID: id, bytes: 20_001, crop: crop, grayscale: false, colorSpace: .sRGB)
        let output = ExportRecipe(maxLongEdge: 800)
        var projection = ExportProjection(recipe: output, sampleID: id, sampleGray: false)
        let requests = [
            ExportRequest(photo: id, folder: root, baseName: "sample", pathExtension: "jpg", estimatedBytes: 99_000, mainOutput: true),
            ExportRequest(photo: UUID(), folder: root, baseName: "scaled", pathExtension: "jpg",
                          estimatedBytes: 50_000, mainOutput: true, pictureSize: (1600, 1200)),
            ExportRequest(photo: UUID(), folder: root, baseName: "unknown", pathExtension: "jpg", mainOutput: true),
            ExportRequest(photo: UUID(), folder: root, baseName: "gray", pathExtension: "jpg",
                          estimatedBytes: 5_000, grayscale: true, mainOutput: true),
            ExportRequest(photo: UUID(), folder: root, baseName: "plan", pathExtension: "tif", estimatedBytes: 6_000),
        ]
        try Data(repeating: 0, count: 50_000).write(to: root.appendingPathComponent("sample.jpg"))
        var targets = ExportTargets(policy: .replace)
        let check = targets.preflight(requests, freeBytes: 200_000) { projection.include($0) }
        #expect(check.replaced == 1 && check.estimatedBytes == nil)
        let value = try #require(projection.estimate(sample, preflight: check))
        #expect(value.kilobytes == 52 && value.missing == 1 && value.files == 5 && value.rough == 2)
        var skipped = ExportTargets(policy: .skip)
        var empty = ExportProjection(recipe: output, sampleID: id, sampleGray: false)
        let none = skipped.preflight([requests[0]], freeBytes: 0) { empty.include($0) }
        let zero = try #require(empty.estimate(sample, preflight: none))
        #expect(zero.files == 0 && zero.skipped == 1 && zero.sampleSkipped && zero.kilobytes == 0)
        let framed = ExportRecipe(maxLongEdge: 800, frame: .init(shape: .square))
        #expect(framed.proofArea((1600, 1200)) == 640_000)
    }
}
