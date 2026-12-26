import Foundation
import JNLCore

// MARK: - The kind of film

package extension LibraryStore {
    /// Whether the command would change anything, on the selection or a roll.
    func canTreat(as kind: FilmKind, roll: FilmRoll? = nil) -> Bool {
        if let roll { return !isBatchRunning && (roll.kind != kind || roll.assets.contains { $0.canBeTreated(as: kind) && !isHeld($0.id, framing: true) }) }
        guard selectedSection != .trash else { return false }
        return !isSelectionHeld(framing: true) && effectiveSelectionIDs.contains { asset(withID: $0).map { $0.canBeTreated(as: kind) } == true }
    }

    func treatSelection(as kind: FilmKind) {
        guard canTreat(as: kind) else { return }
        let selected = effectiveSelectionIDs.filter { asset(withID: $0).map { $0.canBeTreated(as: kind) } == true }
        let ids = changeable(selected, framing: true, orSay: true)
        guard !ids.isEmpty, registerUndo(kind.actionName, changing: ids, framing: true) else { return }
        treat(ids, as: kind)
        let message = switch kind {
        case .slide: selected.count == 1 ? StudioMessage("studio.slideOne", "已按反转片处理：原样显示，不去色罩")
            : StudioMessage("studio.slideCount", "已把 %@ 张按反转片处理", ids.count)
        case .negative: selected.count == 1 ? StudioMessage("studio.negativeOne", "已按彩色负片处理")
            : StudioMessage("studio.negativeCount", "已把 %@ 张按彩色负片处理", ids.count)
        case .blackAndWhite: selected.count == 1 ? StudioMessage("studio.blackAndWhiteOne", "已按黑白负片处理")
            : StudioMessage("studio.blackAndWhiteCount", "已把 %@ 张按黑白负片处理", ids.count)
        }
        finishTreating(message + leftAlone(of: selected, framing: true))
    }

    /// Photos added later follow the roll.
    func treatRoll(_ id: UUID, as kind: FilmKind) {
        guard let index = rolls.firstIndex(where: { $0.id == id }), canTreat(as: kind, roll: rolls[index]),
              registerUndo(kind.actionName) else { return }
        let left = leftLocked(rolls[index].assets.filter { $0.filmKind != kind && $0.trashedAt == nil && isHeld($0.id, framing: true) }.map(\.id))
        rolls[index].kind = kind
        treat(rolls[index].assets.map(\.id), as: kind)
        let name = rolls[index].name
        let message = switch kind {
        case .slide: StudioMessage("studio.slideRoll", "“%@”按反转片处理，以后加入的照片也一样", name)
        case .negative: StudioMessage("studio.negativeRoll", "“%@”按彩色负片处理，以后加入的照片也一样", name)
        case .blackAndWhite: StudioMessage("studio.blackAndWhiteRoll", "“%@”按黑白负片处理，以后加入的照片也一样", name)
        }
        finishTreating(message + left)
    }

    /// Part of a step that is already recorded. The copies of a photo are the
    /// same piece of film, so they change together.
    internal func treat(_ ids: some Sequence<UUID>, as kind: FilmKind) {
        var seen = Set<UUID>()
        let photos = ids.filter { !isHeld($0, framing: true) }.compactMap(asset(withID:)).filter { seen.insert($0.familyID).inserted }.flatMap(copyFamily)
        // Worked out before the first one is stored: copies share the crop,
        // which must not be moved to the other frame twice.
        let changed = photos.map { photo in
            var photo = photo
            photo.treat(as: kind, aspect: scanAspect(of: photo))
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
    func canBeTreated(as kind: FilmKind) -> Bool { filmKind != kind && (kind == .slide || !isRetouched) }
}

private extension FilmKind {
    var actionName: String {
        switch self {
        case .negative: L10n.text("按彩色负片处理")
        case .blackAndWhite: L10n.text("按黑白负片处理")
        case .slide: L10n.text("按反转片处理")
        }
    }
}

extension StudioCommand {
    /// The kind of film that the command chooses.
    var filmKind: FilmKind? {
        switch self {
        case .treatAsNegative: .negative
        case .treatAsBlackAndWhite: .blackAndWhite
        case .treatAsSlide: .slide
        default: nil
        }
    }
}
