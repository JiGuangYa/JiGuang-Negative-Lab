import Foundation
import JNLCore
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

@MainActor
private final class SequencePrinter: PagePrinter {
    var paper = PrinterPaper(width: 120, height: 180)
    var pages = [(PrintRaster, PrintRect)]()
    var finished = false, cancelled = false
    func print(_ picture: PrintRaster, in rect: PrintRect) async throws { pages.append((picture, rect)) }
    func finish() async throws { finished = true }
    func cancel() { cancelled = true }
}

@Suite(.serialized) @MainActor
struct FrameSequenceBridgeTests {
    private func start(_ s: Session) async throws -> FrameSequenceState {
        _ = try await s.load()
        let store = s.bridge.store
        let paths = try ["2.png", "3.png"].map { name -> String in
            let file = s.root.appendingPathComponent(name)
            try Data([4, 5]).write(to: file)
            return file.path
        }
        try await s.send("command", ["type": "import", "paths": paths])
        await store.selectSection(.allPhotos)
        store.selectAllVisible()
        await store.awaitPreview()
        for a in store.selectedAssets {
            store.mutateAsset(a.id) {
                $0.isSlide = true
                $0.isConverted = false
                $0.caption = "NOT-A-CAPTION"
                $0.adjustments.rotationQuarterTurns = 0
            }
        }
        try await s.send("command", ["type": "photoPrint", "action": "compose"])
        await store.photoPrintTask?.value
        let draft = try #require(s.bridge.snapshot().photoPrint?.sequence)
        try #require(draft.problem == nil && draft.order.count == 3 && draft.prepared == 3)
        s.platform.choosePanel = { [root = s.root] _ in [root] }
        return draft
    }

    @Test func controlsSendAnOrderedBoundedPictureAndOnePage() async throws {
        let s = try Session()
        defer { s.cleanup() }
        let original = try await start(s), store = s.bridge.store
        let token = original.token.uuidString, frame = original.order[0].uuidString
        for _ in 0..<2 {
            try await s.send("command", ["type": "photoPrint", "action": "later", "token": token, "frame": frame])
        }
        let settings: [String: Any] = ["gap": 0, "vertical": true, "background": "charcoal", "format": "jpeg", "colorSpace": "sRGB"]
        try await s.send("command", ["type": "photoPrint", "action": "changeSequence", "token": token, "sequence": settings])
        let draft = try #require(s.bridge.snapshot().photoPrint?.sequence)
        #expect(draft.order == [original.order[1], original.order[2], original.order[0]])
        #expect(draft.width == 96 && draft.height == 192)
        try await s.send("preview", ["assetID": frame, "purpose": "sequence", "revision": 1, "renderRevision": draft.revision,
                                      "sequenceToken": token, "maxDimension": 128, "original": false])
        let deadline = ContinuousClock.now + .seconds(10)
        while s.sizes["sequence"] == nil && ContinuousClock.now < deadline { await Task.yield() }
        #expect(s.sizes["sequence"] == [64, 128])
        let bad = try await s.send("command", ["type": "photoPrint", "action": "undoSequence", "token": UUID().uuidString])
        #expect(bad?["ok"] as? Bool == false)
        let badFormat = try await s.send("command", [
            "type": "photoPrint", "action": "changeSequence", "token": token,
            "sequence": ["gap": 0, "vertical": true, "background": "charcoal", "format": "avif", "colorSpace": "sRGB"]
        ])
        #expect(badFormat?["ok"] as? Bool == false)
        #expect(s.bridge.snapshot().photoPrint?.sequence?.revision == draft.revision)
        let printer = SequencePrinter()
        s.platform.startPrinting = { pages in
            #expect(pages == 1)
            return printer
        }
        try await s.send("command", ["type": "photoPrint", "action": "printSequence", "margin": 10, "token": token])
        await store.photoPrintTask?.value
        try #require(printer.finished && printer.pages.count == 1 && !printer.cancelled, "\(store.alert?.text ?? "")")
        #expect(printer.pages[0].0.width == 96 && printer.pages[0].0.height == 192)
        #expect(printer.pages[0].1 == PrintRect(x: 20, y: 10, width: 80, height: 160))
        #expect(store.photoPrint == nil && store.exportJobs.isEmpty)
    }

