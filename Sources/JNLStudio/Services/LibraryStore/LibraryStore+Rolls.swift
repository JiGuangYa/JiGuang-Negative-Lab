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
        let previous = rolls[index].resolvedRAWOrientationPolicy
        guard !refuseLocked(rolls[index].assets.filter { $0.defaultOrientation(for: previous) != $0.defaultOrientation(for: policy) }) else { return }
        guard registerUndo(.init(.rawPolicy), remembersRAWPolicy: true) else { return }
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
              registerUndo(.init("studio.editRollArchive", fallback: "编辑胶卷拍摄档案")) else { return }
        rolls[index].archive = updated
        saveLibrary()
        statusNotice = StudioMessage("studio.rollArchive", L10n.catalogueTitle("studio.rollArchive", fallback: "已更新胶卷拍摄档案"))
    }

    func setSelectedFilmStock(_ profileID: String) {
        guard let profile = FilmStockProfileCatalog.profile(id: profileID), let rollID = selectedAssetRoll?.id else { return }
        setFilmStock(profile.name, for: rollID)
    }

    /// Marks the roll's film as not specified, so exports stop naming one.
    func clearSelectedFilmStock() {
        guard let rollID = selectedAssetRoll?.id else { return }
        setFilmStock("", for: rollID)
    }

    func applySelectedFilmStockRecommendation() {
        guard selectedSection != .trash, let profile = recommendedFilmStockProfile else { return }
        let selected = effectiveSelectionIDs, ids = changeable(selected, orSay: true)
        guard !ids.isEmpty else { return }
        isShowingOriginal = false
        guard registerUndo(.init(.recommend), changing: ids) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                let currentLookID = asset.adjustments.colorLookID
                asset.takeLook(asset.adjustments.applyingPreset(profile.recommendedAdjustments))
                asset.adjustments.colorLookID = currentLookID
                asset.markDeveloped()
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        answer((selected.count > 1
            ? StudioMessage("studio.recommendations", "已对 %@ 张应用 %@ 建议", ids.count, profile.name)
            : StudioMessage("studio.recommendation", "已应用 %@ 建议", profile.name)) + leftAlone(of: selected))
    }

    func moveSelectionToTrash() {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        let next = neighbour(ofRemoved: Set(ids))

        guard registerUndo(.init(.trash)) else { return }
        // One moment for all: they are found together again.
        let now = Date.now
        for id in ids {
            mutateAsset(id) { $0.trashedAt = now }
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

        guard registerUndo(.init(.restore)) else { return }
        let back = takeFromTrash(Set(ids))
        saveLibrary()
        refreshCollectionSelection(completionMessage: StudioMessage("studio.restored", "已恢复 %@ 张", ids.count) + Self.returned(back), selecting: next)
    }

    /// Part of a step that is already recorded. A roll comes back with the
    /// first of its photos; returns the rolls that did.
    @discardableResult
    internal func takeFromTrash(_ ids: Set<UUID>) -> [FilmRoll] {
        guard !ids.isEmpty else { return [] }
        for id in ids {
            mutateAsset(id) { $0.trashedAt = nil }
            thumbnails.removeValue(forKey: id)
        }
        var back: [FilmRoll] = []
        for index in rolls.indices where rolls[index].removedAt != nil && rolls[index].assets.contains(where: { $0.trashedAt == nil }) {
            rolls[index].removedAt = nil
            back.append(rolls[index])
        }
        return back
    }

    private static func returned(_ rolls: [FilmRoll]) -> StudioMessage {
        switch rolls.count {
        case 0: .empty
        case 1: StudioMessage("studio.rollBack", "，胶卷“%@”也回到图库", rolls[0].name)
        default: StudioMessage("studio.rollsBack", "，%@ 卷胶卷也回到图库", rolls.count)
        }
    }

    internal func removedRolls(of photos: some Sequence<UUID>) -> [FilmRoll] {
        let homes = Set(photos.compactMap { location(of: $0)?.roll })
        return homes.sorted().map { rolls[$0] }.filter { $0.removedAt != nil }
    }

    /// The rolls of the selected photos, with what went to the trash along
    /// with them. Photos that lay there before stay.
    func restoreRollsOfSelection() {
        guard selectedSection == .trash, !isBatchRunning else { return }
        let returning = removedRolls(of: effectiveSelectionIDs)
        guard !returning.isEmpty else { return }
        let ids = Set(returning.flatMap { roll in roll.assets.filter { $0.trashedAt == roll.removedAt }.map(\.id) })
        let next = neighbour(ofRemoved: ids)
        guard registerUndo(.init("command.restoreRoll", fallback: "恢复胶卷")) else { return }
        takeFromTrash(ids)
        // Also a roll whose photos had all been in the trash before it.
        for index in rolls.indices where returning.contains(where: { $0.id == rolls[index].id }) { rolls[index].removedAt = nil }
        saveLibrary()
        refreshCollectionSelection(completionMessage: returning.count == 1
            ? StudioMessage("studio.restoredRoll", "已恢复胶卷“%@”和 %@ 张照片", returning[0].name, ids.count)
            : StudioMessage("studio.restoredRolls", "已恢复 %@ 卷胶卷和 %@ 张照片", returning.count, ids.count), selecting: next)
    }

    /// The photos in the trash that these files belong to. Of a file that was
    /// thrown away more than once, the last time counts.
    internal func photosInTrash(of files: Set<URL>) async -> Set<UUID> {
        let trashed = allAssets.filter { $0.trashedAt != nil }
        let urls = trashed.map(\.url), wanted = Array(files)
        let lookup = Task.detached(priority: .userInitiated) { ImportDuplicates.find(in: urls, originals: wanted) }
        let found = await withTaskCancellationHandler { await lookup.value } onCancel: { lookup.cancel() }
        guard !Task.isCancelled else { return [] }
        let photos = trashed.filter { found.contains($0.url) }
        let last = Dictionary(photos.map { ($0.url, $0.trashedAt!) }, uniquingKeysWith: max)
        return Set(photos.filter { last[$0.url]!.timeIntervalSince($0.trashedAt!) < 5 && asset(withID: $0.id)?.trashedAt != nil }.map(\.id))
    }

    /// An import that brought nothing but photos from the trash.
    internal func restoreDuplicates(_ ids: Set<UUID>) async {
        guard let first = sorted(allAssets.filter { ids.contains($0.id) }).first, let place = location(of: first.id) else { return }
        let home = rolls[place.roll].id
        guard registerUndo(.init(.restore)) else { return }
        let back = takeFromTrash(ids)
        saveLibrary()
        let notice = StudioMessage("studio.restored", "已恢复 %@ 张", ids.count) + Self.returned(back)
        statusNotice = notice
        await selectRoll(home, showing: first.id)
        repeatAnswer(notice)
    }

    func emptyTrashWithConfirmation() {
        guard trashCount > 0, !isBatchRunning else { return }
        let removed = rolls.count { $0.removedAt != nil }

        platform.prompt(.init(
            kind: .emptyTrash,
            title: StudioMessage("studio.empty", "清空回收站？"),
            message: StudioMessage("studio.emptyText", "这会从 JNL 图库中移除 %@ 条记录，但不会删除磁盘上的原始照片。", trashCount)
                + (removed == 0 ? .empty : StudioMessage("studio.emptyRolls", "已移除的 %@ 卷胶卷及其记录也会一并删除。", removed)),
            accept: StudioMessage("studio.remove", "从图库移除"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil else { return }

            let removedIDs = Set(allAssets.filter { $0.trashedAt != nil }.map(\.id))
            guard registerUndo(.init(.empty)) else { return }
            for rollIndex in rolls.indices {
                rolls[rollIndex].assets.removeAll { removedIDs.contains($0.id) }
            }
            let gone = rolls.count { $0.removedAt != nil }
            rolls.removeAll { $0.removedAt != nil }
            thumbnails = thumbnails.filter { !removedIDs.contains($0.key) }
            saveLibrary()
            Task { [weak self] in
                await self?.selectSection(.trash)
                self?.statusNotice = gone == 0 ? StudioMessage("studio.emptied", "回收站已清空，原片未删除")
                    : StudioMessage("studio.emptiedRolls", "回收站已清空，包括 %@ 卷胶卷，原片未删除", gone)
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
            guard registerUndo(.init("studio.renameRoll", fallback: "重命名胶卷", subject: name)) else { return }
            rolls[index].name = name
            saveLibrary()
            statusNotice = StudioMessage("studio.renamed", "胶卷已重命名为 %@", name)
        }
    }

    /// The roll goes to the trash with its photos. One without photos goes
    /// without a question: there is nothing to lose, and undo brings it back.
    func removeRollWithConfirmation(_ id: UUID) {
        guard let roll = activeRoll(id), !isBatchRunning else { return }
        let count = roll.assets.count { $0.trashedAt == nil }
        guard count > 0 else {
            removeRoll(id)
            return
        }
        platform.prompt(.init(
            kind: .removeRoll,
            title: StudioMessage("studio.removeRoll", "从 JNL 中移除“%@”？", roll.name),
            message: StudioMessage("studio.removeRollText", "胶卷和 %@ 张照片会移到回收站，可随时恢复。原片不受影响。", count),
            accept: StudioMessage("studio.toTrash", "移到回收站")
        )) { [weak self] input in
            guard let self, input != nil else { return }
            removeRoll(id)
        }
    }

    private func removeRoll(_ id: UUID) {
        guard !isBatchRunning, let index = rolls.firstIndex(where: { $0.id == id && $0.removedAt == nil }) else { return }
        var roll = rolls[index]
        let active = activeRolls, place = active.firstIndex { $0.id == id } ?? 0
        let successor = (active.dropFirst(place + 1).first ?? active.prefix(place).last)?.id
        let ids = Set(roll.assets.map(\.id))
        let next = neighbour(ofRemoved: ids)
        guard registerUndo(.init(.removeRoll, subject: roll.name)) else { return }
        removalStep = editHistory.last?.id
        let notice: StudioMessage
        if roll.assets.isEmpty {
            rolls.remove(at: index)
            notice = StudioMessage("studio.removedEmptyRoll", "已移除空胶卷“%@”", roll.name)
        } else {
            let now = Date.now
            roll.removedAt = now
            for photo in roll.assets.indices where roll.assets[photo].trashedAt == nil { roll.assets[photo].trashedAt = now }
            rolls[index] = roll
            notice = StudioMessage("studio.removedRoll", "“%@”已移到回收站", roll.name)
        }
        thumbnails = thumbnails.filter { !ids.contains($0.key) }
        let wasOpen = selectedSection == .roll && selectedRollID == id
        if selectedRollID == id { selectedRollID = successor }
        saveLibrary()
        guard wasOpen else {
            refreshCollectionSelection(completionMessage: notice, selecting: selectedAssetID.flatMap { ids.contains($0) ? nil : $0 } ?? next)
            return
        }
        selectedAssetID = nil
        selectedAssetIDs.removeAll()
        guard let successor else {
            clearPreview(message: notice)
            statusNotice = notice
            return
        }
        statusNotice = notice
        Task { [weak self] in
            await self?.selectRoll(successor)
            self?.repeatAnswer(notice)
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

    func refreshCollectionSelection(completionMessage: StudioMessage, selecting id: UUID? = nil) {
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
                clearPreview(message: statusNotice)
            }
            repeatAnswer(completionMessage)
        }
    }
}

// MARK: - Whole-roll actions

package extension LibraryStore {
    /// Opens the roll, selects every visible photo and starts batch conversion.
    func convertRoll(_ id: UUID) async {
        guard !isBatchRunning else { return }
        clearLibraryFilter()
        await selectRoll(id, resuming: false)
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
    /// settings, which name the undeveloped and offline frames.
    func exportRoll(_ id: UUID) async {
        clearLibraryFilter()
        await selectRoll(id, resuming: false)
        guard isShowingRoll(id) else { return }
        // The shots of a joined original are in it already.
        let visible = filteredAssets.filter { !isStitchPart($0) }
        let ready = exportScope(of: visible).ready
        if let first = ready.first {
            await selectAsset(first.id)
            guard isShowingRoll(id) else { return }
            selectedAssetIDs = Set(ready.map(\.id))
        }
        beginExport(visible)
    }
}
