import Foundation
import JNLCore

// MARK: - Looking at a preset before it is used

package enum PresetHoverPreview {
    package static let defaultsKey = "JNLPresetHoverPreview"

    package static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }
}

/// Drawn in place of the preview. The photo itself knows nothing about it.
package struct PresetPreview: Sendable {
    package let presetID: UUID
    package let assetID: UUID
    package let image: StudioImage
    /// Stays until the photo has been drawn with the preset, so that the old
    /// picture does not flash up in between.
    package internal(set) var isApplied = false
}

package extension LibraryStore {
    nonisolated static let presetThumbnailDimension: CGFloat = 160
    nonisolated static let presetPreviewDelay = Duration.milliseconds(90)
    nonisolated static let presetPictureMemory = 80

    /// The preset that is looked at on the photo in front.
    var shownPresetPreview: PresetPreview? {
        guard let presetPreview, presetPreview.assetID == selectedAssetID, canPreviewPresets else { return nil }
        return presetPreview
    }

    /// Tools, a comparison and the test strip show something else.
    var canPreviewPresets: Bool {
        canFineTune && testStrip == nil && lightbox == nil && !isComparing && !isShowingOriginal
            && !isSpatialEditing && !isEditingFilmAperture
    }

    /// Nothing is written: no history, no save, no edited mark. Nil gives the
    /// photo back.
    func previewPreset(_ id: UUID?) {
        guard presetPreview?.isApplied != true else { return }
        presetPreviewTask?.cancel()
        presetPreviewTask = nil
        guard let id, let assetID = selectedAssetID, canPreviewPresets, PresetHoverPreview.isOn(in: platform.defaults) else {
            presetPreview = nil
            return
        }
        if presetPreview?.presetID == id, presetPreview?.assetID == assetID { return }
        let edge = PreviewQuality.current(in: platform.defaults).maxDimension
        presetPreviewTask = Task { [weak self] in
            // A pointer on its way through the list starts nothing.
            try? await Task.sleep(for: Self.presetPreviewDelay)
            guard !Task.isCancelled, let image = try? await self?.presetPicture(id, maxDimension: edge),
                  let self, !Task.isCancelled, selectedAssetID == assetID, canPreviewPresets else { return }
            presetPreview = PresetPreview(presetID: id, assetID: assetID, image: image)
        }
    }

    /// The list is closed.
    func endPresetPreview() {
        presetPreviewTask?.cancel()
        presetPreviewTask = nil
        if presetPreview?.isApplied != true { presetPreview = nil }
        presetPictures = []
        let engine = pipeline
        Task { await engine.releaseVariants() }
    }

    func applyPresetFromList(_ id: UUID) {
        presetPreviewTask?.cancel()
        presetPreviewTask = nil
        let shown = shownPresetPreview
        presetPreview = nil
        guard perform(.applyPreset(id)), var shown, shown.presetID == id else { return }
        shown.isApplied = true
        presetPreview = shown
        // A preset that changes nothing draws nothing either.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if self?.presetPreview?.image === shown.image { self?.presetPreview = nil }
        }
    }

    /// The photo in front as the preset would leave it.
    func presetPicture(_ id: UUID, maxDimension: CGFloat) async throws -> StudioImage {
        guard let asset = selectedAsset, !isSourceMissing(asset), let render = comparisonRender(.preset(id), for: asset)
        else { throw CancellationError() }
        if let known = presetPictures.first(where: { $0.edge == maxDimension && $0.key == render.fingerprint }) { return known.image }
        let image = try await variantImage(of: render.asset, maxDimension: maxDimension)
        try Task.checkCancellation()
        guard let current = selectedAsset, comparisonRender(.preset(id), for: current) == render else { throw CancellationError() }
        // Large ones are drawn quickly enough and would only fill the memory.
        guard maxDimension <= Self.presetThumbnailDimension else { return image }
        if presetPictures.count >= Self.presetPictureMemory { presetPictures.removeFirst() }
        presetPictures.append((render.fingerprint, maxDimension, image))
        return image
    }
}
