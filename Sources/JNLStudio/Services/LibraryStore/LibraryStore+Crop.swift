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
        statusNotice = StudioMessage("studio.crop", "拖动四角或四边调整，拖动框内移动；⏎ 完成，X 切换横竖")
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
        statusNotice = StudioMessage("studio.clearedCrop", "已清除裁剪")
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

package struct CropDrag {
    let crop: FrameCrop
    let handle: CropHandle?
    let inside: Bool
}

package extension LibraryStore {
    /// The crop as it will render: fitted to this picture's exact aspect.
    var currentCrop: FrameCrop {
        let frameAspect = cropFrameAspect
        var crop = selectedAsset?.adjustments.crop
            ?? FrameCrop(aspect: .free, orientation: .matching(aspect: frameAspect))
        crop.rect = crop.resolvedRect(frameAspect: frameAspect)
        return crop
    }

    func cropSizeLabel(for crop: FrameCrop) -> String {
        guard let frame = cropFramePixelSize else { return crop.aspect.title }
        let rect = crop.resolvedRect(frameAspect: cropFrameAspect)
        let width = Int((Double(frame.width) * rect.width).rounded())
        let height = Int((Double(frame.height) * rect.height).rounded())
        return "\(crop.aspect.title) · \(width) × \(height)"
    }

    func cropHandle(at point: CGPoint, rect: CGRect) -> CropHandle? {
        let reach: CGFloat = 16
        var best: (handle: CropHandle, distance: CGFloat)?
        for handle in CropHandle.allCases {
            let unit = handle.unitPosition
            let position = CGPoint(x: rect.studioMinX + rect.size.width * CGFloat(unit.x), y: rect.studioMinY + rect.size.height * CGFloat(unit.y))
            // Foundation-only builds have no CGFloat overload of hypot, so the
            // Double result is converted back explicitly for every toolchain.
            let distance = CGFloat(hypot(Double(point.x - position.x), Double(point.y - position.y)))
            // Corners win ties so small crops stay resizable.
            let adjusted = handle.isCorner ? distance - 4 : distance
            if adjusted <= reach, adjusted < (best?.distance ?? .infinity) {
                best = (handle, CGFloat(adjusted))
            }
        }
        if let best { return best.handle }
        let edgeReach: CGFloat = 8
        if point.y >= rect.studioMinY, point.y <= rect.studioMaxY {
            if abs(point.x - rect.studioMinX) <= edgeReach { return .left }
            if abs(point.x - rect.studioMaxX) <= edgeReach { return .right }
        }
        if point.x >= rect.studioMinX, point.x <= rect.studioMaxX {
            if abs(point.y - rect.studioMinY) <= edgeReach { return .top }
            if abs(point.y - rect.studioMaxY) <= edgeReach { return .bottom }
        }
        return nil
    }

    func cropDrag(at point: CGPoint, rect: CGRect) -> CropDrag {
        let inside = point.x >= rect.studioMinX && point.x < rect.studioMaxX
            && point.y >= rect.studioMinY && point.y < rect.studioMaxY
        return CropDrag(crop: currentCrop, handle: cropHandle(at: point, rect: rect), inside: inside)
    }

    func dragCrop(_ origin: CropDrag, translation: CGSize, canvas: CGSize) {
        let start = origin.crop
        let width = max(canvas.width, 1)
        let height = max(canvas.height, 1)
        if let handle = origin.handle {
            let unit = handle.unitPosition
            let origin = start.rect
            let point = NormalizedPoint(
                x: origin.x + origin.width * unit.x + Double(translation.width / width),
                y: origin.y + origin.height * unit.y + Double(translation.height / height)
            )
            setCrop(start.resizing(from: origin, handle: handle, to: point, frameAspect: cropFrameAspect))
        } else if origin.inside {
            setCrop(start.moved(
                dx: Double(translation.width / width),
                dy: Double(translation.height / height)
            ))
        }
    }
}
