import Foundation

// MARK: - Virtual copies

package extension LibraryStore {
    var canCreateVirtualCopies: Bool {
        selectedSection != .trash && !effectiveSelectionIDs.isEmpty && !isBatchRunning
    }

    /// Every version of the selected photo that is not in the trash. A photo
    /// without copies is its only version.
    var selectedVersions: [FilmAsset] {
        guard let asset = selectedAsset else { return [] }
        return copyFamily(of: asset).filter { $0.trashedAt == nil }
    }

    func versionTitle(_ asset: FilmAsset) -> String {
        asset.copyIndex.map {
            L10n.catalogueTitle("version.copy", fallback: "副本 %@").replacingOccurrences(of: "%@", with: String($0))
        } ?? L10n.catalogueTitle("version.master", fallback: "主照片")
    }

    /// Adds one more version of every selected photo behind the versions it
    /// already has and selects the new ones.
    func createVirtualCopies() {
        guard canCreateVirtualCopies else { return }
        let ids = effectiveSelectionIDs
        // One new version per photo, also if several of its versions are selected.
        var families = Set<UUID>()
        let selected = filteredAssets.filter { ids.contains($0.id) }
        let sources = ((selectedAsset.map { [$0] } ?? []) + selected).filter {
            ids.contains($0.id) && families.insert($0.familyID).inserted
        }
        guard !sources.isEmpty, registerUndo(L10n.catalogueTitle("command.virtualCopy", fallback: "创建虚拟副本")) else { return }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        isShowingOriginal = false

        let suffix = L10n.catalogueTitle("version.suffix", fallback: "副本")
        var created: [FilmAsset] = [], originals: [(source: UUID, photo: UUID)] = []
        for source in sources {
            guard let rollIndex = location(of: source.id)?.roll else { continue }
            let family = copyFamily(of: source)
            let index = (family.compactMap(\.copyIndex).max() ?? 0) + 1
            // The names of the copies continue the name of the photo itself.
            var stem = (family.first { !$0.isVirtualCopy } ?? source).filenameStem
            if family.allSatisfy(\.isVirtualCopy), let ending = stem.range(of: "-[^-]*[0-9]+$", options: .regularExpression) {
                stem.removeSubrange(ending)
            }
            let ext = (source.filename as NSString).pathExtension
            let copy = source.virtualCopy(index: index, filename: "\(stem)-\(suffix)\(index)" + (ext.isEmpty ? "" : "." + ext))
            let members = Set(family.map(\.id))
            let position = rolls[rollIndex].assets.lastIndex { members.contains($0.id) }
            rolls[rollIndex].assets.insert(copy, at: (position ?? rolls[rollIndex].assets.count - 1) + 1)
            created.append(copy)
            originals.append((source.id, copy.id))
        }
        guard let first = created.first else { return }
        joinOpenAlbum(originals)
        let notice = revealCreated(created)
        selectedAssetID = first.id
        selectedAssetIDs = Set(created.map(\.id))
        selectionAnchorID = first.id
        syncActiveDevelopmentPreset()
        saveLibrary()
        let completion = notice + (created.count == 1
            ? StudioMessage("studio.virtualCopy", "已创建“%@”，与主照片共用原片、画幅和除尘点", first.filename)
            : StudioMessage("studio.virtualCopies", "已创建 %@ 个虚拟副本", created.count))
        statusNotice = completion
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            guard selectedAssetID == first.id else { return }
            await renderSelectedPreview()
            if selectedAssetID == first.id { repeatAnswer(completion) }
        }
    }
}
