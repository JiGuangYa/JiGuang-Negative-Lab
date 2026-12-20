import Foundation
import JNLCore

// MARK: - Roll management and trash

package extension LibraryStore {
    var selectedFilmStockProfile: FilmStockProfile? {
        guard let name = selectedAssetRoll?.filmStock else { return nil }
        return FilmStockProfileCatalog.profile(named: name)
    }

    var filmStockProfiles: [FilmStockProfile] {
        StudioOptions.filmStocks
    }

    func setRAWOrientationPolicy(_ policy: RAWOrientationPolicy, for rollID: UUID) {
        guard let index = rolls.firstIndex(where: { $0.id == rollID }) else { return }
        guard rolls[index].resolvedRAWOrientationPolicy != policy else {
            lastRAWPolicy = policy
            return
        }
        guard registerUndo("更改本卷 RAW 方向", remembersRAWPolicy: true) else { return }
        let active = selectedAssetRoll?.id == rollID && selectedAsset?.rawSourceOrientation == .sensor
            && selectedAsset?.rawEXIFOrientation != 1
        rolls[index].setRAWOrientationPolicy(policy)
        lastRAWPolicy = policy
        if active {
            invalidatePreviewRendering()
            invalidateDensityReferenceSampling()
            invalidateWhiteBalanceSampling()
            isShowingOriginal = false
            isEditingFilmAperture = false
            finishSpatialEditing(silent: true)
            syncActiveDevelopmentPreset()
        }
        saveLibrary()
        statusMessage = "“\(rolls[index].name)”的 RAW 已设为\(policy.title)"
        Task { [weak self] in
            guard let self else { return }
            if active, selectedAssetRoll?.id == rollID { await renderSelectedPreview() }
            await loadThumbnails()
        }
    }

    func setSelectedFilmStock(_ profileID: String) {
        guard
            let profile = FilmStockProfileCatalog.profile(id: profileID),
            let rollID = selectedAssetRoll?.id,
            let index = rolls.firstIndex(where: { $0.id == rollID })
        else { return }
        guard registerUndo("设置胶片型号") else { return }
        rolls[index].filmStock = profile.name
        saveLibrary()
        statusMessage = "“\(rolls[index].name)”已标记为 \(profile.name)"
    }

    /// Marks the roll's film as not specified, so exports stop naming one.
    func clearSelectedFilmStock() {
        guard
            let rollID = selectedAssetRoll?.id,
            let index = rolls.firstIndex(where: { $0.id == rollID }),
            !rolls[index].filmStock.isEmpty
        else { return }
        guard registerUndo("清除胶片型号") else { return }
        rolls[index].filmStock = ""
        saveLibrary()
        statusMessage = "胶片型号已设为未指定"
    }

    func applySelectedFilmStockRecommendation() {
        guard selectedSection != .trash, let profile = selectedFilmStockProfile else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        isShowingOriginal = false
        guard registerUndo("应用胶片型号建议") else { return }
        for id in ids {
            mutateAsset(id) { asset in
                let currentLookID = asset.adjustments.colorLookID
                asset.adjustments = asset.adjustments.applyingPreset(profile.recommendedAdjustments)
                asset.adjustments.colorLookID = currentLookID
                asset.isConverted = true
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            await renderSelectedPreview()
            statusMessage = ids.count > 1
                ? "已对 \(ids.count) 张应用 \(profile.name) 建议"
                : "已应用 \(profile.name) 建议"
        }
    }

    func moveSelectionToTrash() {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }

        guard registerUndo("移到回收站") else { return }
        for id in ids {
            mutateAsset(id) { $0.trashedAt = .now }
            thumbnails.removeValue(forKey: id)
        }
        saveLibrary()
        refreshCollectionSelection(completionMessage: "已将 \(ids.count) 张移到回收站")
    }

    func restoreSelectionFromTrash() {
        guard selectedSection == .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }

        guard registerUndo("从回收站恢复") else { return }
        for id in ids {
            mutateAsset(id) { $0.trashedAt = nil }
            thumbnails.removeValue(forKey: id)
        }
        saveLibrary()
        refreshCollectionSelection(completionMessage: "已恢复 \(ids.count) 张")
    }

    func emptyTrashWithConfirmation() {
        guard trashCount > 0, !isBatchRunning else { return }

        platform.prompt(.init(
            kind: .emptyTrash,
            title: "清空回收站？",
            message: "这会从 JNL 图库中移除 \(trashCount) 条记录，但不会删除磁盘上的原始照片。",
            accept: "从图库移除",
            warning: true
        )) { [weak self] input in
            guard let self, input != nil else { return }

            let removedIDs = Set(allAssets.filter { $0.trashedAt != nil }.map(\.id))
            guard registerUndo("清空回收站") else { return }
            for rollIndex in rolls.indices {
                rolls[rollIndex].assets.removeAll { removedIDs.contains($0.id) }
            }
            thumbnails = thumbnails.filter { !removedIDs.contains($0.key) }
            saveLibrary()
            Task { [weak self] in
                await self?.selectSection(.trash)
                self?.statusMessage = "回收站已清空，原片未删除"
            }
        }
    }

    func renameRollWithPrompt(_ id: UUID) {
        guard !refuseDuringBatch("重命名胶卷") else { return }
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { return }

        platform.prompt(.init(
            kind: .renameRoll,
            title: "重命名胶卷",
            message: "只修改 JNL 中的名称，不会重命名磁盘文件夹。",
            accept: "重命名",
            initialText: rolls[index].name
        )) { [weak self] input in
            guard let self, let input, !isBatchRunning, let index = rolls.firstIndex(where: { $0.id == id }) else { return }

            let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                showingError = "胶卷名称不能为空。"
                return
            }
            guard registerUndo("重命名胶卷") else { return }
            rolls[index].name = name
            saveLibrary()
            statusMessage = "胶卷已重命名为 \(name)"
        }
    }

    func removeRollWithConfirmation(_ id: UUID) {
        guard let index = rolls.firstIndex(where: { $0.id == id }), !isBatchRunning else { return }
        let roll = rolls[index]

        platform.prompt(.init(
            kind: .removeRoll,
            title: "从 JNL 中移除“\(roll.name)”？",
            message: "显影参数和图库记录会被移除，但磁盘上的 \(roll.assets.count) 张原片不会被删除。",
            accept: "从图库移除",
            warning: true
        )) { [weak self] input in
            guard let self, input != nil, !isBatchRunning, let index = rolls.firstIndex(of: roll) else { return }

            let removedIDs = Set(roll.assets.map(\.id))
            guard registerUndo("移除胶卷") else { return }
            rolls.remove(at: index)
            thumbnails = thumbnails.filter { !removedIDs.contains($0.key) }
            if selectedRollID == id {
                selectedRollID = rolls.first?.id
                selectedSection = .roll
            }
            saveLibrary()
            Task { [weak self] in
                guard let self else { return }
                if let selectedRollID {
                    await selectRoll(selectedRollID)
                } else {
                    selectedAssetID = nil
                    selectedAssetIDs.removeAll()
                    clearPreview(message: "图库为空，请导入一卷胶片")
                }
                statusMessage = "已从图库移除胶卷，原片未删除"
            }
        }
    }

    /// Moves the selection synchronously, so an immediate undo restores a
    /// selection the deferred render below will not overwrite.
    private func refreshCollectionSelection(completionMessage: String) {
        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        statusMessage = completionMessage
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            guard selectedAssetID == firstID else { return }
            if let firstID {
                await previewAfterLoading(firstID)
            } else {
                clearPreview(message: selectedSection == .trash ? "回收站为空" : "这个相簿暂时没有照片")
            }
            statusMessage = completionMessage
        }
    }
}

