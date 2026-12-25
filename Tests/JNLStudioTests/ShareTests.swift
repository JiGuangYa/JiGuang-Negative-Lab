import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct ShareTests {
    /// Developed photos that are real JPEG files with a camera and a place in
    /// them, which is what the test engine "exports".
    private func library(_ count: Int = 3) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary((0..<count).map { "Frame \($0).jpg" })
        let store = library.store
        for asset in store.filteredAssets {
            try Self.jpeg.write(to: asset.url)
            store.mutateAsset(asset.id) { $0.markDeveloped() }
        }
        return library
    }

    static let picture: [UInt8] = [0xff, 0xda, 0, 2, 7, 0xff, 0xe1, 9, 0xff, 0xd9]
    static let kept: [UInt8] = [0xff, 0xd8, 0xff, 0xe0, 0, 4, 1, 1, 0xff, 0xe2, 0, 3, 5, 0xff, 0xdb, 0, 3, 6]
    static let jpeg: Data = {
        // One step at a time: a single sum is too much for the type checker.
        var file = Data(kept[0..<8])
        file.append(contentsOf: [0xff, 0xe1, 0, 6] as [UInt8])
        file.append(contentsOf: "GPS!".utf8)
        file.append(contentsOf: kept[8..<13])
        file.append(contentsOf: [0xff, 0xed, 0, 3, 1, 0xff, 0xfe, 0, 3, 1] as [UInt8])
        file.append(contentsOf: kept[13...])
        file.append(contentsOf: picture)
        return file
    }()

    private func wait(_ store: LibraryStore) async throws {
        for _ in 0..<800 where store.shareTask != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.shareTask == nil && store.sharePreparation == nil)
    }

    @Test func onlyThePictureStaysInTheFile() {
        #expect(SharedPhotoFile.withoutMetadata(Self.jpeg) == Data(Self.kept + Self.picture))
        for broken in [Data(), Data([0xff, 0xd8]), Data([0xff, 0xd8, 0xff, 0xe1, 0xff, 0xff, 0, 0]), Data([1, 2, 3, 4, 5, 6])] {
            #expect(SharedPhotoFile.withoutMetadata(broken) == nil)
        }
    }

    @Test func copiesTheFinishedPhotosAsFilesWithoutMetadata() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, platform = library.platform
        #expect(store.perform(.copyPhotos))
        try await wait(store)
        let file = try #require(platform.copied.last?.first)
        #expect(platform.copied.count == 1 && platform.copied[0].count == 1)
        #expect(file.lastPathComponent == "Frame 0.jpg" && file.path.hasPrefix(platform.sharedFilesFolder.path))
        #expect(try Data(contentsOf: file) == Data(Self.kept + Self.picture))
        #expect(store.statusNotice.text == "已拷贝 1 张 · 2048 px")
        let recipe = try #require(await library.engine.recipes.last)
        #expect(recipe.format == .jpeg && recipe.colorSpace == .sRGB && recipe.maxLongEdge == 2048 && recipe.sharpening == nil && recipe.frame == nil)

        // The same photo needs no second rendering, an edited one does.
        store.copyPhotos()
        try await wait(store)
        #expect(await library.engine.recipes.count == 1 && platform.copied.last == [file])
        store.mutateAsset(store.filteredAssets[0].id) { $0.adjustments.exposure = 1 }
        store.copyPhotos()
        try await wait(store)
        #expect(await library.engine.recipes.count == 2 && platform.copied.last != [file])

        store.selectAllVisible()
        #expect(store.perform(.copyPhotos, source: .photo(store.filteredAssets[1].id)))
        try await wait(store)
        #expect(platform.copied.last?.map(\.lastPathComponent) == ["Frame 0.jpg", "Frame 1.jpg", "Frame 2.jpg"])
        // The adjustments kept their own clipboard, and no export was recorded.
        #expect(store.adjustmentClipboard == nil && store.filteredAssets.allSatisfy { $0.lastExport == nil })
        #expect(!library.history.canUndo)
    }

    @Test func namesWhatWasLeftOutAndKeepsToTheLimit() async throws {
        let library = try await library(21)
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        store.copyPhotos()
        #expect(store.shareTask == nil && store.statusNotice.text.contains("20"))
        store.selectAssetWithoutWaiting(store.filteredAssets[0].id)
        store.mutateAsset(store.filteredAssets[0].id) { $0.isConverted = false }
        store.copyPhotos()
        #expect(store.shareTask == nil && store.statusNotice.text == "还没有显影：Frame 0.jpg")
        store.selectAssetWithoutWaiting(store.filteredAssets[1].id, mode: .toggle)
        store.copyPhotos()
        try await wait(store)
        #expect(library.platform.copied.last?.count == 1 && store.statusNotice.text.contains("跳过未显影的 Frame 0.jpg"))
    }

    @Test func aNewerCopyWinsAndForeignClipboardContentStays() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, platform = library.platform, ids = store.filteredAssets.map(\.id)
        await library.engine.holdExports(true)
        store.sharePreparationDelay = .milliseconds(10)
        store.copyPhotos()
        for _ in 0..<400 where store.sharePreparation == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.sharePreparation == SharePreparation(completed: 0, total: 1) && store.canPerform(.cancelShare))
        store.selectAssetWithoutWaiting(ids[1])
        store.copyPhotos()
        await library.engine.holdExports(false)
        try await wait(store)
        #expect(platform.copied.map { $0.map(\.lastPathComponent) } == [["Frame 1.jpg"]])

        // Another program wrote meanwhile.
        store.selectAssetWithoutWaiting(ids[2])
        await library.engine.holdExports(true)
        store.copyPhotos()
        platform.clipboardRevision += 1
        await library.engine.holdExports(false)
        try await wait(store)
        #expect(platform.copied.count == 1 && store.statusNotice.text.contains("已有新内容"))

        // Cancelled by hand: nothing is written and nothing left behind.
        await library.engine.holdExports(true)
        store.selectAssetWithoutWaiting(ids[0])
        store.copyPhotos()
        #expect(store.perform(.cancelShare))
        await library.engine.holdExports(false)
        try await wait(store)
        #expect(platform.copied.count == 1 && store.statusNotice.text == "已取消准备" && !store.canPerform(.cancelShare))

        platform.refusesPhotos = true
        store.copyPhotos()
        try await wait(store)
        #expect(store.statusNotice.text.hasPrefix("没能写入剪贴板"))
    }

    @Test func onlyFilesOlderThanADayAreRemoved() async throws {
        let library = try await library(1)
        defer { library.close() }
        let folder = library.platform.sharedFilesFolder, files = FileManager.default
        let new = folder.appendingPathComponent(UUID().uuidString), old = folder.appendingPathComponent(UUID().uuidString)
        let foreign = folder.appendingPathComponent("Mine")
        for item in [new, old, foreign] { try files.createDirectory(at: item, withIntermediateDirectories: true) }
        for item in [old, foreign] {
            try files.setAttributes([.modificationDate: Date.now.addingTimeInterval(-90_000)], ofItemAtPath: item.path)
        }
        library.store.removeOldSharedFiles()
        for _ in 0..<800 where files.fileExists(atPath: old.path) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!files.fileExists(atPath: old.path) && files.fileExists(atPath: new.path) && files.fileExists(atPath: foreign.path))
    }
}
