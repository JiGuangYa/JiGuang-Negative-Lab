import Foundation

// MARK: - Favorites and ratings

package extension LibraryStore {
    func toggleFavorite(_ id: UUID) {
        guard let asset = asset(withID: id) else { return }
        registerMarksUndo(asset.isFavorite ? .init(.unfavorite) : .init(.favorite), ids: [id])
        mutateAsset(id) { $0.isFavorite.toggle() }
        saveLibrary()
    }

    func setRating(_ value: Int) {
        let ids = effectiveSelectionIDs
        let rating = min(5, max(0, value))
        guard !ids.isEmpty, ids.contains(where: { asset(withID: $0)?.rating != rating }) else { return }
        let next = neighbour(ofRemoved: ids)
        registerMarksUndo(rating == 0 ? .init(.clearRating) : .init(.rate, value: String(rating)), ids: ids)
        for id in ids {
            mutateAsset(id) { $0.rating = rating }
        }
        statusNotice = rating == 0 ? StudioMessage("studio.noStars", "已清除评分") : StudioMessage("studio.stars", "已评为 %@ 星", rating)
        saveLibrary()
        goOn(with: next)
    }
}

// MARK: - Flags, labels and keyboard navigation

package extension LibraryStore {
    var selectionIsFavorite: Bool {
        let assets = selectedAssets
        return !assets.isEmpty && assets.allSatisfy(\.isFavorite)
    }

    var selectionColorLabel: FilmColorLabel? {
        let labels = Set(selectedAssets.map { FilmColorLabel(storedValue: $0.colorLabel) })
        return labels.count == 1 ? labels.first : nil
    }

    func toggleFavoriteForSelection() {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        let makeFavorite = !selectionIsFavorite
        let next = neighbour(ofRemoved: ids)
        registerMarksUndo(makeFavorite ? .init(.favorite) : .init(.unfavorite), ids: ids)
        for id in ids {
            mutateAsset(id) { $0.isFavorite = makeFavorite }
        }
        saveLibrary()
        statusNotice = makeFavorite ? StudioMessage("studio.favorited", "已收藏 %@ 张", ids.count) : StudioMessage("studio.unfavorited", "已取消收藏 %@ 张", ids.count)
        goOn(with: next)
    }

    /// A mark can hide the photo from the filter or collection on screen.
    /// Going on with the photo that takes its place keeps the arrow keys
    /// where they were instead of starting over at the first photo.
    private func goOn(with next: UUID?) {
        guard lightbox == nil, let next, let id = selectedAssetID else { return }
        let visible = Set(filteredAssets.map(\.id))
        guard !visible.contains(id), visible.contains(next) else { return }
        selectAssetWithoutWaiting(next)
    }

    /// Applies a color label to the selection; applying the label every
    /// selected frame already has clears it, like Finder tags.
    func setColorLabel(_ label: FilmColorLabel) {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        let target: FilmColorLabel = selectionColorLabel == label && label != .none ? .none : label
        let next = neighbour(ofRemoved: ids)
        registerMarksUndo(target == .none ? .init(.clearLabel) : .init(.colorLabel, value: target.title, valueKey: String(describing: target)), ids: ids)
        for id in ids {
            mutateAsset(id) { $0.colorLabel = target.rawValue }
        }
        saveLibrary()
        statusNotice = target == .none ? StudioMessage("studio.noLabel", "已清除色标") : StudioMessage("studio.labeled", "已标记为%@", target.title, keys: ["0": String(describing: target)])
        goOn(with: next)
    }

    /// The visible photo after the primary selection. Culling captures it
    /// before marking, since a mark can re-sort or filter the photo away.
    var nextVisibleAssetID: FilmAsset.ID? {
        let visible = filteredAssets
        guard let id = selectedAssetID,
              let index = visible.firstIndex(where: { $0.id == id }),
              index + 1 < visible.count
        else { return nil }
        return visible[index + 1].id
    }

    /// Moves the primary selection through the visible photos.
    func selectAdjacentAsset(offset: Int, extendingSelection: Bool = false) async {
        let visible = filteredAssets
        guard !visible.isEmpty else { return }
        let currentIndex = selectedAssetID.flatMap { id in visible.firstIndex(where: { $0.id == id }) }
        let targetIndex: Int
        if let currentIndex {
            targetIndex = min(visible.count - 1, max(0, currentIndex + offset))
            guard targetIndex != currentIndex else { return }
        } else {
            targetIndex = offset >= 0 ? 0 : visible.count - 1
        }
        noteStep()
        await selectAsset(visible[targetIndex].id, mode: extendingSelection ? .range : .single)
    }

    /// The photo above or below in the contact sheet. The last row is often
    /// short; going down into it from further right ends at its last photo.
    func selectAdjacentRow(down: Bool, extendingSelection: Bool = false) async {
        let count = filteredAssets.count, columns = max(1, contactColumns)
        guard let index = filteredAssets.firstIndex(where: { $0.id == selectedAssetID }) else {
            return await selectAdjacentAsset(offset: down ? 1 : -1, extendingSelection: extendingSelection)
        }
        if down {
            guard index / columns < (count - 1) / columns else { return }
            await selectAdjacentAsset(offset: columns, extendingSelection: extendingSelection)
        } else if index >= columns {
            await selectAdjacentAsset(offset: -columns, extendingSelection: extendingSelection)
        }
    }

    func selectBoundaryAsset(last: Bool) async {
        let visible = filteredAssets
        guard let target = last ? visible.last : visible.first else { return }
        await selectAsset(target.id)
    }

    var hasPreviousAsset: Bool {
        if lightbox != nil { return hasLightboxPrevious }
        guard let first = filteredAssets.first else { return false }
        return selectedAssetID != first.id
    }

    var hasNextAsset: Bool {
        if lightbox != nil { return hasLightboxNext }
        guard let last = filteredAssets.last else { return false }
        return selectedAssetID != last.id
    }

    func clearLibraryFilter() {
        libraryFilter = LibraryFilter()
    }
}

