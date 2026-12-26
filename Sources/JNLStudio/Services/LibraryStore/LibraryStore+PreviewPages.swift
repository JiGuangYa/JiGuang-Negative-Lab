import Foundation
import JNLCore

/// A whole photo as the preview will show it: rendered ahead, or left behind
/// when the selection went on.
struct PreviewPage {
    let render: ComparisonRender
    let image: StudioImage
    let metadata: ImageMetadata
    /// The preview quality it was rendered for.
    let edge: CGFloat
}

/// Going from photo to photo shows the next one at once. At most three
/// neighbours are kept besides the photo in view.
package extension LibraryStore {
    /// Steps that follow each other faster than this are a held arrow key.
    internal static let runStep = Duration.milliseconds(150)

    /// The picture rendered ahead, unless the photo was changed since.
    func previewPage(for asset: FilmAsset) -> StudioImage? { page(for: asset)?.image }

    internal func page(for asset: FilmAsset) -> PreviewPage? {
        guard let page = previewPages[asset.id], page.edge == previewEdge,
              page.render == comparisonRender(nil, for: asset) else { return nil }
        return page
    }

    private var previewEdge: CGFloat { PreviewQuality.current(in: platform.defaults).maxDimension }

    /// What the workspace shows until the selected photo has its own preview.
    var pictureInAdvance: StudioImage? {
        guard let asset = selectedAsset, previewAssetID != asset.id, !isSourceMissing(asset), !isShowingOriginal,
              reportedPreviewFailure == nil else { return nil }
        if let page = previewPage(for: asset) { return page }
        return isRunningThroughPhotos && thumbnailIsCurrent(for: asset) ? thumbnails[asset.id] : nil
    }

    /// The picture in the workspace.
    var stagePicture: StudioImage? { pictureInAdvance ?? previewImage }

    /// Empty until the photo on screen has been measured.
    var shownHistogram: HistogramData { pictureInAdvance == nil ? histogram : .empty }

    /// The size and the tags of the selected photo, as far as they are known
    /// before its preview is there.
    internal func knownMetadata(of asset: FilmAsset) -> ImageMetadata? {
        if asset.id == previewAssetID { return metadata.orientedPixelWidth > 0 ? metadata : nil }
        // Where the frame lies on the film has to be measured first.
        guard !asset.isConverted || asset.filmAnalysis != nil else { return nil }
        if let page = page(for: asset) { return page.metadata }
        guard let info = asset.originalFileInfo, info.width > 0, info.height > 0 else { return nil }
        return ImageMetadata(pixelWidth: info.width, pixelHeight: info.height).oriented(for: asset)
    }

    /// Called before every step with the arrow keys.
    internal func noteStep() {
        let now = ContinuousClock.now
        isRunningThroughPhotos = lastStep.map { $0.duration(to: now) < Self.runStep } ?? false
        lastStep = now
    }

    internal func travelDirection(from old: UUID?) -> Int {
        let photos = lightbox == nil ? filteredAssets.map(\.id) : lightboxPhotos
        guard let from = old.flatMap(photos.firstIndex(of:)), let to = selectedAssetID.flatMap(photos.firstIndex(of:)),
              from != to else { return 1 }
        return to > from ? 1 : -1
    }

    /// The way the photographer is going first, and one step back.
    internal var wantedPages: [UUID] {
        let offsets = [pageDirection, 2 * pageDirection, -pageDirection]
        if let lightbox { return lightbox.isSurvey ? [] : offsets.compactMap(lightboxNeighbour) }
        let photos = filteredAssets
        guard let index = photos.firstIndex(where: { $0.id == selectedAssetID }) else { return [] }
        return offsets.map { index + $0 }.filter(photos.indices.contains).map { photos[$0].id }
    }

    /// Going back shows the picture that was just there.
    internal func keepPageOfPhoto(_ id: UUID?) {
        pageTask?.cancel()
        if let id, let asset = asset(withID: id), previewIsCurrent(for: asset), previewMissingStep == nil,
           !renderedPreviewGeometry.isOriginal, !renderedPreviewGeometry.isCropFrame,
           let previewImage, let render = comparisonRender(nil, for: asset) {
            previewPages[id] = PreviewPage(render: render, image: previewImage, metadata: metadata, edge: previewEdge)
        }
        let wanted = wantedPages
        previewPages = previewPages.filter { wanted.contains($0.key) || $0.key == selectedAssetID }
    }

    /// Nothing else that needs the scan or the processor is going on.
    private var canRenderAhead: Bool {
        guard pagePauses == 0, previewTask == nil, !isRendering, previewShowsSelectedPhoto, reportedPreviewFailure == nil,
              batchTask == nil, exportQueueTask == nil, contactSheetTask == nil, photoPrintTask == nil, webAlbumTask == nil, !isImporting
        else { return false }
        if let lightbox { return !lightbox.isSurvey }
        return comparison == nil && testStrip == nil && !isSpatialEditing && !isEditingFilmAperture && !isShowingOriginal
            && filmStripSplitDraft == nil && selectedSection != .trash
    }

    /// Starts over whenever something changed. The photo in view comes first,
    /// and nothing starts before it has been still for a moment.
    internal func renderPagesAhead() {
        pageTask?.cancel()
        pageTask = nil
        guard canRenderAhead else { return }
        let wanted = wantedPages
        previewPages = previewPages.filter { wanted.contains($0.key) }
        guard !wanted.isEmpty else { return }
        pageTask = Task { [weak self, pageDelay] in
            try? await Task.sleep(for: pageDelay)
            for id in wanted {
                guard !Task.isCancelled, let self, canRenderAhead, !platform.isShortOfMemory else { return }
                guard let asset = asset(withID: id), !isSourceMissing(asset), page(for: asset) == nil,
                      let render = comparisonRender(nil, for: asset) else { continue }
                let edge = previewEdge, photo = render.asset
                // No export is running, so its lane is free. The other two
                // stay with the photo in view.
                async let tags = exportPipeline.metadata(for: photo.url)
                guard let image = try? await exportPipeline.page(
                    for: photo, colorLook: colorLook(for: photo), flatFieldProfile: flatFieldProfile(for: photo),
                    rollDensityReference: renderedRollDensityReference(for: photo), maxDimension: edge
                ) else { continue }
                let metadata = await tags.oriented(for: photo)
                guard !Task.isCancelled, !platform.isShortOfMemory else { return }
                previewPages[id] = PreviewPage(render: render, image: image, metadata: metadata, edge: edge)
                PreviewTrace.record("page ready")
            }
        }
    }

    /// Details of the photo in view come before its neighbours.
    func withPagesPaused<Value>(_ work: () async throws -> Value) async rethrows -> Value {
        pagePauses += 1
        pageTask?.cancel()
        defer { resumePages() }
        return try await work()
    }

    internal func resumePages() {
        pagePauses -= 1
        renderPagesAhead()
    }

    /// The system needs the memory. Rendering ahead goes on with the next photo.
    internal func dropPages() {
        pageTask?.cancel()
        pageTask = nil
        previewPages.removeAll()
    }
}
