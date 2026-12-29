import Foundation

/// The action is for this photo and these counts, even if the user moves
/// to another frame before a bridge request reaches Studio.
package struct FirstRollHint: Codable, Equatable, Sendable {
    package let rollID: UUID
    package let photoID: UUID
    package let total: Int
    package let remaining: Int
}

package enum FirstRollAction: String, Codable, Sendable {
    case photo, roll, dismiss
}

package extension LibraryStore {
    /// Present this only for the original, complete import. Trash, a split,
    /// a new version or a subsequent import can change what a roll contains.
    private var firstRollForExport: FilmRoll? {
        guard let firstRollID, importedOneRoll, rolls.count == 1, let roll = activeRoll(firstRollID),
              previousExport == nil, exportJobs.isEmpty, !isLibraryWriteProtected,
              roll.assets.lazy.map(\.id).elementsEqual(importedPhotos),
              !roll.assets.contains(where: { $0.trashedAt != nil || $0.lastExport != nil || isStitchPart($0) })
        else { return nil }
        return roll
    }

    /// The sheet counts the *ready* photos separately, including when
    /// opened from the toolbar with a single photo or a filtered selection.
    var firstRollReviewCount: Int? {
        isShowingExportSetup ? firstRollForExport?.assets.count : nil
    }

    var firstRollHint: FirstRollHint? {
        guard firstRollID != nil, selectedSection == .roll, selectedRollID == firstRollID,
              !isImporting, !isBatchRunning, tether == nil, !hasOpenPanel, !isShowingExportQueue,
              testStrip == nil, lightbox == nil, !isComparing, !isSpatialEditing, !isEditingFilmAperture,
              !isShowingOriginal, searchText.isEmpty, !libraryFilter.isActive, !hasMultipleSelection,
              let photo = selectedAsset, photo.isDeveloped, previewShowsSelectedPhoto, previewMissingStep == nil,
              photo.isSlide == true || photo.filmAnalysis != nil,
              let roll = firstRollForExport, canPerform(.exportSelection), canPerform(.exportRoll, source: .roll(roll.id))
        else { return nil }
        var remaining = 0
        for asset in roll.assets {
            guard !isSourceMissing(asset) else { return nil }
            if !asset.isDeveloped {
                guard !isHeld(asset.id) else { return nil }
                remaining += 1
            }
        }
        return FirstRollHint(rollID: roll.id, photoID: photo.id, total: roll.assets.count, remaining: remaining)
    }

    /// Use the same paths as the import notice and the two export commands.
    /// Neither path repeats a previous export or writes without the sheet.
    func followFirstRoll(_ hint: FirstRollHint, _ action: FirstRollAction) {
        guard firstRollHint == hint else { return }
        switch action {
        case .dismiss: firstRollID = nil
        case .photo: perform(.exportSelection)
        case .roll:
            guard hint.total > 1 else { return }
            if hint.remaining == 0 {
                perform(.exportRoll, source: .roll(hint.rollID))
            } else {
                convertImport { [weak self] in
                    // A cancelled batch has no completion. After failures or
                    // navigation, leave the photographer where they are.
                    guard let self, let ready = firstRollHint, ready.remaining == 0,
                          ready.rollID == hint.rollID, ready.photoID == hint.photoID, ready.total == hint.total
                    else { return }
                    perform(.exportRoll, source: .roll(ready.rollID))
                }
            }
        }
    }
}
