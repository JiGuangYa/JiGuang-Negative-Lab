import Foundation
import JNLCore

package extension FilmAsset {
    /// The film edge of the roll around this photo, if it is to have one and
    /// the roll has one that fits. `picture` is the finished picture in pixels.
    func filmEdgeMount(_ source: FilmEdgeSourceSnapshot?, picture: FilmEdgePixelSize) -> FilmEdgeMount? {
        guard isConverted, adjustments.resolvedFilmEdgeChoice == .roll, let source else { return nil }
        return FilmEdgeMount(source, picture: picture, orientation: .init(
            quarterTurns: adjustments.rotationQuarterTurns ?? 0, horizontallyMirrored: adjustments.isHorizontallyFlipped == true))
    }
}

package extension LibraryStore {
    /// The source is usable only while its asset still belongs to this roll and
    /// its original fingerprint is unchanged. A saved snapshot remains usable
    /// for rendering when this is false, with the warning shown by the UI.
    var filmEdgeSourceAvailable: Bool {
        guard let source = selectedAssetRoll?.filmEdgeSource,
              let sourceAsset = selectedAssetRoll?.assets.first(where: { $0.id == source.assetID })
        else { return false }
        return !isSourceMissing(sourceAsset) && filmEdgeFingerprint(sourceAsset) == source.fingerprint
    }
}

package extension LibraryStore {
    /// Mount geometry for the bare picture currently on the stage. The source
    /// stays in the roll snapshot, so every consumer derives the same opening.
    var filmEdgePreviewMount: FilmEdgeMount? {
        guard let asset = selectedAsset, previewAssetID == asset.id,
              let image = previewImage, let source = selectedAssetRoll?.filmEdgeSource
        else { return nil }
        return asset.filmEdgeMount(source, picture: .init(width: image.width, height: image.height))
    }
}
