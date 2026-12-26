import Foundation
import JNLCore

/// The open two-point tool. Never saved: it writes ordinary curves.
package struct GreyPairSession: Equatable, Sendable {
    /// On the scan, like every sample. At most two.
    package fileprivate(set) var points: [NormalizedPoint] = []
    package fileprivate(set) var solution: TwoPointNeutral?
    package fileprivate(set) var refusal: TwoPointNeutral.Refusal?
    package fileprivate(set) var isMeasuring = false
    /// Which of the points is the dark one, once both are measured.
    package fileprivate(set) var darkIndex: Int?
    /// The point set or moved last. The arrow keys move it on.
    package fileprivate(set) var activeIndex = 0

    let assetID: UUID
    /// The curves before the tool.
    let original: ToneCurve
    /// The step for undo that the tool made. Later moves belong to it.
    fileprivate var step: Int?
}

/// The picture the curves receive, and the settings it was made with.
struct GreyPairInput: Sendable {
    let raster: PrintRaster
    let adjustments: FilmAdjustments
    let mapper: PreviewCoordinateMapper
}

package extension LibraryStore {
    var greyPairRefusal: StudioMessage? {
        guard let asset = selectedAsset else { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if let hold = photoHold() { return hold }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        if isSourceMissing(asset) { return StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") }
        if !asset.isDeveloped { return StudioMessage("studio.convertFirst", "先为这张底片去色罩") }
        if asset.adjustments.activeMonochrome != nil { return StudioMessage("studio.greyMono", "黑白照片没有偏色，不需要校灰") }
        if asset.adjustments.pausedSections?.contains(.curve) == true { return StudioMessage("studio.greyPaused", "色调曲线已暂停，先恢复再校灰") }
        return nil
    }

    func beginGreyPair() {
        if let refusal = greyPairRefusal {
            statusNotice = refusal
            return
        }
        guard let asset = selectedAsset else { return }
        if spatialEditingMode == .greyPair { return finishSpatialEditing() }
        let curve = asset.adjustments.toneCurve ?? ToneCurve()
        guard ![curve.red, curve.green, curve.blue].allSatisfy(ToneCurve.isLine) else { return openGreyPair() }
        platform.prompt(.init(
            kind: .replaceChannelCurves,
            title: StudioMessage("studio.greyReplace", "替换红、绿、蓝曲线？"),
            message: StudioMessage("studio.greyReplaceText", "这张照片已有单独的通道曲线，两点校灰会重新设定它们。RGB 曲线不变。"),
            accept: StudioMessage("studio.greyReplaceAccept", "替换")
        )) { [weak self] input in
            guard let self, input != nil, selectedAssetID == asset.id, greyPairRefusal == nil else { return }
            openGreyPair()
        }
    }

    private func openGreyPair() {
        guard let asset = selectedAsset else { return }
        finishSpatialEditing(silent: true)
        endDensitometer()
        curveTool = nil
        isShowingOriginal = false
        isEditingFilmAperture = false
        refreshPreviewIfGeometryStale()
        greyPair = GreyPairSession(assetID: asset.id, original: asset.adjustments.toneCurve ?? ToneCurve())
        spatialEditingMode = .greyPair
        loadGreyPairInput()
    }

    /// Called when the tool closes, however that happens.
    internal func closeGreyPair() {
        greyPairTask?.cancel()
        greyPairTask = nil
        greyPairInput = nil
        greyPair = nil
    }

    // MARK: Points

    /// The first two clicks set the points, the next ones move the nearest.
    func placeGreyPoint(_ point: NormalizedPoint) {
        guard let session = greyPair else { return }
        guard isOnFrame(point) else {
            statusNotice = StudioMessage("studio.greyInside", "请在画面以内点选")
            return
        }
        if session.points.count < 2 {
            greyPair?.points.append(point)
            greyPair?.activeIndex = session.points.count
            solveGreyPair()
        } else {
            func distance(_ index: Int) -> Double { hypot(session.points[index].x - point.x, session.points[index].y - point.y) }
            moveGreyPoint(distance(0) <= distance(1) ? 0 : 1, to: point)
        }
    }

    func moveGreyPoint(_ index: Int, to point: NormalizedPoint) {
        guard let session = greyPair, session.points.indices.contains(index), session.points[index] != point, isOnFrame(point) else { return }
        greyPair?.points[index] = point
        greyPair?.activeIndex = index
        solveGreyPair()
    }

    /// By shares of the picture, as it is shown.
    func nudgeGreyPoint(dx: Double, dy: Double) {
        guard let session = greyPair, session.points.indices.contains(session.activeIndex), dx.isFinite, dy.isFinite else { return }
        let mapper = previewCoordinateMapper, point = mapper.displayPoint(forSourcePoint: session.points[session.activeIndex])
        moveGreyPoint(session.activeIndex, to: mapper.sourcePoint(forDisplayPoint: NormalizedPoint(x: point.x + dx, y: point.y + dy).clamped()))
    }

    private func isOnFrame(_ point: NormalizedPoint) -> Bool {
        point.x.isFinite && point.y.isFinite && selectedFraming?.showsPoint(point) == true
    }

    // MARK: Solving

    /// Everything the picture before the curves depends on.
    private func curveInput(of asset: FilmAsset) -> FilmAsset {
        var asset = asset
        asset.adjustments.toneCurve = nil
        return asset
    }

    /// Rendered once, so that dragging a point answers at once.
    private func loadGreyPairInput() {
        guard let session = greyPair, let selected = selectedAsset, selected.id == session.assetID else { return }
        greyPairTask?.cancel()
        greyPairInput = nil
        greyPair?.isMeasuring = true
        let asset = curveInput(of: selected), engine = pipeline
        greyPairTask = Task { [weak self] in
            guard let self else { return }
            let frame = try? await engine.preview(
                for: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
                rollDensityReference: renderedRollDensityReference(for: asset),
                maxDimension: PreviewQuality.current(in: platform.defaults).maxDimension, forceAnalysis: false
            )
            let raster = await Task.detached(priority: .userInitiated) {
                frame.flatMap { $0.missingStep == nil ? try? engine.raster($0.image) : nil }
            }.value
            guard !Task.isCancelled, greyPair?.assetID == asset.id else { return }
            greyPair?.isMeasuring = false
            guard let raster else {
                statusNotice = StudioMessage("studio.greyFailed", "无法读取这张照片，未能校灰")
                finishSpatialEditing(silent: true)
                return
            }
            await awaitPreview()
            guard !Task.isCancelled, greyPair?.assetID == asset.id else { return }
            greyPairInput = GreyPairInput(raster: raster, adjustments: asset.adjustments, mapper: previewCoordinateMapper)
            solveGreyPair()
        }
    }

    private func solveGreyPair() {
        guard let session = greyPair, session.points.count == 2, let asset = selectedAsset, asset.id == session.assetID else { return }
        guard let input = greyPairInput else {
            if !session.isMeasuring { loadGreyPairInput() }
            return
        }
        guard input.adjustments == curveInput(of: asset).adjustments else { return loadGreyPairInput() }
        let patches = session.points.map {
            TwoPointNeutral.Patch.measured(in: input.raster, at: input.mapper.displayPoint(forSourcePoint: $0))
        }
        greyPair?.darkIndex = patches[0].lightness <= patches[1].lightness ? 0 : 1
        do {
            let solution = try TwoPointNeutral(patches[0], patches[1])
            greyPair?.solution = solution
            greyPair?.refusal = nil
            setChannelCurves(solution.applied(to: toneCurve))
        } catch {
            greyPair?.solution = nil
            greyPair?.refusal = error
            // The picture never shows a correction that no longer holds.
            if session.step != nil { setChannelCurves(session.original) }
        }
    }

    /// All moves of the points are one step for undo.
    private func setChannelCurves(_ channels: ToneCurve) {
        guard let session = greyPair else { return }
        var curve = channels
        curve.master = toneCurve.master
        guard curve != toneCurve else { return }
        if session.step == nil || session.step != editPosition {
            guard registerUndo("两点校灰", changing: [session.assetID]) else { return }
            greyPair?.step = editPosition
        }
        isShowingOriginal = false
        mutateAsset(session.assetID) { asset in
            asset.adjustments.toneCurve = curve.isNeutral ? nil : curve
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    // MARK: Leaving

    /// Return keeps the curves; so does leaving for another tool.
    internal func keepGreyPair(silent: Bool) {
        guard let session = greyPair else { return }
        guard session.solution != nil else {
            // A refused pair leaves nothing behind, not even a step.
            if session.step != nil, !silent { return discardGreyPair() }
            closeGreyPair()
            if !silent { statusNotice = StudioMessage("studio.greyNothing", "未作两点校灰") }
            return
        }
        closeGreyPair()
        if !silent { statusNotice = StudioMessage("studio.greyKept", "两点校灰已保存到红、绿、蓝曲线") }
    }

    /// Esc: the photo looks as it did before the tool.
    func discardGreyPair() {
        guard let session = greyPair else { return }
        if let step = session.step, step == editPosition, undoManager?.canUndo == true {
            undoManager?.undo()
        } else if session.step != nil {
            setChannelCurves(session.original)
        }
        closeGreyPair()
        if spatialEditingMode == .greyPair { spatialEditingMode = .none }
        answer(StudioMessage("studio.greyDiscarded", "已放弃两点校灰"))
    }

    /// Other selected photos that can take the same curves.
    var greyPairTargets: [FilmAsset] {
        guard let session = greyPair, session.solution != nil else { return [] }
        return selectedAssets.filter {
            $0.id != session.assetID && !isHeld($0.id) && $0.isDeveloped && $0.trashedAt == nil && $0.adjustments.activeMonochrome == nil
        }
    }

    /// Copies the points and closes the tool. For photos of the same light.
    func applyGreyPairToSelection() {
        let targets = greyPairTargets
        guard !targets.isEmpty, let solution = greyPair?.solution, registerUndo("两点校灰应用到所选照片", changing: targets.map(\.id)) else { return }
        finishSpatialEditing(silent: true)
        for target in targets {
            mutateAsset(target.id) { asset in
                asset.adjustments.toneCurve = solution.applied(to: asset.adjustments.toneCurve ?? ToneCurve())
                asset.isEdited = true
            }
        }
        saveLibrary()
        scheduleSelectionThumbnails()
        answer(StudioMessage("studio.greyApplied", "已把两点校灰应用到 %@ 张", targets.count) + leftAlone(of: effectiveSelectionIDs))
    }

    // MARK: Words

    /// What to do next, what was corrected, or why nothing was.
    var greyPairSummary: String {
        func words(_ key: String, _ fallback: String, _ values: String...) -> String {
            var text = L10n.catalogueTitle(key, fallback: fallback)
            for value in values { if let place = text.range(of: "%@") { text.replaceSubrange(place, with: value) } }
            return text
        }
        guard let session = greyPair else { return "" }
        switch session.refusal {
        case .clipped: return words("grey.clipped", "有一处太暗或太亮，请换一处")
        case .tooClose: return words("grey.close", "两处的明暗太接近，请一处选暗、一处选亮")
        case .tooFar: return words("grey.far", "有一处偏色太重，不像是灰色")
        case nil: break
        }
        if let solution = session.solution {
            func part(_ key: String, _ fallback: String, _ reading: TwoPointNeutral.Reading) -> String {
                let before = Int(reading.before.rounded()), after = Int(reading.after.rounded())
                guard before > 0 else { return words(key + ".neutral", fallback + "已中性") }
                let cast = words("grey.cast." + reading.cast.rawValue, reading.cast.title)
                return words(key, fallback + "%@ %@ → %@", cast, String(before), String(after))
            }
            return part("grey.dark", "暗部", solution.dark) + words("grey.comma", "，") + part("grey.light", "亮部", solution.light)
        }
        switch session.points.count {
        case 0: return words("grey.first", "点选一处暗的和一处亮的灰色")
        case 1: return words("grey.second", "再点选另一处明暗不同的灰色")
        default: return words("grey.measuring", "正在测量…")
        }
    }
}

private extension TwoPointNeutral.Cast {
    var title: String {
        switch self {
        case .red: L10n.text("偏红")
        case .yellow: L10n.text("偏黄")
        case .green: L10n.text("偏绿")
        case .cyan: L10n.text("偏青")
        case .blue: L10n.text("偏蓝")
        case .magenta: L10n.text("偏洋红")
        }
    }
}