// MARK: - Field-scoped undo for culling marks

/// Rating, color label and favorite of one photo. Batch conversion never
/// writes these, so their undo can be scoped to just these fields and stays
/// safe — and allowed — while a batch is running.
private struct AssetMarks: Sendable, Equatable {
    var rating: Int
    var colorLabel: Int
    var isFavorite: Bool

    init(_ asset: FilmAsset) {
        rating = asset.rating
        colorLabel = asset.colorLabel
        isFavorite = asset.isFavorite
    }
}

package extension LibraryStore {
    fileprivate func registerMarksUndo(_ actionName: EditAction, ids: Set<UUID>) {
        presetBlend = nil
        guard !isApplyingUndoSnapshot, let undoManager else { return }
        lastUndoCoalescingKey = nil
        let before = currentMarks(for: ids)
        let step = recordStep(actionName)
        undoManager.record(self, named: actionName) { store in
            store.applyMarks(before, actionName: actionName, step: step)
        }
    }

    private func currentMarks(for ids: Set<UUID>) -> [UUID: AssetMarks] {
        var marks: [UUID: AssetMarks] = [:]
        for id in ids {
            if let asset = asset(withID: id) { marks[id] = AssetMarks(asset) }
        }
        return marks
    }

    private func applyMarks(_ marks: [UUID: AssetMarks], actionName: EditAction, step: Int) {
        let isUndoing = undoManager?.isUndoing == true
        editPosition = isUndoing ? step - 1 : step
        let current = currentMarks(for: Set(marks.keys))
        undoManager?.record(self, named: actionName) { store in
            store.applyMarks(current, actionName: actionName, step: step)
        }
        lastUndoCoalescingKey = nil
        for (id, value) in marks {
            mutateAsset(id) { asset in
                asset.rating = value.rating
                asset.colorLabel = value.colorLabel
                asset.isFavorite = value.isFavorite
            }
        }
        saveLibrary()
        statusNotice = StudioMessage.history(isUndoing, actionName)
    }
}
