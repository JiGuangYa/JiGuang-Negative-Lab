import Foundation

// MARK: - Batch conversion

package extension LibraryStore {
    var batchConversionCandidates: [FilmAsset] {
        guard selectedSection != .trash else { return [] }
        if hasMultipleSelection {
            return selectedAssets.filter { !$0.isConverted && !isSourceMissing($0) }
        }
        return filteredAssets.filter { !$0.isConverted && !isSourceMissing($0) }
    }

    var isBatchRunning: Bool { batchState.isRunning }

    /// Converts these photos, or what the selection offers. `completion`
    /// is not called when the batch was cancelled.
    func startBatchConversion(of photos: [FilmAsset]? = nil, completion: (@MainActor () -> Void)? = nil) {
        guard !batchState.isRunning else { return }
        let assets = photos ?? batchConversionCandidates
        guard !assets.isEmpty else {
            statusNotice = StudioMessage("studio.nonePending", "当前范围没有待处理负片")
            return
        }

        let ids = assets.map(\.id)
        guard registerUndo("批量去色罩") else { return }
        batchState = BatchOperationState(kind: .conversion, total: ids.count)
        statusNotice = StudioMessage("studio.batch", "正在批量分析 %@ 张负片…", ids.count)
        batchTask = Task { [weak self] in
            if await self?.runBatchConversion(ids: ids) == true { completion?() }
        }
    }

    func cancelBatchOperation() {
        guard batchState.isRunning else { return }
        batchState.isCancelling = true
        batchTask?.cancel()
    }

    private func runBatchConversion(ids: [UUID]) async -> Bool {
        var failures = 0
        var missingStep: String?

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
                    throw ImagePipelineError.missingRenderStep(step)
                }
                mutateAsset(id) { storedAsset in
                    storedAsset.isConverted = true
                    storedAsset.isEdited = true
                    storedAsset.adjustments.negativeConversionMethod = .densityV1
                    storedAsset.filmAnalysis = frame.analysisToSave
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
                failures += 1
            }

            batchState.completed = index + 1
            batchState.failed = failures
        }

        saveLibrary()
        let wasCancelled = Task.isCancelled || batchState.isCancelling
        let completed = batchState.completed
        batchState = .idle
        batchTask = nil
        recordEvent(.converted)

        let completionMessage: StudioMessage
        if wasCancelled {
            completionMessage = StudioMessage("studio.cancelled", "已取消，已处理 %@ 张", completed)
        } else if failures > 0 {
            let reason = missingStep.map { StudioMessage("studio.batchMissing", "，无法应用%@，请恢复后重试", $0) } ?? .empty
            completionMessage = StudioMessage("studio.batchFailures", "批量处理完成，%@ 张失败", failures) + reason
        } else {
            completionMessage = StudioMessage("studio.converted", "已批量去色罩 %@ 张", completed)
        }

        if let selectedAssetID, ids.contains(selectedAssetID) {
            await renderSelectedPreview()
        }
        // Later frames can change the roll base used by earlier thumbnails.
        if !isBatchRunning { refreshCachedThumbnails() }
        statusNotice = completionMessage
        return !wasCancelled
    }
}
