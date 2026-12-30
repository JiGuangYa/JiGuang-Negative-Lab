import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct FrameSequenceStoreTests {
    @Test func onlyAnEntireDevelopedSelectionCanEnter() async throws {
        let library = try await DarkroomLibrary((1...7).map { "\($0).png" })
        defer { library.close() }
        let store = library.store
        await store.selectSection(.allPhotos)
        await store.awaitPreview()
        #expect(store.selectedAssetCount == 1)
        #expect(!store.perform(.composeFrames))
        store.selectAllVisible()
        #expect(store.selectedAssetCount == 7)
        #expect(store.beginFrameSequence() == nil)
        #expect(store.sequenceBlock?.parts.first?.key == "sequence.count")
        let first = store.filteredAssets[0].id, last = store.filteredAssets[1].id
        await store.selectAsset(first)
        await store.selectAsset(last, mode: .range)
        store.mutateAsset(first) { $0.isConverted = false }
        #expect(store.beginFrameSequence() == nil)
        store.beginPhotoPrint()
        #expect(store.photoPrint?.assetIDs == [last])
        #expect(store.beginFrameSequence() == nil && store.photoPrint?.sequence == nil)
        store.endPhotoPrint()
        store.mutateAsset(first) { $0.markDeveloped() }
        try FileManager.default.removeItem(at: store.filteredAssets[0].url)
        await store.beginFrameSequence()?.value
        #expect(store.photoPrint?.sequence?.problem != nil || store.sequenceBlock != nil)
        #expect(store.sequencePictures.isEmpty && store.exportJobs.isEmpty)
    }

    @Test func lastHeaderCanRefuseBeforeTheFirstDecode() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        await store.selectSection(.allPhotos)
        store.selectAllVisible()
        await store.awaitPreview()
        await library.engine.record(ImageMetadata(pixelWidth: 50000, pixelHeight: 32000), for: store.selectedAssets.last!.url)
        await TestEngine.$beforeThumbnail.withValue({ _ in Issue.record("Decoded before all headers passed") }) {
            await store.beginFrameSequence()?.value
        }
        #expect(store.photoPrint?.sequence?.problem?.parts.first?.key == "sequence.large")
        #expect(store.sequencePictures.isEmpty)
        store.endPhotoPrint()
    }

    @Test func repeatedMovesUndoBoundedPreviewAndCancellationLeaveNoLibraryEdits() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        await store.selectSection(.allPhotos)
        store.selectAllVisible()
        await store.awaitPreview()
        let order = store.selectedAssets.map(\.id)
        let original = store.selectedAssets.map(\.adjustments)
        let before = store.editPosition
        let gate = RenderPause()
        let task = TestEngine.$beforeMetadata.withValue({ _ in await gate.pause() }) { store.beginFrameSequence() }
        let deadline = ContinuousClock.now + .seconds(10)
        while !gate.isWaiting && ContinuousClock.now < deadline { await Task.yield() }
        #expect(gate.isWaiting && store.photoPrint?.sequence?.preparing == true)
        store.endPhotoPrint()
        gate.resume()
        await task?.value
        #expect(store.photoPrint == nil && store.sequencePictures.isEmpty && gate.wasCancelled)
        for photo in store.selectedAssets {
            await library.engine.record(ImageMetadata(pixelWidth: 3200, pixelHeight: 2400), for: photo.url)
            store.mutateAsset(photo.id) { $0.originalFileInfo = nil }
        }
        await store.beginFrameSequence()?.value
        for _ in 0..<3 { store.moveSequenceFrame(order[0], earlier: false) }
        #expect(store.photoPrint?.sequence?.order == [order[1], order[2], order[0]])
        store.undoSequenceChange()
        #expect(store.photoPrint?.sequence?.order == [order[1], order[0], order[2]])
        let drag = UUID()
        for gap in 3...10 { store.changeSequence(.init(gap: gap), group: drag) }
        store.undoSequenceChange()
        #expect(store.photoPrint?.sequence?.settings == FrameSequenceSettings())
        store.changeSequence(.init(vertical: true, gap: 0, background: .charcoal))
        let draft = try #require(store.photoPrint?.sequence)
        let image = try await store.sequencePreview(token: draft.token, revision: draft.revision, maxDimension: 65536)
        #expect(image.width < image.height && image.height == FrameSequenceSettings.previewEdge)
        store.changeSequence(.init(gap: 3))
        await #expect(throws: CancellationError.self) {
            _ = try await store.sequencePreview(token: draft.token, revision: draft.revision, maxDimension: 100)
        }
        store.endPhotoPrint()
        #expect(store.sequencePictures.isEmpty && store.editPosition == before)
        #expect(store.selectedAssets.map(\.id) == order && store.selectedAssets.map(\.adjustments) == original)
        #expect(store.selectedAssets.allSatisfy { $0.lastExport == nil })
    }
}
