import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
@Suite(.serialized)
struct MeasuredFilmEdgePersistenceTests {
    private func scan(_ asset: FilmAsset) throws -> FilmEdgeSourceSnapshot {
        let w = 1024, h = 860
        var pixels = [SIMD4<Float>](repeating: SIMD4(0.76, 0.4, 0.2, 1), count: w * h)
        for y in 40..<820 { for x in 32..<992 {
            pixels[y * w + x] = SIMD4(0.2 + Float(x) / 4000, 0.09, 0.07, 1)
        } }
        return try pixels.withUnsafeBytes {
            try FilmEdgeDetector.measureSource(buffer: $0.bindMemory(to: Float.self), width: w, height: h,
                aperture: .init(x: 0.03, y: 0.048, width: 0.94, height: 0.904), assetID: asset.id,
                fingerprint: asset.filmEdgeFingerprint, isSlide: false, format: .unperforated120).snapshot
        }
    }

    @Test func replacingUndoingAndReopeningWithTheSourceOffline() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) {
            $0[0].adjustments.setFilmEdgeChoice(.roll)
            $0[2].adjustments.setFilmEdgeChoice(.none)
            $0[1].filmAnalysis = .fallback
            $0[1].filmAnalysis?.manualAperture = .init(x: 0.03, y: 0.048, width: 0.94, height: 0.904)
        }
        defer { library.close() }
        let store = library.store, owner = library.photo(1)
        let old = testFilmEdge(of: library.photo(2).id), edge = try scan(owner)
        try #require(store.setFilmEdgeSource(old, ofRoll: store.rolls[0].id))
        await library.engine.record(edge: edge, forFile: "B.png")
        store.measureFilmEdgeSource(owner.id, format: .unperforated120)
        await store.filmEdgeMeasurementTask?.value
        #expect(store.filmEdgeMeasurement.phase == .ready && store.filmEdgeSourceAvailable)
        #expect(store.filmEdge(around: library.photo(0)) == edge)
        #expect(store.filmEdge(around: library.photo(2)) == nil)
        store.perform(.undo)
        #expect(store.filmEdge(around: library.photo(0)) == old)
        store.perform(.redo)
        #expect(store.filmEdge(around: library.photo(0)) == edge)
        try #require(store.flushPendingSave())
        try FileManager.default.removeItem(at: owner.url)
        let again = try await DarkroomLibrary(root: library.root)
        defer { again.close() }
        #expect(!again.store.filmEdgeSourceAvailable)
        let offline = try #require(again.store.filmEdge(around: again.photo(0)))
        #expect(offline == edge && offline.identity == edge.identity)
        let stage = try #require(again.store.stageFilmEdge)
        #expect(stage.holes.isEmpty && stage.canvas.width > stage.picture.width)
    }

    @Test func queueKeepsOneCopyAndDistinguishesOldJobsFromAnExplicitBareExport() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) {
            for i in $0.indices { $0[i].adjustments.setFilmEdgeChoice(.roll) }
        }
        defer { library.close() }
        let store = library.store, roll = store.rolls[0], source = try scan(library.photo(1))
        let folder = library.root.appendingPathComponent("out")
        store.enqueueExports([library.photo(0)], recipe: .standardJPEG, folder: folder)
        let bare = try #require(store.exportJobs.first)
        try #require(store.setFilmEdgeSource(source, ofRoll: roll.id))
        store.enqueueExports(roll.assets, recipe: .standardJPEG, folder: folder)
        let document = ExportQueueDocument(jobs: store.exportJobs)
        let data = try JSONEncoder().encode(document)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["filmEdges"] as? [String: Any])?.count == 1)
        let reloaded = try JSONDecoder().decode(ExportQueueDocument.self, from: data)
        #expect(reloaded.jobs.count == 3)
        #expect(reloaded.jobs.filter { store.filmEdge(for: $0) == source }.count == 2)
        let frozenBare = try #require(reloaded.jobs.first { $0.id == bare.id })
        #expect(frozenBare.filmEdge != nil && store.filmEdge(for: frozenBare) == nil)
        var legacy = frozenBare
        legacy.filmEdge = nil
        let oldBytes = try JSONEncoder().encode(ExportQueueDocument(jobs: [legacy]))
        #expect(!String(decoding: oldBytes, as: UTF8.self).contains("filmEdgeKey"))
        let oldJob = try #require(JSONDecoder().decode(ExportQueueDocument.self, from: oldBytes).jobs.first)
        #expect(oldJob.filmEdge == nil && store.filmEdge(for: oldJob) == source)
        json.removeValue(forKey: "filmEdges")
        let broken = try JSONDecoder().decode(ExportQueueDocument.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(broken.jobs.filter { $0.status == .failed && !$0.canRetry }.count == 2)
        await store.exportQueueTask?.value
        #expect(store.exportJobs.allSatisfy { $0.status == .completed })
        #expect(store.exportJobs.first { $0.id == bare.id }?.failureMessage != nil)
    }
}
