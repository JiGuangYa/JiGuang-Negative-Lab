import Foundation
import JNLCore

// MARK: - Reversal film

package extension LibraryStore {
    /// Whether the command would change anything, on the selection or a roll.
    func canTreat(asSlide slide: Bool, roll: FilmRoll? = nil) -> Bool {
        guard !isBatchRunning else { return false }
        if let roll { return (roll.isSlide == true) != slide || roll.assets.contains { $0.canBeTreated(asSlide: slide) } }
        guard selectedSection != .trash else { return false }
        return effectiveSelectionIDs.contains { asset(withID: $0)?.canBeTreated(asSlide: slide) == true }
    }

    func treatSelection(asSlide slide: Bool) {
        guard canTreat(asSlide: slide) else { return }
        let ids = effectiveSelectionIDs.filter { asset(withID: $0)?.canBeTreated(asSlide: slide) == true }
        guard registerUndo(slide ? "按反转片处理" : "按负片处理") else { return }
        treat(ids, asSlide: slide)
        finishTreating(ids.count == 1
            ? slide ? StudioMessage("studio.slideOne", "已按反转片处理：原样显示，不去色罩")
                : StudioMessage("studio.negativeOne", "已按负片处理")
            : slide ? StudioMessage("studio.slideCount", "已把 %@ 张按反转片处理", ids.count)
                : StudioMessage("studio.negativeCount", "已把 %@ 张按负片处理", ids.count))
    }

    /// Photos added later follow the roll.
    func treatRoll(_ id: UUID, asSlide slide: Bool) {
        guard let index = rolls.firstIndex(where: { $0.id == id }), canTreat(asSlide: slide, roll: rolls[index]),
              registerUndo(slide ? "按反转片处理" : "按负片处理") else { return }
        rolls[index].isSlide = slide ? true : nil
        treat(rolls[index].assets.map(\.id), asSlide: slide)
        finishTreating(slide
            ? StudioMessage("studio.slideRoll", "“%@”按反转片处理，以后加入的照片也一样", rolls[index].name)
            : StudioMessage("studio.negativeRoll", "“%@”按负片处理，以后加入的照片也一样", rolls[index].name))
    }

    /// Part of a step that is already recorded. The copies of a photo are the
    /// same piece of film, so they change together.
    internal func treat(_ ids: some Sequence<UUID>, asSlide slide: Bool) {
        var seen = Set<UUID>()
        let photos = ids.compactMap(asset(withID:)).filter { seen.insert($0.familyID).inserted }.flatMap(copyFamily)
        // Worked out before the first one is stored: copies share the crop,
        // which must not be moved to the other frame twice.
        let changed = photos.map { photo in
            var photo = photo
            photo.treatAsSlide(slide, aspect: scanAspect(of: photo))
            return photo
        }
        for photo in changed { mutateAsset(photo.id) { $0 = photo } }
    }

    private func finishTreating(_ message: StudioMessage) {
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        isShowingOriginal = false
        filmAnalysis = selectedAsset?.filmAnalysis
        if selectedAsset?.isSlide == true { showFilmAnalysisOverlay = false }
        syncActiveDevelopmentPreset()
        saveLibrary()
        answer(message)
    }
}

extension FilmAsset {
    /// A retouched file is a finished positive and stays one.
    func canBeTreated(asSlide slide: Bool) -> Bool { (isSlide == true) != slide && (slide || !isRetouched) }
}
