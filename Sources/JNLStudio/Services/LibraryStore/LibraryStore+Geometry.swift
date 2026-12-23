import Foundation
import JNLCore

// MARK: - Rotation and flipping

package extension LibraryStore {
    func rotateSelection(clockwise: Bool) {
        guard !effectiveSelectionIDs.isEmpty else { return }
        guard registerUndo(clockwise ? "顺时针旋转" : "逆时针旋转") else { return }
        updateSelectedAssets { asset in
            asset.adjustments.applyOrientation(FrameOrientation(turns: clockwise ? 1 : -1))
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: clockwise ? StudioMessage("studio.clockwise", "已顺时针旋转") : StudioMessage("studio.counterclockwise", "已逆时针旋转"))
    }

    func flipSelectionHorizontally() {
        guard !effectiveSelectionIDs.isEmpty else { return }
        guard registerUndo("水平翻转") else { return }
        updateSelectedAssets { asset in
            asset.adjustments.applyOrientation(FrameOrientation(flipped: true))
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: StudioMessage("studio.flipped", "已水平翻转"))
    }

    private func updateSelectedAssets(_ mutation: (inout FilmAsset) -> Void) {
        // Virtual copies follow the first of their family; turning each of
        // them as well would turn all of them twice.
        var families = Set<UUID>()
        for id in effectiveSelectionIDs {
            guard let family = asset(withID: id)?.familyID, families.insert(family).inserted else { continue }
            mutateAsset(id, mutation)
        }
    }
}

// MARK: - Straightening

package extension LibraryStore {
    func setStraighten(_ degrees: Double) {
        let value = StraightenGeometry.clampedDegrees(degrees)
        let rounded = (value * 10).rounded() / 10
        updateAdjustment(\.straightenDegrees, rounded == 0 ? nil : rounded, actionName: "拉直")
    }

    /// Lets the user draw along a horizon or vertical edge on the preview.
    func beginStraightenLine() {
        guard selectedAsset != nil, selectedSection != .trash, previewImage != nil else { return }
        guard !refuseDuringBatch("拉直") else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        refreshPreviewIfGeometryStale()
        selectedLocalAdjustmentID = nil
        spatialEditingMode = .straightenLine
        statusNotice = StudioMessage("studio.straighten", "沿地平线或垂直边缘拖一条线，松开即拉直")
    }

    /// Applies the angle that makes the drawn line level (or plumb). `dx`/`dy`
    /// are the line's extent on the displayed preview, y pointing down.
    func applyStraightenLine(dx: Double, dy: Double) {
        guard spatialEditingMode == .straightenLine, selectedAsset != nil else { return }
        spatialEditingMode = .none
        // The line was drawn on the preview as rendered; correct relative to
        // that, never to a stored angle that is not yet on screen.
        guard !renderedPreviewGeometry.isOriginal else {
            statusNotice = StudioMessage("studio.previewChanged", "预览尚未更新，请再画一次")
            return
        }
        guard hypot(dx, dy) >= 12,
              let degrees = StraightenGeometry.levelingDegrees(
                currentDegrees: renderedPreviewGeometry.straightenDegrees,
                dx: dx,
                dy: dy
              )
        else {
            statusNotice = StudioMessage("studio.short", "线段太短，未拉直")
            return
        }
        setStraighten(degrees)
        let angle = String(format: "%+.1f", (degrees * 10).rounded() / 10)
        statusNotice = StudioMessage("studio.straightened", "已拉直 %@°", angle)
    }
}

package extension LibraryStore {
    /// Re-renders when the on-screen preview's geometry no longer matches
    /// the current mode (original view, aperture editing or straightening).
    func refreshPreviewIfGeometryStale() {
        guard previewImage != nil, let asset = selectedAsset else { return }
        let variant = previewRenderVariant(of: asset)
        let expected = PreviewRenderGeometry(
            isOriginal: isShowingOriginal,
            adjustments: isShowingOriginal ? nil : variant.asset.adjustments,
            isCropFrame: variant.isCropFrame
        )
        if !renderedPreviewGeometry.hasSameLayout(as: expected) { schedulePreviewRender() }
    }

    /// What the preview renders for the current mode: the original, the
    /// level frame while editing aperture edges, or the whole aperture-only
    /// picture while editing the crop.
    func previewRenderVariant(of asset: FilmAsset) -> (asset: FilmAsset, isCropFrame: Bool) {
        if isShowingOriginal {
            var original = asset
            original.isConverted = false
            original.adjustments = .neutral
            if let index = location(of: asset.id)?.roll {
                original.resetOrientation(for: rolls[index].resolvedRAWOrientationPolicy)
            }
            return (original, false)
        }
        if isEditingFilmAperture {
            // Aperture edges are edited on the unwarped, level, unmasked frame.
            var level = asset
            level.adjustments.straightenDegrees = nil
            level.adjustments.keystoneVertical = nil
            level.adjustments.keystoneHorizontal = nil
            level.adjustments.crop = nil
            return (level, false)
        }
        if spatialEditingMode == .crop {
            var frame = asset
            frame.adjustments.crop = nil
            if frame.isConverted { frame.adjustments.preserveSprockets = false }
            return (frame, true)
        }
        return (asset, false)
    }
}

// MARK: - Keystone

package extension LibraryStore {
    func setKeystoneVertical(_ value: Double) {
        let rounded = (GeometryCorrection.clampedKeystone(value) * 100).rounded() / 100
        updateAdjustment(\.keystoneVertical, rounded == 0 ? nil : rounded, actionName: "垂直梯形校正")
    }

    func setKeystoneHorizontal(_ value: Double) {
        let rounded = (GeometryCorrection.clampedKeystone(value) * 100).rounded() / 100
        updateAdjustment(\.keystoneHorizontal, rounded == 0 ? nil : rounded, actionName: "水平梯形校正")
    }

    /// Clears straightening and keystone together.
    func resetGeometryCorrection() {
        guard let asset = selectedAsset, asset.adjustments.hasGeometryCorrection else { return }
        guard registerUndo("清除几何校正") else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.straightenDegrees = nil
            asset.adjustments.keystoneVertical = nil
            asset.adjustments.keystoneHorizontal = nil
            asset.isEdited = true
        }
        schedulePreviewRender()
        statusNotice = StudioMessage("studio.geometry", "已清除拉直与梯形校正")
    }
}
