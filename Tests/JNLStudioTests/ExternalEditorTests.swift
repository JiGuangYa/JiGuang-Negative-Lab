import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct ExternalEditorTests {
    private let editor = URL(fileURLWithPath: "/Applications/Photo Editor.app")

    /// The exports have a folder of their own below the temporary one, so the
    /// retouched files stay in there as well.
    private func library(_ names: [String] = ["A.png", "B.png", "C.png"],
                         prepare: (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(names, prepare: prepare)
        library.platform.sourceProbe = SourceProbe(exists: { $0.pathExtension == "app" || FileManager.default.fileExists(atPath: $0.path) })
        library.platform.urls = [editor]
        library.store.retouchInterval = .milliseconds(20)
        return library
    }

    private func wait(_ library: DarkroomLibrary, opened count: Int = 1) async throws {
        let store = library.store
        for _ in 0..<800 where store.shareTask != nil || library.platform.openedFiles.count < count { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.shareTask == nil && library.platform.openedFiles.count == count, "\(store.statusNotice.text) \(store.alert?.text ?? "")")
        try #require(library.platform.openedFiles.count == count)
        await store.awaitPreview()
    }

    private func files(_ library: DarkroomLibrary) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: library.store.retouchFolder!.path)) ?? []).sorted()
    }

    @Test func aFinishedTIFFJoinsTheRollAndOpens() async throws {
        let library = try await library { assets in
            assets[0].rating = 4
            assets[0].colorLabel = 2
            assets[0].isFavorite = true
            assets[0].record = FrameRecord()
            assets[0].record?.number = "12A"
            assets[0].capturedAt = Date(timeIntervalSinceReferenceDate: 1000)
        }
        defer { library.close() }
        let store = library.store, source = library.asset
        #expect(store.title(for: .externalEdit) == "用其他软件修图…")
        #expect(store.perform(.externalEdit))
        try await wait(library)
        // The choice is remembered and names the command.
        #expect(store.title(for: .externalEdit) == "用 Photo Editor 修图" && library.platform.defaults.string(forKey: LibraryStore.externalEditorDefaultsKey) == editor.path)
        let recipe = try #require(await library.engine.recipes.last)
        #expect(recipe.format == .tiff && recipe.bitDepth == .sixteen && recipe.colorSpace == .adobeRGB1998
            && recipe.maxLongEdge == nil && recipe.printSize == nil && recipe.frame == nil && recipe.sharpening == nil)

        #expect(store.rolls[0].assets.map(\.filename) == ["A.png", "A.tif", "B.png", "C.png"])
        let photo = library.asset
        #expect(photo.retouchedFrom == source.id && photo.isSlide == true && !photo.isConverted && photo.isDeveloped)
        #expect(photo.adjustments == .neutral && photo.filmAnalysis == nil && photo.otherDevelopment == nil)
        #expect(photo.rating == 4 && photo.colorLabel == 2 && photo.isFavorite && photo.record == source.record && photo.capturedAt == source.capturedAt)
        #expect(library.platform.openedFiles[0].files == [photo.url] && library.platform.openedFiles[0].application == editor)
        #expect(photo.url.deletingLastPathComponent() == store.retouchFolder && files(library) == ["A.tif"])
        #expect(store.statusNotice.text == "已在 Photo Editor 中打开 1 张，存储后这里会自动更新")
        // Nothing is left behind where the file was made.
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: library.platform.sharedFilesFolder.path)) ?? []).isEmpty)

        // The same file opens again, no second one is made.
        #expect(store.perform(.externalEdit))
        try await wait(library, opened: 2)
        #expect(await library.engine.recipes.count == 1 && library.platform.openedFiles[1].files == [photo.url])

        // The source gets a new one, with a name of its own.
        await store.selectAsset(source.id)
        store.editExternally()
        try await wait(library, opened: 3)
        #expect(store.rolls[0].assets.map(\.filename) == ["A.png", "A.tif", "A-2.tif", "B.png", "C.png"])
        let saved = try library.saved()
        #expect(saved.filter(\.isRetouched).count == 2 && saved[0].retouchedFrom == nil)
    }

    @Test func theFinishedPositiveIsNeverInverted() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.editExternally()
        try await wait(library)
        let id = library.asset.id
        func isPositive() -> Bool {
            let photo = store.asset(withID: id)!
            return photo.isSlide == true && !photo.isConverted && photo.otherDevelopment == nil && photo.filmAnalysis == nil
        }
        #expect(!store.canPerform(.treatAsNegative) && !store.canPerform(.treatAsNegative, source: .photo(id)) && !store.canPerform(.convert))
        store.treatSelection(as: .negative)
        store.treat([id], as: .negative)
        store.treat([id], as: .blackAndWhite)
        #expect(!store.canPerform(.treatAsBlackAndWhite))
        #expect(isPositive())
        // Its roll changes between the two kinds of film.
        let roll = store.rolls[0].id
        store.treatRoll(roll, as: .slide)
        store.treatRoll(roll, as: .negative)
        #expect(isPositive() && store.asset(withID: store.filteredAssets[0].id)?.isSlide == nil)
        await store.convertRoll(roll)
        #expect(isPositive())
        await store.selectAsset(id)
        store.createVirtualCopies()
        #expect(library.asset.isRetouched && library.asset.isSlide == true)
        store.treatSelection(as: .negative)
        #expect(library.asset.isSlide == true)
        // The light of the copying table has been evened out in the file.
        var profile = store.rolls[0]
        profile.flatFieldProfile = try await library.engine.makeFlatFieldProfile(from: library.root.appendingPathComponent("B.png"))
        store.rolls[0] = profile
        #expect(store.flatFieldProfile(for: store.asset(withID: id)!) == nil && store.thumbnailFlatFieldRevision(for: store.asset(withID: id)!) == nil)
        #expect(store.flatFieldProfile(for: store.filteredAssets[0]) != nil)
    }

    @Test func undoTakesThePhotosBackAndKeepsTheFiles() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.selectAllVisible()
        store.editExternally()
        try await wait(library)
        #expect(library.platform.openedFiles[0].files.map(\.lastPathComponent) == ["A.tif", "B.tif", "C.tif"])
        #expect(store.rolls[0].assets.map(\.filename) == ["A.png", "A.tif", "B.png", "B.tif", "C.png", "C.tif"])
        #expect(store.selectedAssetIDs.count == 3 && store.selectedAssets.allSatisfy(\.isRetouched))
        library.undo()
        #expect(store.rolls[0].assets.map(\.filename) == ["A.png", "B.png", "C.png"] && files(library) == ["A.tif", "B.tif", "C.tif"])
        #expect(store.statusNotice.text.hasSuffix("，文件仍在“JNL 修图”中"))
        #expect(!library.history.canUndo && library.history.canRedo)
        store.perform(.redo)
        #expect(store.filteredAssets.count == 6)
    }

    @Test func savingInTheEditorRefreshesThePhoto() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        store.editExternally()
        try await wait(library)
        let photo = library.asset, before = await library.engine.previews.count
        store.recordExport(ExportJob(asset: photo, destinationURL: library.root.appendingPathComponent("x.jpg"), recipe: ExportRecipe()))
        #expect(store.exportState(of: store.asset(withID: photo.id)!) == .current)
        // As large as before: a plain TIFF does not grow.
        let size = try Data(contentsOf: photo.url).count
        try Data(repeating: 7, count: size).write(to: photo.url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(5)], ofItemAtPath: photo.url.path)
        for _ in 0..<400 where store.asset(withID: photo.id)?.originalFileInfo == photo.originalFileInfo { try await Task.sleep(for: .milliseconds(5)) }
        // The words come first, the picture after the thumbnails.
        for _ in 0..<800 {
            if await library.engine.previews.count > before { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try await library.settle()
        #expect(store.asset(withID: photo.id)?.originalFileInfo != photo.originalFileInfo)
        #expect(await library.engine.previews.count > before && store.statusNotice.text == "“A.tif”已更新")
        #expect(store.exportState(of: store.asset(withID: photo.id)!) == .changed)
        // Seen once, it is quiet again. Undoing the addition is still one step.
        let info = store.asset(withID: photo.id)?.originalFileInfo
        await store.refreshRetouched()
        #expect(store.asset(withID: photo.id)?.originalFileInfo == info)
        // Half a file is left alone until it is whole.
        try Data().write(to: photo.url)
        await store.refreshRetouched()
        #expect(store.asset(withID: photo.id)?.originalFileInfo == info)
        library.undo()
        #expect(store.asset(withID: photo.id) == nil)
    }

    @Test func nothingIsAddedWhenItFails() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store, first = library.asset
        func isUntouched() -> Bool {
            store.filteredAssets.count == 3 && files(library).isEmpty && library.platform.openedFiles.isEmpty && !library.history.canUndo
        }
        // No program chosen, and then one that has gone.
        library.platform.urls = []
        store.editExternally()
        #expect(store.shareTask == nil && isUntouched())
        store.externalEditor = library.root.appendingPathComponent("Gone.exe")
        store.editExternally()
        #expect(store.shareTask == nil && isUntouched())
        library.platform.urls = [editor]

        // One of three cannot be read.
        store.selectAllVisible()
        store.settleSources(of: store.filteredAssets)
        try FileManager.default.removeItem(at: store.filteredAssets[2].url)
        store.editExternally()
        for _ in 0..<800 where store.shareTask != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(isUntouched() && store.statusNotice.text.hasPrefix("没能准备好照片"))

        // Offline and undeveloped photos are named, not made.
        store.refreshSourceAvailability()
        await store.selectAsset(store.filteredAssets[2].id)
        store.editExternally()
        #expect(store.shareTask == nil && store.statusNotice.text.hasPrefix("原片已离线") && isUntouched())
        store.mutateAsset(first.id) { $0.isConverted = false }
        await store.selectAsset(first.id)
        store.editExternally()
        #expect(store.shareTask == nil && store.statusNotice.text.hasPrefix("还没有显影") && isUntouched())
        store.mutateAsset(first.id) { $0.isConverted = true }

        // Cancelled half way.
        let gate = RenderPause()
        defer { gate.resume() }
        TestEngine.$beforeExport.withValue({ await gate.pause() }) { store.editExternally() }
        let preparing = try #require(store.shareTask)
        for _ in 0..<800 where !gate.isWaiting { try await Task.sleep(for: .milliseconds(5)) }
        try #require(gate.isWaiting)
        store.cancelShare()
        gate.resume()
        await preparing.value
        #expect(isUntouched())

        // The program does not start: the photo is there, and it is said.
        library.platform.refusesToOpen = "拒绝访问"
        store.editExternally()
        for _ in 0..<800 where store.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.alert?.text == "没能打开修图软件：拒绝访问" && store.filteredAssets.count == 4)
    }

    @Test func manyPhotosAreAskedAboutOnce() async throws {
        let library = try await library((1...11).map { "F\($0).png" })
        defer { library.close() }
        let store = library.store
        store.externalEditor = editor
        store.selectAllVisible()
        store.editExternally()
        #expect(library.platform.prompts.last.map { if case .retouchMany = $0 { true } else { false } } == true)
        #expect(store.shareTask == nil && store.filteredAssets.count == 11)
        library.platform.answers = [""]
        store.editExternally()
        try await wait(library)
        #expect(store.filteredAssets.count == 22 && library.platform.openedFiles[0].files.count == 11)
    }

    @Test func librariesWithoutSuchFilesStayAsTheyWere() throws {
        let data = try JSONEncoder().encode(FilmAsset(url: URL(fileURLWithPath: "/tmp/a.tif")))
        #expect(!String(decoding: data, as: UTF8.self).contains("retouched"))
        #expect(try JSONDecoder().decode(FilmAsset.self, from: data).isRetouched == false)
    }
}
