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
        statusNotice = StudioMessage("studio.raw", "“%@”的 RAW 已设为%@", rolls[index].name, policy.title, keys: ["1": policy == .camera ? "studio.byCamera" : "studio.ignoreOrientation"])
        Task { [weak self] in
            guard let self else { return }
            if active, selectedAssetRoll?.id == rollID { await renderSelectedPreview() }
            await loadThumbnails()
        }
    }

    /// A single-field commit merges with the live roll, so rapidly tabbing
    /// between inputs never overwrites a change still in transit to the UI.
    func updateRollArchive(
        for rollID: UUID, filmCamera: String? = nil, filmLens: String? = nil,
        ratedISO: Int? = nil, rollNotes: String? = nil, field: RollArchiveField? = nil
    ) {
        guard !isLibraryWriteProtected, selectedSection != .trash,
              let index = rolls.firstIndex(where: { $0.id == rollID }) else { return }
        let roll = rolls[index]
        let updated = FilmRollArchive(
            filmCamera: field == nil || field == .filmCamera ? filmCamera : roll.filmCamera,
            filmLens: field == nil || field == .filmLens ? filmLens : roll.filmLens,
            ratedISO: field == nil || field == .ratedISO ? ratedISO : roll.ratedISO,
            rollNotes: field == nil || field == .rollNotes ? rollNotes : roll.rollNotes
        )
        guard updated != roll.archive, libraryWriter.canWrite(),
              registerUndo(L10n.catalogueTitle("studio.editRollArchive", fallback: "编辑胶卷拍摄档案")) else { return }
        rolls[index].archive = updated
        saveLibrary()
        statusNotice = StudioMessage("studio.rollArchive", L10n.catalogueTitle("studio.rollArchive", fallback: "已更新胶卷拍摄档案"))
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
        statusNotice = StudioMessage("studio.stock", "“%@”已标记为 %@", rolls[index].name, profile.name)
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
        statusNotice = StudioMessage("studio.unspecified", "胶片型号已设为未指定")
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
            statusNotice = ids.count > 1
                ? StudioMessage("studio.recommendations", "已对 %@ 张应用 %@ 建议", ids.count, profile.name)
                : StudioMessage("studio.recommendation", "已应用 %@ 建议", profile.name)
        }
    }

    func moveSelectionToTrash() {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        let next = neighbour(ofRemoved: Set(ids))

        guard registerUndo("移到回收站") else { return }
        for id in ids {
            mutateAsset(id) { $0.trashedAt = .now }
            thumbnails.removeValue(forKey: id)
        }
        saveLibrary()
        refreshCollectionSelection(completionMessage: StudioMessage("studio.trashed", "已将 %@ 张移到回收站", ids.count), selecting: next)
    }

    func restoreSelectionFromTrash() {
        guard selectedSection == .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        let next = neighbour(ofRemoved: Set(ids))

        guard registerUndo("从回收站恢复") else { return }
        for id in ids {
            mutateAsset(id) { $0.trashedAt = nil }
            thumbnails.removeValue(forKey: id)
        }
        saveLibrary()
        refreshCollectionSelection(completionMessage: StudioMessage("studio.restored", "已恢复 %@ 张", ids.count), selecting: next)
    }

    func emptyTrashWithConfirmation() {
        guard trashCount > 0, !isBatchRunning else { return }

        platform.prompt(.init(
            kind: .emptyTrash,
            title: StudioMessage("studio.empty", "清空回收站？"),
            message: StudioMessage("studio.emptyText", "这会从 JNL 图库中移除 %@ 条记录，但不会删除磁盘上的原始照片。", trashCount),
            accept: StudioMessage("studio.remove", "从图库移除"),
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
                self?.statusNotice = StudioMessage("studio.emptied", "回收站已清空，原片未删除")
            }
        }
    }

    func renameRollWithPrompt(_ id: UUID) {
        guard !refuseDuringBatch("重命名胶卷") else { return }
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { return }

        platform.prompt(.init(
            kind: .renameRoll,
            title: StudioMessage("studio.renameRoll", "重命名胶卷"),
            message: StudioMessage("studio.renameRollText", "只修改 JNL 中的名称，不会重命名磁盘文件夹。"),
            accept: StudioMessage("studio.rename", "重命名"),
            initialText: .literal(rolls[index].name)
        )) { [weak self] input in
            guard let self, let input, !isBatchRunning, let index = rolls.firstIndex(where: { $0.id == id }) else { return }

            let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                alert = StudioMessage("studio.emptyName", "胶卷名称不能为空。")
                return
            }
            guard registerUndo("重命名胶卷") else { return }
            rolls[index].name = name
            saveLibrary()
            statusNotice = StudioMessage("studio.renamed", "胶卷已重命名为 %@", name)
        }
    }

    func removeRollWithConfirmation(_ id: UUID) {
        guard let index = rolls.firstIndex(where: { $0.id == id }), !isBatchRunning else { return }
        let roll = rolls[index]

        platform.prompt(.init(
            kind: .removeRoll,
            title: StudioMessage("studio.removeRoll", "从 JNL 中移除“%@”？", roll.name),
            message: StudioMessage("studio.removeRollText", "显影参数和图库记录会被移除，但磁盘上的 %@ 张原片不会被删除。", roll.assets.count),
            accept: StudioMessage("studio.remove", "从图库移除"),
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
                    clearPreview(message: StudioMessage("studio.noLibrary", "图库为空，请导入一卷胶片"))
                }
                statusNotice = StudioMessage("studio.removedRoll", "已从图库移除胶卷，原片未删除")
            }
        }
    }

    /// Moves the selection synchronously, so an immediate undo restores a
    /// selection the deferred render below will not overwrite.
    /// Culling goes on where it was: with the next photo that stays, or the
    /// one before at the end of the roll.
    func neighbour(ofRemoved ids: Set<UUID>) -> UUID? {
        let visible = filteredAssets.map(\.id)
        guard let last = visible.lastIndex(where: { ids.contains($0) }) else { return nil }
        return visible[last...].first { !ids.contains($0) } ?? visible[..<last].last { !ids.contains($0) }
    }

    private func refreshCollectionSelection(completionMessage: StudioMessage, selecting id: UUID? = nil) {
        let visible = filteredAssets.map(\.id)
        let firstID = id.flatMap { visible.contains($0) ? $0 : nil } ?? visible.first
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        statusNotice = completionMessage
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            guard selectedAssetID == firstID else { return }
            if let firstID {
                await previewAfterLoading(firstID)
            } else {
                clearPreview(message: selectedSection == .trash ? StudioMessage("studio.emptyBin", "回收站为空") : StudioMessage("studio.emptyAlbum", "这个相簿暂时没有照片"))
            }
            statusNotice = completionMessage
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
            alert = StudioMessage("studio.noExports", "这卷胶片还没有可导出的照片。请先批量去色罩，并确认原片在线。")
            return
        }
        await selectAsset(first.id)
        guard isShowingRoll(id) else { return }
        selectedAssetIDs = Set(exportable.map(\.id))
        let skipped = visible.count - exportable.count
        exportSelection()
        if skipped > 0 {
            statusNotice = StudioMessage("studio.skipped", "将导出 %@ 张，已跳过 %@ 张未去色罩或离线的照片", exportable.count, skipped)
        }
    }
}
