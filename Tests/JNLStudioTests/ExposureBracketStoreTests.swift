import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct ExposureBracketStoreTests {
    private nonisolated static func shot(gain: Float) -> @Sendable (Int, Int) -> SIMD3<Float> {
        { x, y in
            let fx = Double(x) / 159, fy = Double(y) / 127
            let detail = 0.06 * (sin(Double(x) * 0.32 + 1.8 * cos(Double(y) / 8))
                + cos(Double(y) * 0.38 + 2.3 * cos(Double(x) / 12)))
                + 0.04 * sin(0.001 * Double(x * y))
            let r = Float((0.25 + 0.55 * fx + 0.1 * fy + detail) * 0.9) * gain
            let g = Float((0.20 + 0.15 * fx + 0.62 * fy + detail * 0.7) * 0.7) * gain
            let b = Float((0.12 + 0.31 * fx + 0.28 * fy + detail * 0.4) * 0.5) * gain
            return SIMD3(r, g, b)
        }
    }

    private func bracketLibrary() async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(["A.dng", "B.dng", "C.dng"]) { assets in
            for i in assets.indices {
                assets[i].isConverted = false
                assets[i].originalFileInfo = nil
            }
        }
        // Make each file unique in size/content so duplicate detection passes.
        for (i, asset) in library.store.rolls[0].assets.enumerated() {
            try Data("bracket-source-\(i)-\(String(repeating: "x", count: i * 4))".utf8).write(to: asset.url)
            await library.engine.record(ImageMetadata(pixelWidth: 160, pixelHeight: 128), for: asset.url)
        }
        await library.engine.record(shot: Self.shot(gain: 0.25), forFile: "A.dng")
        await library.engine.record(shot: Self.shot(gain: 1.0), forFile: "B.dng")
        let ids = library.store.rolls[0].assets.prefix(2).map(\.id)
        library.store.selectedAssetID = ids[0]
        library.store.selectedAssetIDs = Set(ids)
        return library
    }

    private func finish(_ store: LibraryStore) async throws {
        for _ in 0..<2000 where store.shareTask != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(store.shareTask == nil)
        await store.awaitPreview()
    }

    @Test("selection previews identities and keeps the operation reversible")
    func draftAndRefusal() async throws {
        let library = try await DarkroomLibrary(["A.dng", "B.dng", "C.dng"])
        defer { library.close() }
        let store = library.store
        let ids = store.rolls[0].assets.prefix(2).map(\.id)
        store.selectedAssetID = ids[0]
        store.selectedAssetIDs = Set(ids)
        #expect(store.exposureBracketRefusal == nil)
        #expect(store.canPerform(.exposureBracket))
        store.reviewExposureBracket()
        let draft = try #require(store.exposureBracketDraft)
        #expect(draft.ids == ids && draft.names == ["A.dng", "B.dng"])
        store.closeExposureBracket()
        #expect(store.exposureBracketDraft == nil)
        store.selectedAssetIDs = [ids[0]]
        #expect(store.exposureBracketRefusal?.text.contains("两张或三张") == true)
    }

    @Test("replaced original during merge refuses publication")
    func replacedOriginalRefusesPublication() async throws {
        let library = try await bracketLibrary()
        defer { library.close() }
        let store = library.store
        let firstURL = store.rolls[0].assets[0].url
        store.reviewExposureBracket()
        let draft = try #require(store.exposureBracketDraft)
        var mutated = false
        try await TestEngine.$beforeBracketShot.withValue({ asset in
            if asset.url == firstURL, !mutated {
                mutated = true
                try? Data("replaced-original-during-bracket".utf8).write(to: firstURL, options: .atomic)
            }
        }) {
            #expect(store.combineExposureBracket(draft.id))
            try await finish(store)
        }
        #expect(mutated)
        #expect(store.alert != nil)
        #expect(store.rolls[0].assets.allSatisfy { $0.exposureBracketFrom == nil })
        let tifs = try FileManager.default.contentsOfDirectory(atPath: library.root.path).filter { $0.hasSuffix(".tif") }
        #expect(tifs.isEmpty)
    }

    @Test("dangling symlink at target name is skipped via exclusive publish and undo leaves originals intact")
    func exclusivePublishAndUndo() async throws {
        let library = try await bracketLibrary()
        defer { library.close() }
        let store = library.store
        let suffix = L10n.catalogueTitle("bracket.suffix", fallback: "包围曝光")
        let occupied = library.root.appendingPathComponent("A-\(suffix).tif")
        try FileManager.default.createSymbolicLink(atPath: occupied.path, withDestinationPath: "nonexistent-target.tif")
        store.reviewExposureBracket()
        let draft = try #require(store.exposureBracketDraft)
        #expect(store.combineExposureBracket(draft.id))
        try await finish(store)
        #expect(store.alert == nil, "\(store.alert?.text ?? "")")
        let created = try #require(store.rolls[0].assets.first { $0.exposureBracketFrom != nil })
        #expect(created.filename == "A-\(suffix)-2.tif")
        #expect(FileManager.default.fileExists(atPath: created.url.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: occupied.path) == "nonexistent-target.tif")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: library.platform.sharedFilesFolder.path)) ?? []).isEmpty)
        library.undo()
        #expect(store.rolls[0].assets.allSatisfy { $0.exposureBracketFrom == nil })
        #expect(FileManager.default.fileExists(atPath: created.url.path))
    }
}
