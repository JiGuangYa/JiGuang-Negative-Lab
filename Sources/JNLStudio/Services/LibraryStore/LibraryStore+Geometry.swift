import Foundation
import JNLCore

// MARK: - Rotation and flipping

package extension LibraryStore {
    func rotateSelection(clockwise: Bool) {
        let selected = effectiveSelectionIDs, ids = changeable(selected, framing: true, orSay: true)
        guard !ids.isEmpty else { return }
        guard registerUndo(clockwise ? "顺时针旋转" : "逆时针旋转", changing: ids, framing: true) else { return }
        update(ids) { asset in
            asset.adjustments.applyOrientation(FrameOrientation(turns: clockwise ? 1 : -1))
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: (clockwise ? StudioMessage("studio.clockwise", "已顺时针旋转") : StudioMessage("studio.counterclockwise", "已逆时针旋转")), framing: true)
    }

    func flipSelectionHorizontally() {
        let selected = effectiveSelectionIDs, ids = changeable(selected, framing: true, orSay: true)
        guard !ids.isEmpty else { return }
        guard registerUndo("水平翻转", changing: ids, framing: true) else { return }
        update(ids) { asset in
            asset.adjustments.applyOrientation(FrameOrientation(flipped: true))
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: StudioMessage("studio.flipped", "已水平翻转"), framing: true)
    }

    private func update(_ ids: [UUID], _ mutation: (inout FilmAsset) -> Void) {
        // Virtual copies follow the first of their family; turning each of
        // them as well would turn all of them twice.
        var families = Set<UUID>()
        for id in ids {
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
        turnSelected(.init(.straightenDegrees), \.straightenDegrees, rounded == 0 ? nil : rounded)
    }

    /// Lets the user draw along a horizon or vertical edge on the preview.
    func beginStraightenLine() {
        guard selectedAsset != nil, selectedSection != .trash, previewImage != nil else { return }
        guard !refuseHeld(framing: true) else { return }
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

/// What a tool shows of a photo, always the way the photo is turned.
package enum PreviewVariant: Sendable {
    case finished
    /// Without its crop.
    case cropFrame
    /// All of the scan, developed, to see what lies outside the film frame.
    case wholeScan
    /// All of it as it was scanned, to pick the film base.
    case wholeNegative
}

package extension LibraryStore {
    /// Re-renders when the on-screen preview's geometry no longer matches
    /// the current mode (original view, aperture editing or straightening).
    func refreshPreviewIfGeometryStale() {
        guard previewImage != nil, let asset = selectedAsset else { return }
        let variant = previewRenderVariant(of: asset)
        let expected = PreviewRenderGeometry(
            isOriginal: isShowingOriginal,
            adjustments: variant.asset.adjustments,
            isCropFrame: variant.isCropFrame
        )
        if !renderedPreviewGeometry.hasSameLayout(as: expected) { schedulePreviewRender() }
    }

    /// What the preview renders for the current mode: the original, the
    /// whole upright scan while editing the film frame or picking on the
    /// film, or the uncropped picture while editing the crop.
    func previewRenderVariant(of asset: FilmAsset) -> (asset: FilmAsset, isCropFrame: Bool) {
        if isShowingOriginal {
            var original = asset
            original.isConverted = false
            original.isSlide = nil
            original.adjustments = .neutral
            if spatialEditingMode == .densityFilmBase || spatialEditingMode == .densityMaximum {
                return (self.variant(.wholeNegative, of: asset), false)
            }
            if let index = location(of: asset.id)?.roll {
                original.resetOrientation(for: rolls[index].resolvedRAWOrientationPolicy)
            }
            return (original, false)
        }
        if isEditingFilmAperture { return (variant(.wholeScan, of: asset), false) }
        if spatialEditingMode == .crop { return (variant(.cropFrame, of: asset), true) }
        return (asset, false)
    }

    func variant(_ kind: PreviewVariant, of asset: FilmAsset) -> FilmAsset {
        var shown = asset
        switch kind {
        case .finished: break
        case .cropFrame:
            shown.adjustments.crop = nil
            if shown.isConverted { shown.adjustments.setFilmEdgeChoice(.none) }
        case .wholeScan:
            shown.adoptScanFirst(aspect: scanAspect(of: asset))
            shown.adjustments.geometryOrder = .wholeScan
            shown.adjustments.setFilmEdgeChoice(.none)
            shown.adjustments.crop = nil
        case .wholeNegative:
            shown.isConverted = false
            shown.isSlide = nil
            shown.adjustments = FilmAdjustments.neutral.withFraming(of: asset.adjustments)
            shown.adjustments.healSpots = nil
            shown.adjustments.crop = nil
            shown.adjustments.geometryOrder = .wholeScan
        }
        return shown
    }
}

/// How a picture of the selected photo lies on its scan.
package struct PictureMap: Codable, Equatable, Sendable {
    /// Pixels at full resolution.
    package let width: Int
    package let height: Int
    /// From the scan, measured from its bottom left corner, to the picture,
    /// measured from its top left one, and back. Row by row.
    package let matrix: [Double]
    package let inverse: [Double]
    /// The corners of the film frame on the picture.
    package let frame: [NormalizedPoint]
    /// The corners of a tilted scan that is shown as a whole. Nothing outside
    /// belongs to the photo.
    package let scan: [NormalizedPoint]?
}

package extension LibraryStore {
    /// The finished photo, or all of its upright scan as the frame tool and
    /// the film samples show it.
    func pictureMap(whole: Bool) -> PictureMap? {
        guard var asset = selectedAsset, let metadata = knownMetadata(of: asset) else { return nil }
        if asset.isConverted { asset.filmAnalysis = filmAnalysis }
        let aspect = metadata.scanAspect(of: asset) ?? scanAspect(of: asset)
        if whole { asset = variant(.wholeScan, of: asset) }
        let mapper = asset.displayMapper(aspect: aspect), framing = asset.framing(aspect: aspect)
        let matrices = mapper.matrices
        let size = StudioGeometry.detailPixelSize(metadata: metadata, asset: asset)
        func shown(_ x: Double, _ y: Double) -> NormalizedPoint {
            let point = NormalizedPoint(x: x, y: y)
            return mapper.displayPoint(forSourcePoint: framing.canvas?.scanPoint(for: point) ?? point)
        }
        let a = framing.aperture
        return PictureMap(
            width: Int(size.width), height: Int(size.height), matrix: matrices.toPicture, inverse: matrices.toScan,
            frame: [shown(a.x, a.maxY), shown(a.maxX, a.maxY), shown(a.maxX, a.y), shown(a.x, a.y)],
            scan: whole ? framing.canvas.map { $0.outline.map { shown($0.x, $0.y) } } : nil
        )
    }
}

// MARK: - Keystone

package extension LibraryStore {
    func setKeystoneVertical(_ value: Double) {
        let rounded = (GeometryCorrection.clampedKeystone(value) * 100).rounded() / 100
        turnSelected("垂直梯形校正", \.keystoneVertical, rounded == 0 ? nil : rounded)
    }

    func setKeystoneHorizontal(_ value: Double) {
        let rounded = (GeometryCorrection.clampedKeystone(value) * 100).rounded() / 100
        turnSelected("水平梯形校正", \.keystoneHorizontal, rounded == 0 ? nil : rounded)
    }

    /// Clears straightening and keystone together.
    func resetGeometryCorrection() {
        guard let asset = selectedAsset, asset.adjustments.hasGeometryCorrection else { return }
        guard registerUndo("清除几何校正", changing: photoInView, framing: true) else { return }
        turn(asset) {
            $0.straightenDegrees = nil
            $0.keystoneVertical = nil
            $0.keystoneHorizontal = nil
        }
        statusNotice = StudioMessage("studio.geometry", "已清除拉直与梯形校正")
    }
}

// MARK: - Turning the whole scan

/// A photo as it was when the hand began to turn it. Turned back within the
/// same movement, it gets back what its frame and crop had lost.
package struct TurnStart {
    let asset: FilmAsset
    /// The crop the last step led to.
    let crop: FrameCrop?
}

private extension LibraryStore {
    func turnSelected(_ actionName: EditAction, _ keyPath: WritableKeyPath<FilmAdjustments, Double?>, _ value: Double?) {
        guard let asset = selectedAsset, asset.adjustments[keyPath: keyPath] != value,
              registerUndo(actionName, coalescing: "\(keyPath)|\(asset.id)", changing: photoInView, framing: true) else { return }
        turn(asset) { $0[keyPath: keyPath] = value }
        syncActiveDevelopmentPreset()
    }

    /// Turns the scan of the selected photo and takes the crop along.
    func turn(_ asset: FilmAsset, _ change: (inout FilmAdjustments) -> Void) {
        isShowingOriginal = false
        let aspect = scanAspect(of: asset)
        var start = asset
        start.adoptScanFirst(aspect: aspect)
        if let earlier = turnStart, earlier.asset.id == asset.id, earlier.crop == asset.adjustments.crop,
           earlier.asset.filmAnalysis == start.filmAnalysis,
           FrameOrientation(earlier.asset.adjustments) == FrameOrientation(asset.adjustments) {
            start = earlier.asset
        }
        mutateAsset(asset.id) {
            $0.turnScan(aspect: aspect, from: start, change)
            $0.isEdited = true
        }
        turnStart = TurnStart(asset: start, crop: self.asset(withID: asset.id)?.adjustments.crop)
        adoptScanFirstOnScreen(asset)
        schedulePreviewRender()
        measureWhenSettled(asset.id)
    }
}

package extension LibraryStore {
    /// The analysis on screen follows a photo that has taken over the new
    /// order of geometry.
    func adoptScanFirstOnScreen(_ before: FilmAsset) {
        guard before.id == selectedAssetID, filmAnalysis != nil else { return }
        var shown = before
        shown.filmAnalysis = filmAnalysis
        shown.adoptScanFirst(aspect: scanAspect(of: before))
        filmAnalysis = shown.filmAnalysis
    }

    /// On a tilted scan the film frame can only be guessed, and the densities
    /// are those of the border as well. Once the hand rests both are measured
    /// again on the upright scan. A frame drawn by hand stays.
    func measureWhenSettled(_ id: UUID) {
        frameSearchTask?.cancel()
        frameSearchTask = Task { [weak self] in
            guard let delay = self?.frameSearchDelay else { return }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, !isHeld(id, framing: true), let asset = asset(withID: id),
                  asset.isConverted, asset.filmAnalysis != nil else { return }
            mutateAsset(id) { $0.measureAgain() }
            if id == selectedAssetID {
                await renderSelectedPreview()
            } else {
                await loadThumbnail(for: asset)
            }
        }
    }

    /// Takes over a new measurement of a photo with a crop, which stays where
    /// it was on the photo. Returns the photo if that moved the crop.
    func keepCrop(of asset: FilmAsset, on analysis: FilmAnalysis, aspect: Double) -> FilmAsset? {
        guard asset.adjustments.crop != nil, asset.adjustments.geometryOrder == .scanFirst,
              let old = asset.filmAnalysis, old != analysis, let current = self.asset(withID: asset.id),
              current.filmAnalysis == old, current.url == asset.url, current.sourceCrop == asset.sourceCrop,
              current.isConverted == asset.isConverted, current.isSlide == asset.isSlide, current.adjustments == asset.adjustments else { return nil }
        var framed = asset
        framed.reframe(analysis, aspect: aspect)
        guard framed.adjustments.crop != asset.adjustments.crop else { return nil }
        mutateAsset(asset.id, keepsLook: true) {
            $0.filmAnalysis = framed.filmAnalysis
            $0.adjustments.crop = framed.adjustments.crop
        }
        saveLibrary()
        return framed
    }
}