    @Test func delayedJobRoundTripsAndDoesNotChangeTheContributors() async throws {
        let s = try Session()
        defer { s.cleanup() }
        let draft = try await start(s), store = s.bridge.store
        store.isExportQueuePausedForSave = true
        store.moveSequenceFrame(draft.order[0], earlier: false)
        store.changeSequence(.init(gap: 10, background: .warmWhite, format: .tiff, colorSpace: .displayP3))
        let expectedOrder = store.photoPrint?.sequence?.order
        let path = s.root.appendingPathComponent("JNL-Sequence.tif")
        try Data([9]).write(to: path)
        let recipe = store.exportRecipe
        try await s.send("command", ["type": "photoPrint", "action": "exportSequence", "token": draft.token.uuidString])
        let job = try #require(store.exportJobs.first)
        #expect(job.filename != path.lastPathComponent && job.metadata == nil && !job.recipe.resolvedEmbedsMetadata)
        #expect(job.status == .queued && job.sequence?.sources.map(\.asset.id) == expectedOrder)
        #expect(job.sequence?.sources.allSatisfy { $0.asset.caption == nil } == true)
        let frozen = try Data(contentsOf: s.platform.storage.exportQueue)
        let loaded = try JSONDecoder().decode(ExportQueueDocument.self, from: frozen)
        #expect(loaded.jobs == [job])
        store.mutateAsset(draft.order[0]) { $0.adjustments.rotationQuarterTurns = 1 }
        store.loadExportQueue()
        store.resumeExportQueue()
        await store.exportQueueTask?.value
        let completed = try #require(store.exportJobs.first)
        try #require(completed.status == .completed, "\(completed.failureMessage ?? "")")
        #expect(completed.sequence == job.sequence)
        #expect(store.exportRecipe == recipe && store.selectedAssets.allSatisfy { $0.lastExport == nil })
        #expect(store.asset(id: draft.order[0])?.adjustments.rotationQuarterTurns == 1)
        #expect(try Data(contentsOf: path) == Data([9]))
        let output = try Data(contentsOf: completed.destinationURL)
        #expect(output.range(of: ICCProfile.data(for: .displayP3)) != nil)
        #expect(output.range(of: Data("NOT-A-CAPTION".utf8)) == nil)
        #expect(output.range(of: Data("xmpmeta".utf8)) == nil)
        var ordinary = job
        ordinary.sequence = nil
        let old = try JSONEncoder().encode(ExportQueueDocument(schemaVersion: 2, jobs: [ordinary]))
        #expect(!String(decoding: old, as: UTF8.self).contains("\"sequence\":"))
        #expect(try JSONDecoder().decode(ExportQueueDocument.self, from: old).jobs == [ordinary])
    }

    @Test(arguments: [false, true]) func fileChangedAfterEnqueue(offline: Bool) async throws {
        let s = try Session()
        defer { s.cleanup() }
        let draft = try await start(s), store = s.bridge.store
        store.isExportQueuePausedForSave = true
        store.exportSequence()
        let job = try #require(store.exportJobs.first)
        let original = try #require(store.asset(id: draft.order.last!)?.url)
        if offline { try FileManager.default.removeItem(at: original) }
        else { try Data([10, 11, 12, 13]).write(to: original) }
        store.resumeExportQueue()
        await store.exportQueueTask?.value
        #expect(store.exportJobs.first?.status == .failed)
        #expect(store.exportJobs.first?.failureMessage == (offline ? SequenceFailure.unavailable : .changed).errorDescription)
        #expect(!FileManager.default.fileExists(atPath: job.destinationURL.path))
    }

    @Test func aSmallSheetLimitsTheWholePictureAtPrinterResolution() async throws {
        let s = try Session()
        defer { s.cleanup() }
        _ = try await start(s)
        let printer = SequencePrinter(), store = s.bridge.store
        printer.paper = PrinterPaper(width: 15, height: 18)
        s.platform.startPrinting = { _ in printer }
        store.changeSequence(.init(gap: 0))
        await store.printSequence(margin: 0)?.value
        let (raster, rect) = try #require(printer.pages.first)
        // 18 mm at 300 ppi rounds up to 213. The 288 × 64 strip turns
        // clockwise, but still uses exactly the original aspect on paper.
        #expect(raster.width == 47 && raster.height == 213)
        #expect(rect.width == 4 && rect.height == 18)
        #expect(printer.finished && printer.pages.count == 1)
    }

    @Test func interruptedPrintCancelsWithoutSubmitting() async throws {
        let s = try Session()
        defer { s.cleanup() }
        _ = try await start(s)
        let printer = SequencePrinter(), store = s.bridge.store
        s.platform.startPrinting = { _ in printer }
        let task = try #require(store.printSequence(margin: 5))
        store.cancelPhotoPrint()
        await task.value
        #expect(printer.cancelled && !printer.finished && printer.pages.isEmpty)
        #expect(store.photoPrint?.printed == nil && store.photoPrint?.sequence != nil)
    }

    #if DEBUG || JNL_STORE_DIAGNOSTICS
    @Test(arguments: [false, true]) func interruptedPublicationLeavesNoPartialImage(cancel: Bool) async throws {
        let s = try Session()
        defer { s.cleanup() }
        _ = try await start(s)
        let store = s.bridge.store
        var staged: URL?
        store.beforeExportCommit = { [weak store] file in
            staged = file
            if cancel, let id = store?.activeExportJob?.id { store?.cancelExportJob(id) }
            else { throw CocoaError(.fileWriteUnknown) }
        }
        store.exportSequence()
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        let file = try #require(staged)
        #expect(job.status == (cancel ? .cancelled : .failed))
        #expect(!FileManager.default.fileExists(atPath: job.destinationURL.path))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.sequenceExportProgress == nil)
    }
    #endif
}
