import Foundation
import JNLCore

// MARK: - Radial masks and film aperture

package extension LibraryStore {
    var selectedLocalAdjustment: RadialLocalAdjustment? {
        guard let selectedLocalAdjustmentID else { return nil }
        return selectedAsset?.adjustments.resolvedLocalAdjustments.first {
            $0.id == selectedLocalAdjustmentID
        }
    }

    func addRadialLocalAdjustment(id: UUID = UUID()) {
        guard
            !isAwaitingRelinkPreview,
            selectedSection != .trash,
            let asset = selectedAsset,
            asset.isConverted,
            asset.adjustments.resolvedLocalAdjustments.count < RadialLocalAdjustment.maximumCount
        else { return }
        let aperture = effectiveFilmAperture ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        let current = asset.adjustments.resolvedLocalAdjustments
        let adjustment = RadialLocalAdjustment(
            id: id,
            name: "局部 \(current.count + 1)",
            mask: RadialMask(
                center: NormalizedPoint(
                    x: aperture.x + aperture.width / 2,
                    y: aperture.y + aperture.height / 2
                ),
                radiusX: min(0.24, aperture.width * 0.32),
                radiusY: min(0.32, aperture.height * 0.42),
                feather: 0.55
            )
        )
        isShowingOriginal = false
        isEditingFilmAperture = false
        guard registerUndo("添加径向蒙版") else { return }
        mutateSelectedAsset { storedAsset in
            storedAsset.adjustments.localAdjustments = current + [adjustment]
            storedAsset.isEdited = true
        }
        selectedLocalAdjustmentID = adjustment.id
        spatialEditingMode = .radialMask
        schedulePreviewRender()
        statusNotice = StudioMessage("studio.mask", "拖动蒙版中心和右下控制点，或使用右侧滑杆")
    }

    func selectLocalAdjustment(_ id: UUID) {
        guard !isAwaitingRelinkPreview, selectedAsset?.adjustments.resolvedLocalAdjustments.contains(where: { $0.id == id }) == true else {
            return
        }
        selectedLocalAdjustmentID = id
        spatialEditingMode = .radialMask
        isEditingFilmAperture = false
        isShowingOriginal = false
        refreshPreviewIfGeometryStale()
        statusNotice = StudioMessage("studio.editingMask", "正在编辑局部蒙版")
    }

    func finishSpatialEditing(silent: Bool = false) {
        guard spatialEditingMode != .none || selectedLocalAdjustmentID != nil else { return }
        let finishedMode = spatialEditingMode
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        spatialEditingMode = .none
        if finishedMode == .densityFilmBase || finishedMode == .densityMaximum {
            isShowingOriginal = false
            schedulePreviewRender()
        }
        if !silent {
            switch finishedMode {
            case .densityFilmBase, .densityMaximum: statusNotice = StudioMessage("studio.cancelledDensity", "已取消密度取样")
            case .straightenLine: statusNotice = StudioMessage("studio.cancelledLine", "已取消画线拉直")
            case .colorChecker: statusNotice = StudioMessage("studio.cancelledChart", "已取消色卡校准")
            case .healSpots: statusNotice = StudioMessage("studio.savedHeal", "除尘已保存")
            case .crop: statusNotice = selectedAsset?.adjustments.crop.map { $0.isEffective(frameAspect: cropFrameAspect) } == true
                ? StudioMessage("studio.cropped", "裁剪已保存")
                : StudioMessage("studio.noCrop", "未裁剪")
            default: statusNotice = StudioMessage("studio.localSaved", "局部校正已保存")
            }
        }
    }

    func removeSelectedLocalAdjustment() {
        guard let id = selectedLocalAdjustmentID else { return }
        guard registerUndo("删除径向蒙版") else { return }
        mutateSelectedAsset { asset in
            var entries = asset.adjustments.resolvedLocalAdjustments
            entries.removeAll { $0.id == id }
            asset.adjustments.localAdjustments = entries.isEmpty ? nil : entries
            asset.isEdited = true
        }
        let remaining = selectedAsset?.adjustments.resolvedLocalAdjustments ?? []
        selectedLocalAdjustmentID = remaining.first?.id
        if remaining.isEmpty { spatialEditingMode = .none }
        schedulePreviewRender()
        statusNotice = StudioMessage("studio.removedMask", "已删除局部蒙版")
    }

    func setLocalAdjustmentEnabled(_ value: Bool) {
        updateSelectedLocalAdjustment { $0.isEnabled = value }
    }

    func setLocalMaskCenter(_ point: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        updateSelectedLocalAdjustment { $0.mask.center = point.clamped() }
    }

    func setLocalMaskCenterX(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.center.x = min(1, max(0, value)) }
    }

    func setLocalMaskCenterY(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.center.y = min(1, max(0, value)) }
    }

    func setLocalMaskRadii(_ radii: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        updateSelectedLocalAdjustment {
            $0.mask.radiusX = min(1, max(0.015, radii.x))
            $0.mask.radiusY = min(1, max(0.015, radii.y))
        }
    }

    func setLocalMaskRadiusX(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.radiusX = min(1, max(0.015, value)) }
    }

    func setLocalMaskRadiusY(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.radiusY = min(1, max(0.015, value)) }
    }

    func setLocalMaskFeather(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.feather = min(1, max(0, value)) }
    }

    func setLocalExposure(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.exposure = value }
    }

    func resetLocalExposure() {
        let defaults = LocalToneAdjustment()
        updateSelectedLocalAdjustment {
            $0.tone.exposure = defaults.exposure
            $0.tone.exposureModel = defaults.exposureModel
        }
    }

    func resetLocalTone() {
        updateSelectedLocalAdjustment { $0.tone = LocalToneAdjustment() }
    }

    func setLocalContrast(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.contrast = value }
    }

    func setLocalSaturation(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.saturation = value }
    }

    func setLocalTemperature(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.temperature = value }
    }

    func setLocalTint(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.tint = value }
    }

    func beginManualApertureEditing() {
        guard
            filmAnalysis != nil,
            selectedAsset?.isConverted == true,
            selectedAsset?.adjustments.preserveSprockets == true,
            selectedSection != .trash
        else { return }
        isShowingOriginal = false
        finishSpatialEditing(silent: true)
        showFilmAnalysisOverlay = true
        isEditingFilmAperture = true
        // Edges are edited on the level, uncropped frame so all four handles
        // stay reachable whatever the straighten angle (see the didSet).
        statusNotice = StudioMessage("studio.aperture", "拖动画幅边界，或使用右侧四边滑杆")
    }

    func finishManualApertureEditing() {
        guard isEditingFilmAperture else { return }
        isEditingFilmAperture = false
        statusNotice = filmAnalysis?.isManuallyAdjusted == true ? StudioMessage("studio.savedAperture", "手动画幅已保存") : StudioMessage("studio.autoAperture", "保持自动画幅")
    }

    func setManualAperture(_ aperture: NormalizedRect) {
        guard previewShowsSelectedPhoto else { return }
        guard
            var analysis = filmAnalysis,
            let asset = selectedAsset,
            asset.isConverted,
            selectedSection != .trash
        else { return }

        // A click on an edge handle without dragging must not turn an
        // automatic aperture into a "manual" one or add an undo step.
        var proposed = analysis
        proposed.setManualAperture(aperture)
        guard !proposed.effectiveAperture.isApproximatelyEqual(to: analysis.effectiveAperture) else { return }
        invalidateWhiteBalanceSampling()
        guard registerUndo("手动画幅", coalescing: "aperture|\(asset.id)") else { return }
        analysis.setManualAperture(aperture)
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            analysis.densityStatistics = nil
        }
        filmAnalysis = analysis
        isShowingOriginal = false
        showFilmAnalysisOverlay = true
        isEditingFilmAperture = true
        let saved = apertureAnalysisToSave(analysis, for: asset)
        mutateAsset(asset.id) { storedAsset in
            storedAsset.filmAnalysis = saved
            storedAsset.isEdited = true
        }
        statusNotice = StudioMessage("studio.applying", "正在应用手动画幅…")
        schedulePreviewRender()
    }

    /// The frame the way the photo is turned on screen, top-left origin.
    private func shownAperture(_ analysis: FilmAnalysis, on asset: FilmAsset) -> NormalizedRect {
        analysis.effectiveAperture.verticallyFlipped().oriented(
            quarterTurns: asset.adjustments.rotationQuarterTurns ?? 0,
            horizontallyFlipped: asset.adjustments.isHorizontallyFlipped == true
        )
    }

    private func setManualAperture(shown rect: NormalizedRect) {
        guard let adjustments = selectedAsset?.adjustments else { return }
        setManualAperture(rect.unoriented(
            quarterTurns: adjustments.rotationQuarterTurns ?? 0,
            horizontallyFlipped: adjustments.isHorizontallyFlipped == true
        ).verticallyFlipped())
    }

    /// Named after the sides one sees, also on a turned or mirrored photo.
    var shownApertureInsets: FilmApertureInsets? {
        guard let analysis = filmAnalysis, let asset = selectedAsset else { return nil }
        return FilmApertureInsets(aperture: shownAperture(analysis, on: asset).verticallyFlipped())
    }

    func setManualApertureInset(_ edge: FilmApertureEdge, to value: Double) {
        guard let insets = shownApertureInsets else { return }
        setManualAperture(shown: insets.setting(edge, to: value).aperture().verticallyFlipped())
    }

    func setManualApertureLeft(_ value: Double) {
        setManualApertureInset(.left, to: value)
    }

    func setManualApertureTop(_ value: Double) {
        setManualApertureInset(.top, to: value)
    }

    func setManualApertureRight(_ value: Double) {
        setManualApertureInset(.right, to: value)
    }

    func setManualApertureBottom(_ value: Double) {
        setManualApertureInset(.bottom, to: value)
    }

    func restoreAutomaticAperture() {
        guard
            var analysis = filmAnalysis,
            let asset = selectedAsset,
            analysis.isManuallyAdjusted
        else { return }

        invalidateWhiteBalanceSampling()
        guard registerUndo("恢复自动画幅") else { return }
        analysis.setManualAperture(nil)
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            analysis.densityStatistics = nil
        }
        filmAnalysis = analysis
        isEditingFilmAperture = false
        showFilmAnalysisOverlay = true
        let saved = apertureAnalysisToSave(analysis, for: asset)
        mutateAsset(asset.id) { storedAsset in
            storedAsset.filmAnalysis = saved
            storedAsset.isEdited = true
        }
        statusNotice = StudioMessage("studio.restoring", "正在恢复自动画幅…")
        schedulePreviewRender()
    }

    /// `control` names the calling setter, so a drag of one control is one
    /// undo step and the next control starts its own, even right after.
    private func updateSelectedLocalAdjustment(
        control: String = #function,
        _ mutation: (inout RadialLocalAdjustment) -> Void
    ) {
        guard let selectedLocalAdjustmentID, let selectedAssetID,
              let current = selectedAsset?.adjustments.resolvedLocalAdjustments
                .first(where: { $0.id == selectedLocalAdjustmentID })
        else { return }
        var proposed = current
        mutation(&proposed)
        // A click on a mask handle without movement is not an edit.
        guard !proposed.clamped.isApproximatelyEqual(to: current.clamped) else { return }
        guard registerUndo(
            "调整径向蒙版",
            coalescing: "local|\(selectedAssetID)|\(selectedLocalAdjustmentID)|\(control)"
        ) else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            var entries = asset.adjustments.resolvedLocalAdjustments
            guard let index = entries.firstIndex(where: { $0.id == selectedLocalAdjustmentID }) else {
                return
            }
            mutation(&entries[index])
            entries[index] = entries[index].clamped
            asset.adjustments.localAdjustments = entries
            asset.isEdited = true
        }
        schedulePreviewRender()
    }
}

