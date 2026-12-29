import Foundation
import JNLCore

// MARK: - Crop

package extension LibraryStore {
    var canEditCrop: Bool {
        guard let asset = selectedAsset else { return false }
        return asset.isDeveloped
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

    /// Pixel size of that picture at full resolution, when known.
    var cropFramePixelSize: CGSize? {
        guard var asset = selectedAsset, max(metadata.orientedPixelWidth, metadata.pixelWidth) > 0 else { return nil }
        if asset.isConverted { asset.filmAnalysis = filmAnalysis }
        asset.adjustments.setFilmEdgeChoice(.none)
        asset.adjustments.crop = nil
        return StudioGeometry.detailPixelSize(metadata: metadata, asset: asset)
    }

    var nearCropFormat: CropAspectPreset? {
        guard let size = cropFramePixelSize, size.height > 0 else { return nil }
        return .nearestFilm(to: Double(size.width / size.height))
    }

    var filmRatios: [CropAspectPreset] {
        let film = StudioOptions.cropRatios.filter { $0.gate != nil }
        guard let near = nearCropFormat else { return film }
        return [near] + film.filter { $0 != near }
    }

    var selectedCropIsEffective: Bool {
        selectedAsset?.adjustments.crop?.isEffective(frameAspect: cropFrameAspect) == true
    }

    func beginCropEditing() {
        guard canEditCrop, !refuseHeld(framing: true) else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isEditingFilmAperture = false
        selectedLocalAdjustmentID = nil
        cropBaseline = selectedAsset.map(CropBaseline.init)
        spatialEditingMode = .crop
        statusNotice = StudioMessage("studio.crop", "拖动四角或四边调整，框内移动，框外旋转拉直；⏎ 完成，Esc 放弃，X 切换横竖")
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
            let shape = current.preset == .free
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
        let baseline = spatialEditingMode == .crop ? cropBaseline : selectedAsset.map(CropBaseline.init)
        applyCrop(updated, actionName: "裁剪比例")
        if spatialEditingMode != .crop { beginCropEditing() }
        cropBaseline = baseline
    }

    func toggleCropOrientation() {
        guard canEditCrop, let crop = selectedAsset?.adjustments.crop,
              crop.preset != .free, crop.preset != .square else { return }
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
        guard selectedSection != .trash, selectedAsset?.adjustments.crop != nil, !refuseHeld(framing: true) else { return }
        applyCrop(nil, actionName: "清除裁剪")
        statusNotice = StudioMessage("studio.clearedCrop", "已清除裁剪")
    }

    private func applyCrop(_ crop: FrameCrop?, actionName: String, coalescing: String? = nil) {
        guard selectedAssetID != nil, selectedAsset?.adjustments.crop != crop else { return }
        guard registerUndo(actionName, coalescing: coalescing, changing: photoInView, framing: true) else { return }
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

/// What a drag on the crop overlay changes, decided where it starts.
package enum CropDragTarget: Equatable, Sendable {
    case handle(CropHandle)
    /// Inside the crop: it moves over the picture.
    case move
    /// Outside the crop: the picture turns under it.
    case straighten
}

package struct CropDrag {
    let crop: FrameCrop
    package let target: CropDragTarget
    let start: CGPoint
    let degrees: Double
    /// The picture `crop` was taken from. It can be found again meanwhile.
    let framing: ScanFraming?
}

/// The crop as it was when the tool was opened, for Escape.
package struct CropBaseline {
    let asset: FilmAsset

    init(_ asset: FilmAsset) { self.asset = asset }

    /// The framing then, on a photo that may have been rotated or mirrored
    /// since.
    func framing(for now: FilmAdjustments) -> FilmAdjustments {
        var old = asset.adjustments
        old.applyOrientation(FrameOrientation(old).inverse.followed(by: FrameOrientation(now)))
        return old
    }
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

    /// Relative to the crop.
    var cropGuideLines: [CropGuideLine] {
        let rect = currentCrop.rect
        return cropGuide.lines(aspect: cropFrameAspect * rect.width / max(0.000_001, rect.height))
    }

    func cropSizeLabel(for crop: FrameCrop) -> String {
        guard let frame = cropFramePixelSize else { return crop.preset.title }
        let rect = crop.resolvedRect(frameAspect: cropFrameAspect)
        let width = Int((Double(frame.width) * rect.width).rounded())
        let height = Int((Double(frame.height) * rect.height).rounded())
        return "\(crop.preset.title) · \(width) × \(height)"
    }

    /// The part of the crop overlay under a point; `rect` is the crop on the
    /// same canvas.
    func cropDragTarget(at point: CGPoint, rect: CGRect) -> CropDragTarget {
        if let handle = cropHandle(at: point, rect: rect) { return .handle(handle) }
        let inside = point.x >= rect.studioMinX && point.x < rect.studioMaxX
            && point.y >= rect.studioMinY && point.y < rect.studioMaxY
        return inside ? .move : .straighten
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

    func cropDrag(_ target: CropDragTarget, from start: CGPoint) -> CropDrag {
        CropDrag(crop: currentCrop, target: target, start: start,
                 degrees: selectedAsset?.adjustments.resolvedStraightenDegrees ?? 0, framing: cropFraming)
    }

    private var cropFraming: ScanFraming? {
        guard renderedPreviewGeometry.isCropFrame, selectedAsset?.adjustments.geometryOrder != nil else { return nil }
        return renderedFraming
    }

    /// The side that was grabbed keeps its distance to the pointer. A locked
    /// ratio always holds; `keepsShape` (Shift) holds a free crop's own, and
    /// `fromCenter` (Option / Alt) moves the opposite side as well.
    func dragCrop(_ origin: CropDrag, to location: CGPoint, canvas: CGSize,
                  keepsShape: Bool = false, fromCenter: Bool = false) {
        guard spatialEditingMode == .crop else { return }
        var start = origin.crop
        if case .straighten = origin.target {} else if let old = origin.framing, let new = cropFraming, old != new,
                                                      let adjustments = selectedAsset?.adjustments {
            start = start.following(from: old, to: new, quarterTurns: adjustments.rotationQuarterTurns ?? 0,
                                    horizontallyFlipped: adjustments.isHorizontallyFlipped == true)
        }
        let width = max(canvas.width, 1)
        let height = max(canvas.height, 1)
        let dx = Double((location.x - origin.start.x) / width)
        let dy = Double((location.y - origin.start.y) / height)
        switch origin.target {
        case .handle(let handle):
            let unit = handle.unitPosition
            let point = NormalizedPoint(
                x: start.rect.x + start.rect.width * unit.x + dx,
                y: start.rect.y + start.rect.height * unit.y + dy
            )
            setCrop(start.resizing(from: start.rect, handle: handle, to: point, frameAspect: cropFrameAspect,
                                   keepsShape: keepsShape, fromCenter: fromCenter))
        case .move:
            setCrop(start.moved(dx: dx, dy: dy))
        case .straighten:
            // The picture turns with the hand, around the middle of the crop.
            let centerX = Double(width) * (start.rect.x + start.rect.width / 2)
            let centerY = Double(height) * (start.rect.y + start.rect.height / 2)
            func angle(_ point: CGPoint) -> Double {
                atan2(Double(point.y) - centerY, Double(point.x) - centerX) * 180 / .pi
            }
            let turn = (angle(location) - angle(origin.start)).remainder(dividingBy: 360)
            setStraighten(origin.degrees + turn)
        }
    }

    /// Arrow keys, in steps of a four-hundredth of the picture.
    func nudgeCrop(dx: Int, dy: Int) {
        let fallback: CanvasHandle = perspectiveCorners == nil ? .move : .perspective(0)
        nudgeCanvas(focusedCanvasHandle ?? fallback, dx: dx, dy: dy)
    }

    /// Escape: the crop and the angle return to where they were when the tool
    /// was opened. One undo step brings the discarded ones back.
    func cancelCropEditing() {
        // The web may already show the finished photo when this arrives; the
        // crop it started from still counts.
        let baseline = cropBaseline
        cropBaseline = nil
        guard let baseline, let asset = selectedAsset, baseline.asset.id == asset.id else {
            if spatialEditingMode == .crop { finishSpatialEditing() }
            return
        }
        let old = baseline.framing(for: asset.adjustments)
        let isTurned = old.straightenDegrees != asset.adjustments.straightenDegrees
        guard isTurned || old.crop != asset.adjustments.crop, registerUndo("放弃裁剪", changing: photoInView, framing: true) else {
            if spatialEditingMode == .crop { finishSpatialEditing() }
            return
        }
        frameSearchTask?.cancel()
        mutateSelectedAsset { asset in
            asset.adjustments.crop = old.crop
            guard isTurned else { return }
            asset.adjustments.straightenDegrees = old.straightenDegrees
            asset.adjustments.geometryOrder = old.geometryOrder
            asset.filmAnalysis = baseline.asset.filmAnalysis
        }
        if isTurned { filmAnalysis = baseline.asset.filmAnalysis }
        if spatialEditingMode == .crop { finishSpatialEditing(silent: true) }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
        saveLibrary()
        statusNotice = StudioMessage("studio.cancelledCrop", "已放弃这次裁剪，撤销可找回")
    }
}

package extension LibraryStore {
    func togglePerspective() {
        focusedCanvasHandle = nil
        if perspectiveCorners != nil { perspectiveCorners = nil; return }
        let r = currentCrop.rect
        let x = r.width * 0.12, y = r.height * 0.12
        perspectiveCorners = [.init(x: r.x + x, y: r.y + y), .init(x: r.maxX - x, y: r.y + y),
                              .init(x: r.maxX - x, y: r.maxY - y), .init(x: r.x + x, y: r.maxY - y)]
    }

    @discardableResult
    func applyPerspective(_ corners: [NormalizedPoint]) -> Bool {
        guard spatialEditingMode == .crop, canEditCrop, previewShowsSelectedPhoto, var photo = selectedAsset,
              corners.count == 4, corners.allSatisfy({ $0 == $0.clamped() }) else { return false }
        photo.filmAnalysis = filmAnalysis
        let aspect = scanAspect(of: photo)
        let mapper = variant(.cropFrame, of: photo).displayMapper(aspect: aspect)
        let scan = corners.map(mapper.unclampedSourcePoint(forDisplayPoint:))
        photo.adoptScanFirst(aspect: aspect)
        guard let corrected = PerspectiveCrop.solve(scan: scan, aspect: aspect,
                                                    adjustments: photo.adjustments, analysis: photo.filmAnalysis) else {
            statusNotice = StudioMessage("windows.crop.unreachable", "无法在校正范围内拉正，请调整四角")
            return false
        }
        guard registerUndo(L10n.catalogueTitle("windows.canvas.perspective", fallback: "四角裁剪"), changing: photoInView, framing: true) else { return false }
        turnStart = nil
        cropBaseline = nil
        mutateSelectedAsset {
            $0.adjustments = corrected
            $0.filmAnalysis = photo.filmAnalysis
            $0.isEdited = true
        }
        filmAnalysis = photo.filmAnalysis
        finishSpatialEditing()
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
        measureWhenSettled(photo.id)
        return true
    }
}
