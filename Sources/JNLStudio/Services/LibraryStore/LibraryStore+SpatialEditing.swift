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
            asset.isDeveloped,
            asset.adjustments.resolvedLocalAdjustments.count < RadialLocalAdjustment.maximumCount
        else { return }
        let framing = selectedFraming ?? asset.framing(aspect: scanAspect(of: asset))
        let aperture = framing.aperture, center = framing.scanCenter
        let radii = NormalizedPoint(x: min(0.24, aperture.width * 0.32), y: min(0.32, aperture.height * 0.42))
        let onScan = framing.canvas?.scanRadii(forRadii: radii, at: center) ?? radii
        let current = asset.adjustments.resolvedLocalAdjustments
        let adjustment = RadialLocalAdjustment(
            id: id,
            name: L10n.text("局部 %@", current.count + 1),
            mask: RadialMask(
                center: center,
                radiusX: onScan.x,
                radiusY: onScan.y,
                feather: 0.55
            )
        )
        isShowingOriginal = false
        isEditingFilmAperture = false
        guard registerUndo("添加径向蒙版", changing: photoInView) else { return }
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
        if finishedMode == .greyPair { keepGreyPair(silent: silent) }
        if finishedMode == .fade { keepFade(silent: silent) }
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
            case .greyPair, .fade: break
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
        guard registerUndo("删除径向蒙版", changing: photoInView) else { return }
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

    var selectedPart: MaskComponent? {
        guard let parts = selectedLocalAdjustment?.parts else { return nil }
        return parts[min(maskPartIndex, parts.count - 1)]
    }

    func editMaskPart(control: String = #function, _ change: (inout MaskComponent) -> Void) {
        updateSelectedLocalAdjustment(control: control) { entry in
            var parts = entry.parts
            let index = min(maskPartIndex, parts.count - 1)
            change(&parts[index])
            if entry.components == nil, parts[0].kind == .radial {
                entry.mask = parts[0].shape
            } else {
                entry.components = parts
            }
        }
    }

    func selectMaskPart(_ index: Int) {
        guard let entry = selectedLocalAdjustment, entry.parts.indices.contains(index) else { return }
        if spatialEditingMode != .radialMask { selectLocalAdjustment(entry.id) }
        maskPartIndex = index
    }

    func addMaskPart(kind: MaskKind = .radial, subtract: Bool) {
        guard let entry = selectedLocalAdjustment, entry.parts.count < MaskComponent.limit else { return }
        let center = selectedFraming?.scanCenter ?? .center
        let shape = RadialMask(center: center, radiusX: 0.12, radiusY: 0.16)
        let new = MaskComponent(kind: kind, subtract: subtract, shape: shape)
        updateSelectedLocalAdjustment(control: UUID().uuidString) { $0.components = entry.parts + [new] }
        selectMaskPart(entry.parts.count)
    }

    func toggleMaskPart(at index: Int) {
        guard var parts = selectedLocalAdjustment?.parts, index > 0, parts.indices.contains(index) else { return }
        parts[index].subtract.toggle()
        updateSelectedLocalAdjustment(control: UUID().uuidString) { $0.components = parts }
    }

    func removeMaskPart(at index: Int) {
        guard var parts = selectedLocalAdjustment?.parts, parts.count > 1, parts.indices.contains(index) else { return }
        let selected = min(maskPartIndex, parts.count - 1)
        parts.remove(at: index)
        parts[0].subtract = false
        updateSelectedLocalAdjustment(control: UUID().uuidString) { $0.components = parts }
        maskPartIndex = index < selected ? selected - 1 : min(selected, parts.count - 1)
    }

    func setMaskAmount(_ value: Double) { updateSelectedLocalAdjustment { $0.amount = value } }
    func invertMask(_ value: Bool) { updateSelectedLocalAdjustment { $0.inverted = value } }

    func setLocalMaskCenter(_ point: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        editMaskPart { $0.shape.center = point.clamped() }
    }

    func setLocalMaskCenterX(_ value: Double) {
        editMaskPart { $0.shape.center.x = min(1, max(0, value)) }
    }

    func setLocalMaskCenterY(_ value: Double) {
        editMaskPart { $0.shape.center.y = min(1, max(0, value)) }
    }

    func setLocalMaskRadii(_ radii: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        editMaskPart {
            $0.shape.radiusX = min(1, max(0.015, radii.x))
            $0.shape.radiusY = min(1, max(0.015, radii.y))
        }
    }

    func setLocalMaskRadiusX(_ value: Double) {
        editMaskPart { $0.shape.radiusX = min(1, max(0.015, value)) }
    }

    func setLocalMaskRadiusY(_ value: Double) {
        editMaskPart { $0.shape.radiusY = min(1, max(0.015, value)) }
    }

    func setLocalMaskFeather(_ value: Double) {
        editMaskPart { $0.shape.feather = min(1, max(0, value)) }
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
            selectedSection != .trash
        else { return }
        isShowingOriginal = false
        finishSpatialEditing(silent: true)
        showFilmAnalysisOverlay = true
        isEditingFilmAperture = true
        // Edges are edited on the whole upright scan, so all four handles
        // stay reachable (see the didSet).
        statusNotice = StudioMessage("studio.aperture", "拖动画幅边界，或使用右侧四边滑杆")
    }

    func finishManualApertureEditing() {
        guard isEditingFilmAperture else { return }
        isEditingFilmAperture = false
        statusNotice = filmAnalysis?.isManuallyAdjusted == true ? StudioMessage("studio.savedAperture", "手动画幅已保存") : StudioMessage("studio.autoAperture", "保持自动画幅")
    }

    /// `aperture` lies on the upright scan.
    func setManualAperture(_ aperture: NormalizedRect) {
        guard previewShowsSelectedPhoto else { return }
        guard
            filmAnalysis != nil,
            let asset = selectedAsset,
            asset.isConverted,
            selectedSection != .trash
        else { return }

        // A click on an edge handle without dragging must not turn an
        // automatic aperture into a "manual" one or add an undo step.
        let aspect = scanAspect(of: asset)
        var upright = asset
        upright.filmAnalysis = filmAnalysis
        upright.adoptScanFirst(aspect: aspect)
        guard var analysis = upright.filmAnalysis else { return }
        let level = upright.adjustments.scanLevel(aspect: aspect)
        var proposed = analysis
        proposed.setManualAperture(aperture, on: level)
        guard !proposed.frame(on: level).isApproximatelyEqual(to: analysis.frame(on: level)) else { return }
        invalidateWhiteBalanceSampling()
        guard registerUndo(.init(.aperture), coalescing: "aperture|\(asset.id)", changing: photoInView, framing: true) else { return }
        analysis.setManualAperture(aperture, on: level)
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            analysis.densityStatistics = nil
        }
        filmAnalysis = analysis
        isShowingOriginal = false
        showFilmAnalysisOverlay = true
        isEditingFilmAperture = true
        var stored = asset
        stored.adoptScanFirst(aspect: aspect)
        let saved = apertureAnalysisToSave(analysis, for: stored)
        mutateAsset(asset.id) { storedAsset in
            storedAsset.adoptScanFirst(aspect: aspect)
            storedAsset.filmAnalysis = saved
            storedAsset.isEdited = true
        }
        statusNotice = StudioMessage("studio.applying", "正在应用手动画幅…")
        schedulePreviewRender()
    }

    /// The film frame on the whole upright scan, which is what the frame tool
    /// shows. A photo of the old order counts as if it had been taken over.
    private var uprightFrame: (asset: FilmAsset, framing: ScanFraming)? {
        guard var asset = selectedAsset, let filmAnalysis else { return nil }
        asset.filmAnalysis = filmAnalysis
        let aspect = scanAspect(of: asset)
        asset.adoptScanFirst(aspect: aspect)
        asset.adjustments.geometryOrder = .wholeScan
        return (asset, asset.framing(aspect: aspect))
    }

    /// A rectangle of the upright scan the way the photo is turned on screen,
    /// top-left origin.
    private func shown(_ rect: NormalizedRect, on asset: FilmAsset) -> NormalizedRect {
        rect.verticallyFlipped().oriented(
            quarterTurns: asset.adjustments.rotationQuarterTurns ?? 0,
            horizontallyFlipped: asset.adjustments.isHorizontallyFlipped == true
        )
    }

    /// Moves the frame to `rect` as shown on screen. Sides that would leave a
    /// tilted scan stop at its edge; the others stay as in `start`.
    private func setManualAperture(shown rect: NormalizedRect, from start: NormalizedRect? = nil) {
        guard let (asset, framing) = uprightFrame else { return }
        func onScan(_ rect: NormalizedRect) -> NormalizedRect {
            rect.unoriented(
                quarterTurns: asset.adjustments.rotationQuarterTurns ?? 0,
                horizontallyFlipped: asset.adjustments.isHorizontallyFlipped == true
            ).verticallyFlipped()
        }
        let target = onScan(rect)
        setManualAperture(framing.canvas?.dragged(start.map(onScan) ?? framing.aperture, to: target) ?? target)
    }

    /// Named after the sides one sees, also on a turned or mirrored photo.
    var shownApertureInsets: FilmApertureInsets? {
        guard let (asset, framing) = uprightFrame else { return nil }
        return FilmApertureInsets(aperture: shown(framing.aperture, on: asset).verticallyFlipped())
    }

    /// The size of the frame at 100 %, as the photo is turned.
    var apertureSizeLabel: String {
        guard let (asset, framing) = uprightFrame, asset.id == previewAssetID, metadata.orientedPixelWidth > 0 else { return "" }
        let isTurned = FrameOrientation(asset.adjustments).quarterTurns % 2 == 1
        let width = Double(isTurned ? metadata.orientedPixelHeight : metadata.orientedPixelWidth)
        let height = Double(isTurned ? metadata.orientedPixelWidth : metadata.orientedPixelHeight)
        let size = framing.size(of: framing.aperture, width: width, height: height)
        let sides = isTurned ? (size.height, size.width) : (size.width, size.height)
        return "\(Int(sides.0.rounded())) × \(Int(sides.1.rounded()))"
    }

    func setManualApertureInset(_ edge: FilmApertureEdge, to value: Double) {
        guard let insets = shownApertureInsets else { return }
        setManualAperture(shown: insets.setting(edge, to: value).aperture().verticallyFlipped())
    }

    /// The scan's corners on screen while the frame tool shows a tilted one,
    /// top-left origin. Nothing outside belongs to the photo.
    var scanOutline: [NormalizedPoint]? {
        guard renderedPreviewGeometry.order == .wholeScan, let canvas = renderedFraming?.canvas,
              let asset = selectedAsset else { return nil }
        return canvas.outline.map {
            $0.verticallyFlipped().oriented(
                quarterTurns: asset.adjustments.rotationQuarterTurns ?? 0,
                horizontallyFlipped: asset.adjustments.isHorizontallyFlipped == true)
        }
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
        guard registerUndo("恢复自动画幅", changing: photoInView, framing: true) else { return }
        let aspect = scanAspect(of: asset)
        if isEditingFilmAperture || asset.adjustments.geometryOrder != nil {
            var upright = asset
            upright.filmAnalysis = analysis
            upright.adoptScanFirst(aspect: aspect)
            analysis = upright.filmAnalysis ?? analysis
        }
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
            .init(.localAdjustments),
            coalescing: "local|\(selectedAssetID)|\(selectedLocalAdjustmentID)|\(control)", changing: photoInView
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
            && components == other.components && inverted == other.inverted && amount == other.amount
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
        if spatialEditingMode == .radialMask, let kind = selectedPart?.kind, kind == .luminance || kind == .color {
            Task { await sampleMask(at: display) }
            return
        }
        if spatialEditingMode == .greyPair { return placeGreyPoint(previewCoordinateMapper.sourcePoint(forDisplayPoint: display)) }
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

    /// The film frame on the photo as it is shown, top-left origin.
    var analysisGuideRect: NormalizedRect? {
        guard
            showFilmAnalysisOverlay,
            // Drawn on, and dragged against, this photo's own picture.
            previewShowsSelectedPhoto,
            spatialEditingMode != .crop,
            let asset = selectedAsset, asset.isConverted
        else { return nil }
        if renderedPreviewGeometry.order == .wholeScan {
            return uprightFrame.map { shown($0.framing.aperture, on: $0.asset) }
        }
        // Without the film edge the frame is the edge of the photo.
        guard !isEditingFilmAperture, asset.adjustments.preserveSprockets, let framing = selectedFraming else { return nil }
        let a = framing.aperture, w = framing.window
        guard w.width > 0, w.height > 0 else { return nil }
        return shown(NormalizedRect(x: (a.x - w.x) / w.width, y: (a.y - w.y) / w.height,
                                    width: a.width / w.width, height: a.height / w.height), on: asset)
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
        setManualAperture(shown: insets.aperture().verticallyFlipped(), from: start)
    }
}
