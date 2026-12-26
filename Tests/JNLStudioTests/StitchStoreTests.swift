import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct StitchStoreTests {
    /// Film with detail everywhere, seen by a camera that moved by `shift`.
    private nonisolated static func film(_ shift: Int) -> @Sendable (Int, Int) -> SIMD3<Float> {
        { x, y in
            func hash(_ i: Int, _ j: Int) -> Float {
                var h = UInt64(bitPattern: Int64(i &* 73_856_093 ^ j &* 19_349_663)) &* 0x9E37_79B9_7F4A_7C15
                h ^= h >> 29
                return Float(h & 0xffff) / 65535
            }
            func relief(_ size: Int) -> Float {
                let px = x + shift, i = px / size, j = y / size
                let a = Float(px % size) / Float(size), b = Float(y % size) / Float(size)
                let top = hash(i, j) * (1 - a) + hash(i + 1, j) * a
                return top * (1 - b) + (hash(i, j + 1) * (1 - a) + hash(i + 1, j + 1) * a) * b
            }
            let light = 0.1 + 0.4 * relief(9) + 0.3 * relief(31)
            return SIMD3(light, light * 0.6, light * 0.35)
        }
    }

    private func library(_ names: [String] = ["A.dng", "B.dng", "C.dng"], shifts: [Int] = [0, 150],
                         prepare: @escaping (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(names) { assets in
            for index in assets.indices { assets[index].isConverted = false }
            prepare(&assets)
        }
        for (name, shift) in zip(names, shifts) { await library.engine.record(shot: Self.film(shift), forFile: name) }
        return library
    }

    private func select(_ library: DarkroomLibrary, _ count: Int) {
        let ids = library.store.rolls[0].assets.prefix(count).map(\.id)
        library.store.selectedAssetID = ids[0]
        library.store.selectedAssetIDs = Set(ids)
    }

    private func finish(_ store: LibraryStore) async throws {
        for _ in 0..<6000 where store.shareTask != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(store.shareTask == nil)
        await store.awaitPreview()
    }

    /// What joining shots leaves beside them. The library in the same folder is
    /// saved in the background, for a moment as a `.jnl-….part` of its own.
    private func files(_ library: DarkroomLibrary) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: library.root.path)
            .filter { $0.hasSuffix(".tif") || $0.hasPrefix(".jnl") && !$0.hasSuffix(".part") }.sorted()
    }

    @Test func twoShotsBecomeANewOriginal() async throws {
        let library = try await library { assets in
            assets[0].rating = 4
            assets[0].record = FrameRecord()
            assets[0].record?.number = "7"
            assets[0].adjustments.rotationQuarterTurns = 1
        }
        defer { library.close() }
        let store = library.store
        select(library, 2)
        await library.engine.record(ImageMetadata(pixelWidth: 390, pixelHeight: 160), for: library.root.appendingPathComponent("stitch.tif"))
        let parts = store.rolls[0].assets.prefix(2).map(\.id), before = Array(store.rolls[0].assets.prefix(2))
        #expect(store.canPerform(.stitch) && store.canPerform(.stitch, source: .photo(parts[1])))
        #expect(!store.canPerform(.stitch, source: .photo(store.rolls[0].assets[2].id)))
        #expect(store.perform(.stitch))
        try await finish(store)
        #expect(store.alert == nil, "\(store.alert?.text ?? "")")

        #expect(store.rolls[0].assets.map(\.filename) == ["A.dng", "A-拼接.tif", "B.dng", "C.dng"])
        let picture = try #require(store.rolls[0].assets.first(where: { $0.isStitched }))
        #expect(picture.stitchedFrom == parts && store.selectedAssetIDs == [picture.id])
        #expect(picture.rating == 4 && picture.record?.number == "7" && picture.adjustments.rotationQuarterTurns == 1 && !picture.isConverted)
        #expect(picture.url.deletingLastPathComponent().standardizedFileURL == library.root.standardizedFileURL)
        #expect(try files(library) == ["A-拼接.tif"])
        let bytes = try Data(contentsOf: picture.url)
        #expect(bytes.count > 300 * 150 * 6 && bytes.prefix(4) == Data([73, 73, 42, 0]))
        #expect(store.statusNotice.text.hasPrefix("已把 2 张拼成“A-拼接.tif”"))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: library.platform.sharedFilesFolder.path)) ?? []).isEmpty)

        // The shots are as they were, and know where they went.
        for (old, id) in zip(before, parts) {
            var now = try #require(store.asset(withID: id))
            #expect(now.stitchedInto == picture.id && store.isStitchPart(now))
            now.stitchedInto = nil
            #expect(now == old)
        }
        #expect(store.assetDescription(picture, index: 0).contains("拼接而成"))
        #expect(store.assetDescription(store.asset(withID: parts[0])!, index: 0).contains("已拼入另一张照片"))
        // Work on the whole roll leaves them out.
        #expect(store.batchConversionCandidates.map(\.filename) == ["A-拼接.tif", "C.dng"])
        // The library keeps it, and photos without it stay as they were.
        let saved = try library.saved()
        #expect(saved.first(where: { $0.isStitched })?.stitchedFrom == parts)
        let json = try String(decoding: JSONEncoder().encode(saved.last!), as: UTF8.self)
        #expect(!json.contains("stitched"))

        // One step back. The file stays, and says so.
        library.undo()
        #expect(store.rolls[0].assets.map(\.filename) == ["A.dng", "B.dng", "C.dng"] && store.rolls[0].assets.allSatisfy { $0.stitchedInto == nil })
        #expect(try files(library) == ["A-拼接.tif"] && store.statusNotice.text.contains("文件仍在"))
        store.perform(.redo)
        #expect(store.rolls[0].assets.contains(where: { $0.isStitched }))
    }

    /// The flat field goes into the file and is not applied to it again.
    @Test func aPictureInTheTrashGivesItsShotsBack() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        select(library, 2)
        store.stitchSelection()
        try await finish(store)
        let picture = try #require(store.rolls[0].assets.first(where: { $0.isStitched })), part = store.rolls[0].assets[0]
        #expect(picture.isEvenAlready && !part.isEvenAlready && store.flatFieldProfile(for: picture) == nil)
        #expect(store.isStitchPart(part))
        store.perform(.trash)
        #expect(!store.isStitchPart(store.asset(withID: part.id)!))
    }

    @Test func shotsThatDoNotFitLeaveNothingBehind() async throws {
        let library = try await library(shifts: [0, 5000])
        defer { library.close() }
        let store = library.store
        select(library, 2)
        store.stitchSelection()
        try await finish(store)
        #expect(store.alert?.text.contains("足够的重叠") == true && store.alert?.text.contains("B.dng") == true)
        #expect(store.rolls[0].assets.count == 3 && store.undoManager?.canUndo != true)
        #expect(try files(library) == [])
    }

    @Test func cancellingLeavesNothingBehind() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        select(library, 2)
        store.stitchSelection()
        store.perform(.cancelShare)
        try await finish(store)
        #expect(store.alert == nil && store.statusNotice.text == "已取消拼接")
        #expect(store.rolls[0].assets.count == 3)
        #expect(try files(library) == [])
    }

    @Test func refusalsSayWhy() async throws {
        let library = try await library { assets in
            assets[2].sourceCrop = NormalizedRect(x: 0, y: 0, width: 0.5, height: 1)
        }
        defer { library.close() }
        let store = library.store
        select(library, 1)
        #expect(!store.canPerform(.stitch) && store.refusal(of: .stitch)?.text.contains("2 到 9 张") == true)
        select(library, 3)
        #expect(store.refusal(of: .stitch)?.text.contains("分割出的画幅") == true)
        select(library, 2)
        #expect(store.refusal(of: .stitch) == nil)
        store.selectedSection = .trash
        #expect(store.refusal(of: .stitch) != nil && !store.canPerform(.stitch))
    }
}