// MARK: - Tolerant comparisons for drag gestures

private func nearlyEqual(_ lhs: Double, _ rhs: Double) -> Bool {
    abs(lhs - rhs) <= 1e-7
}

private extension NormalizedRect {
    func isApproximatelyEqual(to other: NormalizedRect) -> Bool {
        nearlyEqual(x, other.x) && nearlyEqual(y, other.y)
            && nearlyEqual(width, other.width) && nearlyEqual(height, other.height)
    }
}

private extension RadialLocalAdjustment {
    /// Geometry within float round-trip noise; tone and identity exact.
    func isApproximatelyEqual(to other: RadialLocalAdjustment) -> Bool {
        id == other.id && name == other.name && isEnabled == other.isEnabled && tone == other.tone
            && nearlyEqual(mask.center.x, other.mask.center.x)
            && nearlyEqual(mask.center.y, other.mask.center.y)
            && nearlyEqual(mask.radiusX, other.mask.radiusX)
            && nearlyEqual(mask.radiusY, other.mask.radiusY)
            && nearlyEqual(mask.feather, other.mask.feather)
    }
}

// MARK: - Pointer input in preview coordinates

package extension LibraryStore {
    func handlePreviewTap(_ location: CGPoint, canvas: CGSize) {
        // Until the selected photo's own preview is up, the picture on
        // screen is the previous photo's.
        guard previewShowsSelectedPhoto else { return }
        let display = NormalizedPoint(
            x: Double(location.x / max(canvas.width, 1)),
            y: Double(location.y / max(canvas.height, 1))
        ).clamped()
        if isDensitometerReady { return _ = addDensitometerSpot(at: display) }
        guard spatialEditingMode == .neutralWhiteBalance
                || spatialEditingMode == .densityFilmBase
                || spatialEditingMode == .densityMaximum else { return }
        let source = previewCoordinateMapper.sourcePoint(forDisplayPoint: display)
        if spatialEditingMode == .neutralWhiteBalance {
            requestNeutralWhiteBalanceSample(at: source)
        } else {
            requestDensityReferenceSample(at: source)
        }
    }

    var analysisGuideRect: NormalizedRect? {
        guard
            showFilmAnalysisOverlay,
            // Drawn on, and dragged against, this photo's own picture.
            previewShowsSelectedPhoto,
            selectedAsset?.adjustments.preserveSprockets == true,
            let analysis = filmAnalysis,
            let asset = selectedAsset
        else { return nil }

        return shownAperture(analysis, on: asset)
    }

    func dragLocalMask(
        _ start: RadialMask, startLocation: CGPoint, location: CGPoint,
        translation: CGSize, canvas: CGSize
    ) {
        let mapper = previewCoordinateMapper
        let center = mapper.displayPoint(forSourcePoint: start.center)
        let startRadii = mapper.displayRadii(
            forSourceRadii: NormalizedPoint(x: start.radiusX, y: start.radiusY),
            at: start.center
        )
        // Work in points: the ellipse's axes are turned by the
        // straighten angle (clockwise on screen, y pointing down).
        let angle = mapper.straightenRadians
        let cosine = cos(angle)
        let sine = sin(angle)
        let centerPoint = CGPoint(x: center.x * canvas.width, y: center.y * canvas.height)
        let handleOffset = CGPoint(
            x: startRadii.x * canvas.width,
            y: startRadii.y * canvas.height
        )
        let handle = CGPoint(
            x: centerPoint.x + handleOffset.x * cosine - handleOffset.y * sine,
            y: centerPoint.y + handleOffset.x * sine + handleOffset.y * cosine
        )
        let handleDistance = hypot(
            startLocation.x - handle.x,
            startLocation.y - handle.y
        )
        let isResizing = handleDistance <= 26

        if isResizing {
            let vx = location.x - centerPoint.x
            let vy = location.y - centerPoint.y
            let alongX = vx * cosine + vy * sine
            let alongY = -vx * sine + vy * cosine
            let display = NormalizedPoint(
                x: max(0.015, abs(Double(alongX / max(canvas.width, 1)))),
                y: max(0.015, abs(Double(alongY / max(canvas.height, 1))))
            )
            setLocalMaskRadii(mapper.sourceRadii(forDisplayRadii: display, at: start.center))
        } else {
            let proposedDisplay = NormalizedPoint(
                x: center.x + Double(translation.width / max(canvas.width, 1)),
                y: center.y + Double(translation.height / max(canvas.height, 1))
            ).clamped()
            setLocalMaskCenter(mapper.sourcePoint(forDisplayPoint: proposedDisplay))
        }
    }

    /// The side or corner of the film frame under a point on the photo.
    /// Reach stays the same on screen, however far the photo is zoomed in.
    func apertureHandle(at point: CGPoint, guide: NormalizedRect, canvas: CGSize, zoom: CGFloat = 1) -> CropHandle? {
        let width: CGFloat = canvas.width * zoom
        let height: CGFloat = canvas.height * zoom
        let origin = CGPoint(x: CGFloat(guide.x) * width, y: CGFloat(guide.y) * height)
        let size = CGSize(width: CGFloat(guide.width) * width, height: CGFloat(guide.height) * height)
        return cropHandle(at: CGPoint(x: point.x * zoom, y: point.y * zoom), rect: CGRect(origin: origin, size: size))
    }

    /// `start` and `translation` are those of the photo as it is shown. The
    /// translation has to be measured against the photo: against the frame,
    /// which moves with the pointer, each step would take back the last one.
    func dragAperture(
        _ handle: CropHandle, from start: NormalizedRect, translation: CGSize, canvas: CGSize
    ) {
        var insets = FilmApertureInsets(aperture: start.verticallyFlipped())
        let dx = Double(translation.width / max(canvas.width, 1))
        let dy = Double(translation.height / max(canvas.height, 1))
        for edge in handle.edges {
            insets = switch edge {
            case .left: insets.setting(.left, to: insets.left + dx)
            case .top: insets.setting(.top, to: insets.top + dy)
            case .right: insets.setting(.right, to: insets.right - dx)
            case .bottom: insets.setting(.bottom, to: insets.bottom - dy)
            }
        }
        setManualAperture(shown: insets.aperture().verticallyFlipped())
    }
}
