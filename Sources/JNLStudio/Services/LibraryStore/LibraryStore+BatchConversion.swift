import Foundation

// MARK: - Batch conversion

package extension LibraryStore {
    var batchConversionCandidates: [FilmAsset] {
        batchScope.filter { !$0.isDeveloped && !isSourceMissing($0) }
    }

    private var batchScope: [FilmAsset] {
        selectedSection == .trash ? [] : hasMultipleSelection ? selectedAssets : filteredAssets
    }

    var isBatchRunning: Bool { batchState.isRunning }

    /// Converts these photos, or what the selection offers. `completion`
    /// is not called when the batch was cancelled.
    func startBatchConversion(of photos: [FilmAsset]? = nil, completion: (@MainActor () -> Void)? = nil) {
        guard !batchState.isRunning else { return }
        settleSources(of: photos ?? batchScope)
        let assets = photos ?? batchConversionCandidates
        let slides = photos == nil ? batchScope.count { $0.isSlide == true } : 0
        let skipped = slides == 0 ? StudioMessage.empty : StudioMessage("studio.skippedSlides", "，跳过 %@ 张反转片", slides)
        guard !assets.isEmpty else {
            statusNotice = StudioMessage("studio.nonePending", "当前范围没有待处理负片") + skipped
            return
        }

        let offline = photos == nil ? batchScope.filter { !$0.isDeveloped && isSourceMissing($0) } : []
        convert(assets.map(\.id), offline: offline, skipped: skipped, completion: completion)
    }

    /// One step, for the batch and for another try at what it left behind.
    internal func convert(
        _ ids: [UUID], offline: [FilmAsset] = [], skipped: StudioMessage = .empty, completion: (@MainActor () -> Void)? = nil
    ) {
        guard !batchState.isRunning, !ids.isEmpty, registerUndo("批量去色罩") else { return }
        startConversion(of: ids, offline: offline, skipped: skipped, completion: completion)
    }

    private func startConversion(
        of ids: [UUID], offline: [FilmAsset] = [], skipped: StudioMessage = .empty, completion: (@MainActor () -> Void)? = nil
    ) {
        batchFailures = nil
        isShowingBatchFailures = false
        batchState = BatchOperationState(kind: .conversion, total: ids.count)
        statusNotice = StudioMessage("studio.batch", "正在批量分析 %@ 张负片…", ids.count)
        batchTask = Task { [weak self] in
            if await self?.runBatchConversion(ids: ids, offline: offline, skipped: skipped) == true { completion?() }
        }
    }

    /// Developed photos whose frame and film base are to be found afresh, one
    /// step like the batch. Hand-drawn frames and sampled points stay.
    internal func measureAgain(_ ids: [UUID]) {
        guard !batchState.isRunning, registerUndo("重新分析画幅与片基") else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.filmAnalysis?.densityStatistics = nil
                asset.adjustments.densityCalibration = asset.adjustments.densityCalibration?.withoutRollWhite
            }
        }
        if let selectedAssetID, ids.contains(selectedAssetID) { filmAnalysis?.densityStatistics = nil }
        startConversion(of: ids)
    }

    func cancelBatchOperation() {
        guard batchState.isRunning else { return }
        batchState.isCancelling = true
        batchTask?.cancel()
    }

    private func runBatchConversion(ids: [UUID], offline: [FilmAsset], skipped: StudioMessage) async -> Bool {
        var failures = [BatchFailures.Photo]()
        var missingStep: String?
        var converted = Set<UUID>()

        for (index, id) in ids.enumerated() {
            if Task.isCancelled { break }

            guard var asset = asset(withID: id) else { continue }
            asset.isConverted = true
            asset.isEdited = true
            asset.adjustments.negativeConversionMethod = .densityV1
            batchState.currentFilename = asset.filename

            do {
                let frame = try await pipeline.thumbnailFrame(
                    for: asset,
                    colorLook: colorLook(for: asset),
                    flatFieldProfile: flatFieldProfile(for: asset),
                    rollDensityReference: renderedRollDensityReference(for: asset), maxDimension: 240
                )
                if Task.isCancelled { break }
                if let step = frame.missingStep {
                    missingStep = missingStep ?? step
                    throw MissingStep(step: step)
                }
                mutateAsset(id) { storedAsset in
                    storedAsset.isConverted = true
                    storedAsset.isEdited = true
                    storedAsset.adjustments.negativeConversionMethod = .densityV1
                    storedAsset.filmAnalysis = frame.analysisToSave
                    converted.insert(id)
                }
                // Debounced, so a long batch still writes rarely, but
                // quitting mid-batch keeps the frames already converted.
                saveLibrary()
                if let storedAsset = self.asset(withID: id) {
                    var renderedAsset = asset
                    renderedAsset.isConverted = true
                    renderedAsset.isEdited = true
                    renderedAsset.filmAnalysis = frame.analysisToSave
                    if thumbnailFingerprint(for: renderedAsset) == thumbnailFingerprint(for: storedAsset) {
                        cacheThumbnail(frame.image, for: storedAsset)
                    } else {
                        await loadThumbnail(for: storedAsset)
                    }
                }
            } catch {
                if error is CancellationError || Task.isCancelled { break }
                failures.append(.init(asset, (error as? MissingStep)?.notice ?? .failure(error)))
            }

            batchState.completed = index + 1
            batchState.failed = failures.count
        }

        // Every frame is measured now, so the roll can lend its white.
        let whites = takeRollWhites(for: converted)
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
        if !wasCancelled { platform.requestAttentionIfInactive() }
        return !wasCancelled
    }
}

private struct MissingStep: Error {
    let step: String
    var notice: StudioMessage { StudioMessage("studio.batchStep", "无法应用%@，恢复后再重试", step) }
}
