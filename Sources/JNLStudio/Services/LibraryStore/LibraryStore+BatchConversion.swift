import Foundation
import JNLCore

// MARK: - Batch conversion

package extension LibraryStore {
    /// Everything on screen, whatever is selected.
    var batchConversionCandidates: [FilmAsset] { convertible(batchScope) }

    private var batchScope: [FilmAsset] { selectedSection == .trash ? [] : filteredAssets.filter { !isStitchPart($0) } }

    private func convertible(_ photos: [FilmAsset]) -> [FilmAsset] {
        photos.filter { !$0.isDeveloped && !isSourceMissing($0) }
    }

    /// What "develop" leaves to do among several selected photos.
    internal var selectionToConvert: [FilmAsset] {
        hasMultipleSelection && selectedSection != .trash ? convertible(selectedAssets) : []
    }

    /// Negatives that are here, so there is something to develop or measure.
    internal var canConvertSelection: Bool {
        guard selectedSection != .trash, hasMultipleSelection ? !isBatchRunning : !isPhotoHeld() else { return false }
        return selectedAssets.contains { $0.isSlide != true && !isSourceMissing($0) }
    }

    /// The selection as one step. Finished photos are left alone.
    internal func convertSelection() {
        let photos = selectedAssets
        settleSources(of: photos)
        let pending = convertible(photos), done = photos.count(where: \.isConverted)
        if pending.isEmpty, done > 0 {
            statusNotice = StudioMessage("studio.allConverted", "所选照片都已去色罩")
            return
        }
        convert(photos, untouched: done == 0 ? .empty : StudioMessage("studio.skippedConverted", "，%@ 张早已去色罩，保持不变", done))
    }

    var isBatchRunning: Bool { batchState.isRunning }

    /// Converts these photos, or everything on screen. `completion`
    /// is not called when the batch was cancelled.
    func startBatchConversion(of photos: [FilmAsset]? = nil, completion: (@MainActor () -> Void)? = nil) {
        guard !batchState.isRunning else { return }
        settleSources(of: photos ?? batchScope)
        if let photos { convert(photos.map(\.id), completion: completion) } else { convert(batchScope, completion: completion) }
    }

    /// What can be done of these photos; the answer names the rest.
    private func convert(_ photos: [FilmAsset], untouched: StudioMessage = .empty, completion: (@MainActor () -> Void)? = nil) {
        let slides = photos.count { $0.isSlide == true }, pending = convertible(photos)
        let skipped = untouched + (slides == 0 ? .empty : StudioMessage("studio.skippedSlides", "，跳过 %@ 张反转片", slides))
        guard !pending.isEmpty else {
            statusNotice = StudioMessage("studio.nonePending", "当前范围没有待处理负片") + skipped
            return
        }
        convert(pending.map(\.id), offline: photos.filter { !$0.isDeveloped && isSourceMissing($0) }, skipped: skipped, completion: completion)
    }

    /// One step, for the batch and for another try at what it left behind.
    internal func convert(
        _ ids: [UUID], offline: [FilmAsset] = [], skipped: StudioMessage = .empty, completion: (@MainActor () -> Void)? = nil
    ) {
        guard !batchState.isRunning, !ids.isEmpty, registerUndo(.init(.batch)) else { return }
        startConversion(of: ids, offline: offline, skipped: skipped, completion: completion)
    }

    private func startConversion(
        of ids: [UUID], offline: [FilmAsset] = [], skipped: StudioMessage = .empty, completion: (@MainActor () -> Void)? = nil
    ) {
        batchFailures = nil
        isShowingBatchFailures = false
        batchState = BatchOperationState(kind: .conversion, total: ids.count, waiting: ids)
        batchLog.begin()
        isBatchUndone = false
        let photos = Set(ids)
        batchRolls = Set(rolls.filter { $0.assets.contains { photos.contains($0.id) } }.map(\.id))
        // Tools that are open on one of them would write to it.
        if isPhotoWaiting { finishSpatialEditing(silent: true); isEditingFilmAperture = false }
        statusNotice = StudioMessage("studio.batch", "正在批量分析 %@ 张负片…", ids.count)
        batchTask = Task { [weak self] in
            if await self?.runBatchConversion(ids: ids, offline: offline, skipped: skipped) == true { completion?() }
        }
    }

    /// Developed photos whose frame and film base are to be found afresh, one
    /// step like the batch. Hand-drawn frames and sampled points stay.
    internal func measureAgain(_ ids: [UUID]) {
        let left = leftAlone(of: ids), ids = changeable(ids, orSay: true)
        guard !batchState.isRunning, !ids.isEmpty, registerUndo("重新分析画幅与片基") else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.filmAnalysis?.densityStatistics = nil
                asset.adjustments.removeAutomaticBalance()
            }
        }
        if let selectedAssetID, ids.contains(selectedAssetID) { filmAnalysis?.densityStatistics = nil }
        startConversion(of: ids, skipped: left)
    }

    func cancelBatchOperation() {
        guard batchState.isRunning else { return }
        batchState.isCancelling = true
        batchTask?.cancel()
    }

    private func runBatchConversion(ids: [UUID], offline: [FilmAsset], skipped: StudioMessage) async -> Bool {
        let start = uptime()
        var failures = [BatchFailures.Photo]()
        var missingStep: String?
        /// As the batch left them.
        var converted: [UUID: FilmAdjustments] = [:]

        while !batchState.waiting.isEmpty {
            if Task.isCancelled { break }
            // Whoever looks at a photo wants to work on it.
            let id = selectedAssetID.flatMap { batchState.waiting.contains($0) ? $0 : nil } ?? batchState.waiting[0]
            defer { batchState.waiting.removeAll { $0 == id } }

            guard var asset = asset(withID: id) else { continue }
            asset.isConverted = true
            asset.isEdited = true
            asset.adjustments.negativeConversionMethod = .densityV1
            batchState.currentFilename = asset.filename

            do {
                let reference = renderedRollDensityReference(for: asset)
                let frame = try await pipeline.mounting(filmEdge(around: asset)) {
                    try await pipeline.thumbnailFrame(
                        for: asset,
                        colorLook: colorLook(for: asset),
                        flatFieldProfile: flatFieldProfile(for: asset),
                        rollDensityReference: reference, maxDimension: 240
                    )
                }
                if Task.isCancelled { break }
                if let step = frame.missingStep {
                    missingStep = missingStep ?? step
                    throw MissingStep(step: step)
                }
                recordingBatch([id]) {
                    mutateAsset(id) { storedAsset in
                        storedAsset.isConverted = true
                        storedAsset.isEdited = true
                        storedAsset.adjustments.negativeConversionMethod = .densityV1
                        storedAsset.filmAnalysis = frame.analysisToSave
                    }
                }
                converted[id] = self.asset(withID: id)?.adjustments
                // Debounced, so a long batch still writes rarely, but
                // quitting mid-batch keeps the frames already converted.
                saveLibrary()
                if let storedAsset = self.asset(withID: id) {
                    var renderedAsset = asset
                    renderedAsset.isConverted = true
                    renderedAsset.isEdited = true
                    renderedAsset.filmAnalysis = frame.analysisToSave
                    var rendered = thumbnailFingerprint(for: renderedAsset)
                    rendered.rollDensityReference = reference
                    if rendered == thumbnailFingerprint(for: storedAsset) {
                        cacheThumbnail(frame.image, for: storedAsset)
                    } else {
                        await loadThumbnail(for: storedAsset)
                    }
                }
            } catch {
                if error is CancellationError || Task.isCancelled { break }
                failures.append(.init(asset, (error as? MissingStep)?.notice ?? .failure(error)))
            }

            batchState.completed += 1
            batchState.failed = failures.count
            if id == selectedAssetID, ids.count > 1 { showConverted(id) }
        }

        // Every frame is measured now, so the roll can lend its white. Colours
        // set by hand meanwhile stay.
        var whites = 0
        if !isBatchUndone {
            let untouched = Set(converted.filter { id, adjustments in
                asset(withID: id).map { $0.adjustments.hasSameColour(as: adjustments) } == true
            }.keys)
            recordingBatch(untouched) {
                whites = takeRollWhites(for: untouched)
                balanceAutomatically(untouched)
            }
        }
        saveLibrary()
        let wasCancelled = Task.isCancelled || batchState.isCancelling
        let completed = batchState.completed
        batchState = .idle
        batchTask = nil
        // Never tried, but not done either.
        if !wasCancelled {
            failures += offline.map { .init($0, StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片")) }
        }
        batchFailures = BatchFailures(.conversion, failures)
        recordEvent(.converted)

        let completionMessage: StudioMessage
        if wasCancelled {
            completionMessage = StudioMessage("studio.cancelled", "已取消，已处理 %@ 张", completed)
                + (failures.isEmpty ? .empty : StudioMessage("studio.cancelledFailures", "，%@ 张失败", failures.count))
        } else if !failures.isEmpty {
            let reason = missingStep.map { StudioMessage("studio.batchMissing", "，无法应用%@，请恢复后重试", $0) } ?? .empty
            completionMessage = StudioMessage("studio.batchFailures", "批量处理完成，%@ 张失败", failures.count) + reason
        } else {
            completionMessage = StudioMessage("studio.converted", "已批量去色罩 %@ 张", completed)
        }

        if let selectedAssetID, ids.contains(selectedAssetID) {
            await renderSelectedPreview()
        }
        // Later frames can change the roll base used by earlier thumbnails.
        if !isBatchRunning { refreshCachedThumbnails() }
        statusNotice = completionMessage + (whites == 0 ? .empty : StudioMessage("studio.batchWhites", "，%@ 张没有白色，已按整卷校正", whites)) + skipped
        // The hand that stopped it is still here.
        if !wasCancelled { batchFinished(since: start, completed: converted.count, failed: failures.count) }
        return !wasCancelled
    }
}

private extension LibraryStore {
    /// The photo in view is ready to be worked on while the others follow.
    func showConverted(_ id: UUID) {
        guard let asset = asset(withID: id), asset.isConverted else { return }
        filmAnalysis = asset.filmAnalysis
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }
}

private extension FilmAdjustments {
    /// Whether nobody has changed what the end of a batch sets.
    func hasSameColour(as other: FilmAdjustments) -> Bool {
        densityCalibration == other.densityCalibration && neutralWhiteBalance == other.neutralWhiteBalance
            && paperResponse == other.paperResponse
            && temperature == other.temperature && tint == other.tint && exposure == other.exposure
            && contrast == other.contrast && toneCurve == other.toneCurve && colorGrading == other.colorGrading
    }
}

private struct MissingStep: Error {
    let step: String
    var notice: StudioMessage { StudioMessage("studio.batchStep", "无法应用%@，恢复后再重试", step) }
}
