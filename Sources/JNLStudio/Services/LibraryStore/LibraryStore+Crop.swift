import Foundation
import JNLCore

// MARK: - Crop

package extension LibraryStore {
    var canEditCrop: Bool {
        guard let asset = selectedAsset else { return false }
        return asset.isConverted
            && selectedSection != .trash
            && !isSourceMissing(asset)
            && previewImage != nil
            && !isShowingOriginal
    }

    /// Width / height of the picture the crop applies to: the corrected
    /// aperture, as rendered while editing the crop.
    var cropFrameAspect: Double {
        if renderedPreviewGeometry.isCropFrame, let size = previewImage?.size, size.height > 0 {
            return Double(size.width / size.height)
        }
        guard let frame = cropFramePixelSize, frame.height > 0 else { return 1.5 }
        return Double(frame.width / frame.height)
    }

    /// Pixel size of that picture at full resolution, when known: the
    /// aperture of the oriented scan, then the straighten/keystone crop
    /// computed for the aperture's own aspect, as the export renders it.
    var cropFramePixelSize: CGSize? {
        let width = metadata.orientedPixelWidth > 0 ? metadata.orientedPixelWidth : metadata.pixelWidth
        let height = metadata.orientedPixelHeight > 0 ? metadata.orientedPixelHeight : metadata.pixelHeight
        guard width > 0, height > 0 else { return nil }
        let aperture = (selectedAsset?.isConverted == true ? effectiveFilmAperture : nil)
            ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        let turns = ((selectedAsset?.adjustments.rotationQuarterTurns ?? 0) % 4 + 4) % 4
        // `metadata` is already oriented; the aperture is in source axes.
        let frameWidth = Double(width) * (turns % 2 == 0 ? aperture.width : aperture.height)
        let frameHeight = Double(height) * (turns % 2 == 0 ? aperture.height : aperture.width)
        guard frameWidth > 0, frameHeight > 0 else { return nil }
        let scale = selectedAsset?.adjustments.geometryCorrection(aspect: frameWidth / frameHeight).cropScale ?? 1
        return CGSize(
            width: (frameWidth * scale).rounded(.down),
            height: (frameHeight * scale).rounded(.down)
        )
    }

    var selectedCropIsEffective: Bool {
        selectedAsset?.adjustments.crop?.isEffective(frameAspect: cropFrameAspect) == true
    }

    func beginCropEditing() {
        guard canEditCrop, !refuseDuringBatch("裁剪") else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isEditingFilmAperture = false
        selectedLocalAdjustmentID = nil
        spatialEditingMode = .crop
        statusMessage = "拖动四角或四边调整，拖动框内移动；⏎ 完成，X 切换横竖"
    }

    func toggleCropEditing() {
        if spatialEditingMode == .crop {
            finishSpatialEditing()
        } else {
            beginCropEditing()
        }
    }

    /// Chooses an aspect-ratio preset and shows the crop for editing.
    func setCropAspect(_ preset: CropAspectPreset) {
        guard canEditCrop else { return }
        let frameAspect = cropFrameAspect
        let updated: FrameCrop
        if let current = selectedAsset?.adjustments.crop {
            // From a free crop, keep the box's own landscape/portrait shape.
            let shape = current.aspect == .free
                ? CropOrientation.matching(aspect: current.rect.width * frameAspect / max(0.000_001, current.rect.height))
                : current.orientation
            updated = current.changing(aspect: preset, orientation: shape, frameAspect: frameAspect)
        } else {
            updated = FrameCrop.maximal(
                aspect: preset,
                orientation: .matching(aspect: frameAspect),
                frameAspect: frameAspect
            )
        }
        applyCrop(updated, actionName: "裁剪比例")
        if spatialEditingMode != .crop { beginCropEditing() }
    }

    func toggleCropOrientation() {
        guard canEditCrop, let crop = selectedAsset?.adjustments.crop,
              crop.aspect != .free, crop.aspect != .square else { return }
        applyCrop(
            crop.changing(orientation: crop.orientation.toggled, frameAspect: cropFrameAspect),
            actionName: "切换裁剪方向"
        )
    }

    /// Live update while dragging the crop on the preview.
    func setCrop(_ crop: FrameCrop) {
        guard spatialEditingMode == .crop, let selectedAssetID else { return }
        applyCrop(crop, actionName: "裁剪", coalescing: "crop|\(selectedAssetID)")
    }

    func resetCrop() {
        guard selectedAsset?.adjustments.crop != nil else { return }
        applyCrop(nil, actionName: "清除裁剪")
        statusMessage = "已清除裁剪"
    }

    private func applyCrop(_ crop: FrameCrop?, actionName: String, coalescing: String? = nil) {
        guard selectedAssetID != nil, selectedAsset?.adjustments.crop != crop else { return }
        guard registerUndo(actionName, coalescing: coalescing) else { return }
        mutateSelectedAsset { asset in
            asset.adjustments.crop = crop
            asset.isEdited = true
        }
        // The crop-editing preview shows the whole picture; only the
        // overlay moves until editing ends.
        if spatialEditingMode == .crop {
            saveLibrary()
        } else {
            schedulePreviewRender()
        }
    }
}
