import Foundation
import JNLCore

// MARK: - Named development snapshots

package extension LibraryStore {
    var selectedSnapshots: [DevelopmentSnapshot] { selectedAsset?.snapshots ?? [] }

    var canEditSnapshots: Bool { canDevelopSelection && !isPhotoWaiting }

    var canSaveSnapshot: Bool {
        canEditSnapshots && selectedSnapshots.count < DevelopmentSnapshot.maximumCount
    }

    /// The snapshot the photo currently looks like, for the check mark.
    var activeSnapshotID: UUID? {
        guard let asset = selectedAsset else { return nil }
        return selectedSnapshots.last { $0.matches(asset) }?.id
    }

    func saveSnapshotWithPrompt() {
        guard canSaveSnapshot, let id = selectedAssetID else { return }
        platform.prompt(.init(
            kind: .saveSnapshot,
            title: StudioMessage("studio.saveSnapshot", "存储显影快照"),
            message: StudioMessage("studio.snapshotText", "记录这张照片当前的显影、构图和除尘，随图库保存，可随时恢复或对比。"),
            accept: StudioMessage("studio.save", "存储"),
            initialText: suggestedSnapshotName
        )) { [weak self] input in
            guard let self, let input, selectedAssetID == id else { return }
            saveSnapshot(named: input)
        }
    }

    private var suggestedSnapshotName: StudioMessage {
        let used = Set(selectedSnapshots.map(\.name))
        var number = selectedSnapshots.count + 1
        while used.contains(where: { $0.hasSuffix(" \(number)") }) { number += 1 }
        return StudioMessage("studio.suggestSnapshot", "快照 %@", number)
    }

    @discardableResult
    func saveSnapshot(named rawName: String) -> UUID? {
        guard canSaveSnapshot, let asset = selectedAsset, let name = snapshotName(rawName, excluding: nil),
              registerUndo(.init("snapshot.save", fallback: "存储快照", subject: name), changing: photoInView, picture: false) else { return nil }
        let snapshot = DevelopmentSnapshot(name: name, of: asset)
        mutateAsset(asset.id) { $0.snapshots = ($0.snapshots ?? []) + [snapshot] }
        saveLibrary()
        statusNotice = StudioMessage("studio.savedSnapshot", "已存储快照“%@”", name)
        return snapshot.id
    }

    func applySnapshot(_ id: UUID) {
        guard canEditSnapshots, let asset = selectedAsset,
              let snapshot = selectedSnapshots.first(where: { $0.id == id }) else { return }
        guard !snapshot.matches(asset) else {
            statusNotice = StudioMessage("studio.sameSnapshot", "当前显影与快照“%@”一致", snapshot.name)
            return
        }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        guard registerUndo(.init("snapshot.apply", fallback: "恢复快照", subject: snapshot.name), changing: photoInView, framing: snapshot.filmKind != asset.filmKind) else { return }
        // The copies of a photo are the same piece of film.
        if snapshot.filmKind != asset.filmKind { treat([asset.id], as: snapshot.filmKind) }
        mutateAsset(asset.id) { stored in
            stored.adjustments = snapshot.adjustments
            stored.adjustments.removeUnavailableColorLook(in: customColorLooks)
            stored.isConverted = snapshot.isConverted
            stored.isEdited = true
            stored.setManualAperture(snapshot.manualAperture, on: snapshot.manualApertureLevel)
        }
        filmAnalysis = self.asset(withID: asset.id)?.filmAnalysis
        syncActiveDevelopmentPreset()
        isShowingOriginal = false
        saveLibrary()
        let message = StudioMessage("studio.restoredSnapshot", "已恢复快照“%@”", snapshot.name)
        answer(message)
    }

    /// Replaces the stored state with the current one and keeps the name.
    func updateSnapshot(_ id: UUID) {
        guard canEditSnapshots, let asset = selectedAsset,
              let index = selectedSnapshots.firstIndex(where: { $0.id == id }),
              !selectedSnapshots[index].matches(asset), registerUndo(.init(.updateSnapshot, subject: selectedSnapshots[index].name), changing: photoInView, picture: false) else { return }
        mutateAsset(asset.id) { $0.snapshots![index].update(from: asset) }
        saveLibrary()
        statusNotice = StudioMessage("studio.updatedSnapshot", "已用当前显影更新快照“%@”", selectedSnapshots[index].name)
    }

    func renameSnapshotWithPrompt(_ id: UUID) {
        guard canEditSnapshots, let asset = selectedAsset,
              let snapshot = selectedSnapshots.first(where: { $0.id == id }) else { return }
        platform.prompt(.init(
            kind: .renameSnapshot,
            title: StudioMessage("studio.renameSnapshot", "重命名快照"),
            accept: StudioMessage("studio.rename", "重命名"),
            initialText: .literal(snapshot.name)
        )) { [weak self] input in
            guard let self, let input, selectedAssetID == asset.id else { return }
            renameSnapshot(id, to: input)
        }
    }

    func renameSnapshot(_ id: UUID, to rawName: String) {
        guard canEditSnapshots, let asset = selectedAsset,
              let index = selectedSnapshots.firstIndex(where: { $0.id == id }),
              let name = snapshotName(rawName, excluding: id), name != selectedSnapshots[index].name,
              registerUndo(.init("snapshot.rename", fallback: "重命名快照", subject: name), changing: photoInView, picture: false) else { return }
        mutateAsset(asset.id) { $0.snapshots![index].name = name }
        saveLibrary()
        statusNotice = StudioMessage("studio.renamedSnapshot", "快照已重命名为“%@”", name)
    }

    /// Undo brings a deleted snapshot back, so there is nothing to confirm.
    func deleteSnapshot(_ id: UUID) {
        guard canEditSnapshots, let asset = selectedAsset,
              let snapshot = selectedSnapshots.first(where: { $0.id == id }),
              registerUndo(.init("snapshot.delete", fallback: "删除快照", subject: snapshot.name), changing: photoInView, picture: false) else { return }
        mutateAsset(asset.id) { stored in
            stored.snapshots?.removeAll { $0.id == id }
            if stored.snapshots?.isEmpty == true { stored.snapshots = nil }
        }
        saveLibrary()
        statusNotice = StudioMessage("studio.deletedSnapshot", "已删除快照“%@”", snapshot.name)
    }

    private func snapshotName(_ raw: String, excluding id: UUID?) -> String? {
        let name = DevelopmentSnapshot.cleanName(raw)
        guard !name.isEmpty else {
            alert = StudioMessage("studio.emptySnapshot", "快照名称不能为空。")
            return nil
        }
        guard !selectedSnapshots.contains(where: {
            $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            alert = StudioMessage("studio.duplicateSnapshot", "已有名为“%@”的快照，请换一个名称。", name)
            return nil
        }
        return name
    }
}
