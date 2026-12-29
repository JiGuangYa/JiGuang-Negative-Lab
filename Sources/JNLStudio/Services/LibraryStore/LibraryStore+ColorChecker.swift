import Foundation
import JNLCore

// MARK: - ColorChecker calibration

package extension LibraryStore {
    /// A centered placement that roughly matches a chart filling a third of
    /// the frame; the user drags each handle onto its patch.
    static let defaultColorCheckerCorners = [
        NormalizedPoint(x: 0.30, y: 0.32),
        NormalizedPoint(x: 0.70, y: 0.32),
        NormalizedPoint(x: 0.70, y: 0.66),
        NormalizedPoint(x: 0.30, y: 0.66)
    ]

    var canCalibrateColorChecker: Bool {
        guard let asset = selectedAsset else { return false }
        return asset.isConverted
            && asset.adjustments.resolvedNegativeConversionMethod == .densityV1
            && selectedSection != .trash
            && previewImage != nil
            && !isCalibratingColorChecker
    }

    func beginColorCheckerCalibration() {
        guard canCalibrateColorChecker else { return }
        guard !refuseHeld() else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        refreshPreviewIfGeometryStale()
        selectedLocalAdjustmentID = nil
        if colorCheckerCorners.count != 4 {
            colorCheckerCorners = Self.defaultColorCheckerCorners
        }
        spatialEditingMode = .colorChecker
        statusNotice = StudioMessage("studio.chart", "把四个角对准色卡 1、6、24、19 号色块中心，然后点“校准”")
    }

    /// Turns the handle assignment by a quarter, for charts photographed
    /// sideways or upside down.
    func rotateColorCheckerCorners() {
        guard colorCheckerCorners.count == 4 else { return }
        let corners = colorCheckerCorners
        colorCheckerCorners = [corners[3], corners[0], corners[1], corners[2]]
    }

    /// Samples the 24 patches under the handles from the linear scan and
    /// stores the fitted calibration on the selected frame.
    func applyColorCheckerCalibration() {
        guard spatialEditingMode == .colorChecker,
              previewShowsSelectedPhoto,
              let asset = selectedAsset,
              colorCheckerCorners.count == 4,
              !isCalibratingColorChecker else { return }
        let displayCenters = ColorChecker.patchCenters(corners: colorCheckerCorners)
        guard displayCenters.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else {
            alert = StudioMessage("studio.chartOutside", "有色块超出了画面，请把四个角都放在画面内对应色块的中心")
            return
        }
        let mapper = previewCoordinateMapper
        let sourceCenters = displayCenters.map { mapper.sourcePoint(forDisplayPoint: $0) }
        let flatField = flatFieldProfile(for: asset)
        let flatFieldRevision = flatField?.effectiveRenderRevision
        guard previewMissingStep == nil, let source = previewAnalysisSource,
              let analysis = filmAnalysis, analysis.densityStatistics != nil,
              analysis.sourceFlatFieldRevision == flatFieldRevision else {
            alert = .failure(ImagePipelineError.colorCheckerPreviewChanged)
            return
        }
        guard let anchors = colorChartAnchors(for: asset, analysis: analysis) else {
            alert = Self.colorCheckerMessage(for: ColorCheckerCalibrationError.invalidSamples)
            return
        }
        let grade = asset.adjustments.gamma
        colorCheckerTask?.cancel()
        colorCheckerGeneration &+= 1
        let generation = colorCheckerGeneration
        isCalibratingColorChecker = true
        statusNotice = StudioMessage("studio.readingChart", "正在读取色卡 24 个色块…")
        let pipeline = pipeline
        colorCheckerTask = Task { [weak self] in
            do {
                let sampled = try await pipeline.sampleLinearPatches(
                    for: asset,
                    at: sourceCenters,
                    matching: source,
                    flatFieldProfile: flatField, spacingFraction: 0.22, maxDimension: 2_400
                )
                guard sampled.flatFieldRevision == analysis.sourceFlatFieldRevision else {
                    throw ImagePipelineError.colorCheckerPreviewChanged
                }
                // About a thousand renders of 24 patches: keep it off the
                // main actor.
                let result = try await Task.detached(priority: .userInitiated) {
                    try ColorCheckerCalibrator.solve(
                        patchSignals: sampled.samples,
                        base: anchors.baseLinear,
                        dense: anchors.denseLinear,
                        grade: grade,
                        sourceAssetID: asset.id
                    )
                }.value
                guard let self, generation == colorCheckerGeneration else { return }
                isCalibratingColorChecker = false
                guard !Task.isCancelled,
                      spatialEditingMode == .colorChecker,
                      selectedAssetID == asset.id, let current = selectedAsset
                else { return }
                guard previewAnalysisSource == source, PreviewSourceIdentity(current) == source,
                      previewMissingStep == nil, filmAnalysis == analysis,
                      flatFieldProfile(for: current)?.effectiveRenderRevision == sampled.flatFieldRevision else {
                    throw ImagePipelineError.colorCheckerPreviewChanged
                }
                storeColorChart(result, for: asset.id)
                spatialEditingMode = .none
            } catch {
                guard let self, generation == colorCheckerGeneration else { return }
                isCalibratingColorChecker = false
                guard !(error is CancellationError), !Task.isCancelled, selectedAssetID == asset.id,
                      selectedAsset?.url == asset.url else { return }
                alert = Self.colorCheckerMessage(for: error)
                statusNotice = StudioMessage("studio.noChart", "色卡校准未应用")
            }
        }
    }

    /// The Dmin/Dmax anchors a chart is fitted against: the frame's own,
    /// ignoring any existing chart calibration.
    private func colorChartAnchors(for asset: FilmAsset, analysis: FilmAnalysis) -> DensityDevelopmentProfile? {
        guard analysis.sourceFlatFieldRevision == flatFieldProfile(for: asset)?.effectiveRenderRevision else { return nil }
        var calibration = asset.adjustments.densityCalibration?.settingColorChart(matrix: nil, channelSlope: nil, strength: nil, fit: nil)
        calibration?.setHeadroom(nil)
        let anchors = DensityDevelopmentProfile(
            analysis: analysis,
            calibration: calibration,
            sourceFlatFieldRevision: analysis.sourceFlatFieldRevision,
            rollReference: rollDensityReference(for: asset)
        )
        return anchors.isValid ? anchors : nil
    }

    /// Solves and stores the calibration for `id` from 24 linear samples in
    /// chart order. Dmin/Dmax stay automatic or manual as they were.
    func applyColorCheckerSamples(_ samples: [RGBValue], to id: FilmAsset.ID) throws {
        guard let asset = asset(withID: id),
              let analysis = (id == selectedAssetID ? filmAnalysis : nil) ?? asset.filmAnalysis,
              let anchors = colorChartAnchors(for: asset, analysis: analysis) else {
            throw ColorCheckerCalibrationError.invalidSamples
        }
        let result = try ColorCheckerCalibrator.solve(
            patchSignals: samples,
            base: anchors.baseLinear,
            dense: anchors.denseLinear,
            grade: asset.adjustments.gamma,
            sourceAssetID: id
        )
        storeColorChart(result, for: id)
    }

    private func storeColorChart(_ result: ColorCheckerCalibrator.Result, for id: FilmAsset.ID) {
        guard registerUndo(.init(.colorChecker), changing: [id]) else { return }
        mutateAsset(id) { stored in
            stored.adjustments.negativeConversionMethod = .densityV1
            // The chart settles the colour better than the roll can.
            if stored.adjustments.neutralWhiteBalance?.isAutomatic == true { stored.adjustments.neutralWhiteBalance = nil }
            stored.adjustments.densityCalibration = (stored.adjustments.densityCalibration ?? DensityCalibration())
                .settingColorChart(
                    matrix: result.matrix,
                    channelSlope: result.channelSlope,
                    strength: 1,
                    fit: result.fit
                )
            stored.isEdited = true
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        schedulePreviewRender()
        let before = String(format: "%.1f", result.fit.uncalibratedMeanDeltaE)
        let after = String(format: "%.1f", result.fit.meanDeltaE)
        statusNotice = StudioMessage("studio.calibrated", "色卡校准完成：平均色差 ΔE %@ → %@", before, after)
    }

    func setColorChartStrength(_ value: Double) {
        guard let calibration = selectedAsset?.adjustments.densityCalibration,
              calibration.hasColorChartCalibration else { return }
        let rounded = (min(1, max(0, value.isFinite ? value : 1)) * 100).rounded() / 100
        updateAdjustment(
            \.densityCalibration,
            calibration.settingColorChart(
                matrix: calibration.crosstalkMatrix,
                channelSlope: calibration.channelSlope,
                strength: rounded,
                fit: calibration.colorChart
            ),
            actionName: "色卡校准强度"
        )
    }

    func clearColorChartCalibration() {
        guard let asset = selectedAsset,
              let calibration = asset.adjustments.densityCalibration,
              calibration.hasColorChartCalibration else { return }
        guard registerUndo("清除色卡校准", changing: photoInView) else { return }
        let cleared = calibration.settingColorChart(matrix: nil, channelSlope: nil, strength: nil, fit: nil)
        mutateSelectedAsset { stored in
            stored.adjustments.densityCalibration = cleared.isEmpty ? nil : cleared
            stored.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
        statusNotice = StudioMessage("studio.removedChart", "已清除色卡校准")
    }

    /// Copies only the chart calibration to every frame of the roll; each
    /// frame keeps its own Dmin/Dmax references.
    func synchronizeColorChartToCurrentRoll() {
        guard let source = selectedAsset,
              let calibration = source.adjustments.densityCalibration,
              calibration.hasColorChartCalibration,
              let rollIndex = rolls.firstIndex(where: { $0.assets.contains(where: { $0.id == source.id }) })
        else { return }
        let ids = changeable(rolls[rollIndex].assets.map(\.id).filter { $0 != source.id })
        guard !ids.isEmpty, registerUndo(.init(.syncChart), changing: ids) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.adjustments.negativeConversionMethod = .densityV1
                asset.adjustments.densityCalibration = (asset.adjustments.densityCalibration ?? DensityCalibration())
                    .settingColorChart(
                        matrix: calibration.crosstalkMatrix,
                        channelSlope: calibration.channelSlope,
                        strength: calibration.crosstalkStrength,
                        fit: calibration.colorChart
                    )
                asset.isEdited = true
            }
        }
        saveLibrary()
        Task { [weak self] in await self?.loadThumbnails() }
        statusNotice = StudioMessage("studio.syncedChart", "已将色卡校准同步到本卷 %@ 张（同一胶片、灯源与相机）", ids.count + 1) + leftAlone(of: rolls[rollIndex].assets.map(\.id))
    }

    static func colorCheckerMessage(for error: Error) -> StudioMessage {
        switch error as? ColorCheckerCalibrationError {
        case .invalidSamples:
            return StudioMessage("studio.chartInvalid", "色块读数无效：请确认照片已去色罩、色卡完整位于画面内")
        case .grayRampReversed:
            return StudioMessage("studio.chartReversed", "白色与黑色色块对调了：请把 19 号角放在白色块、24 号角放在黑色块上")
        case .grayRampNotMonotonic:
            return StudioMessage("studio.chartRamp", "灰阶色块读数不连续：四个角可能没有对准色块中心，或色卡方向不对（可点旋转按钮）")
        case .insufficientContrast:
            return StudioMessage("studio.chartContrast", "色卡反差太低，无法校准：请检查该帧是否严重过曝或欠曝")
        case .poorFit:
            return StudioMessage("studio.chartFit", "校准没有改善色彩：请检查四个角是否对准、色卡是否被遮挡或反光")
        case nil:
            return .failure(error)
        }
    }
}