// MARK: - Whole-roll actions

package extension LibraryStore {
    /// Opens the roll, selects every visible photo and starts batch conversion.
    func convertRoll(_ id: UUID) async {
        guard !isBatchRunning else { return }
        clearLibraryFilter()
        await selectRoll(id)
        // The user may have opened another roll while this one loaded; the
        // action then no longer applies to what is on screen.
        guard isShowingRoll(id) else { return }
        selectAllVisible()
        startBatchConversion()
    }

    private func isShowingRoll(_ id: UUID) -> Bool {
        selectedSection == .roll && selectedRollID == id
    }

    /// Opens the roll, selects its developed, online photos and shows export
    /// settings. Undeveloped or offline frames are skipped and reported.
    func exportRoll(_ id: UUID) async {
        clearLibraryFilter()
        await selectRoll(id)
        guard isShowingRoll(id) else { return }
        let visible = filteredAssets
        let exportable = visible.filter { $0.isConverted && !isSourceMissing($0) }
        guard let first = exportable.first else {
            showingError = "这卷胶片还没有可导出的照片。请先批量去色罩，并确认原片在线。"
            return
        }
        await selectAsset(first.id)
        guard isShowingRoll(id) else { return }
        selectedAssetIDs = Set(exportable.map(\.id))
        let skipped = visible.count - exportable.count
        exportSelection()
        if skipped > 0 {
            statusMessage = "将导出 \(exportable.count) 张，已跳过 \(skipped) 张未去色罩或离线的照片"
        }
    }
}
