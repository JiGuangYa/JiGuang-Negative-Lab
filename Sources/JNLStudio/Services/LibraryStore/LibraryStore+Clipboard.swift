import Foundation
import JNLCore

// MARK: - Copy and paste development settings

package extension LibraryStore {
    var canCopyAdjustments: Bool {
        selectedAsset != nil && selectedSection != .trash
    }

    var canPasteAdjustments: Bool {
        adjustmentClipboard != nil
            && selectedSection != .trash
            && !effectiveSelectionIDs.isEmpty
            && !isSelectionHeld()
    }

    func copyAdjustments() {
        guard canCopyAdjustments, let asset = selectedAsset else { return }
        var values = asset.adjustments
        values.pausedSections = nil
        adjustmentClipboard = AdjustmentClipboard(
            adjustments: values,
            sourceWasConverted: asset.isConverted,
            sourceFilename: asset.filename
        )
        statusNotice = StudioMessage("studio.copy", "已拷贝“%@”的显影设置", asset.filename)
    }

    /// Pastes the copied settings onto every selected frame. `groups` defaults
    /// to the user's last selective-paste choice.
    func pasteAdjustments(groups requested: AdjustmentSyncGroups? = nil) {
        guard canPasteAdjustments, let clipboard = adjustmentClipboard else { return }
        let groups = (requested ?? pasteGroups).intersection(.all)
        guard !groups.isEmpty else { return }
        let ids = effectiveSelectionIDs
        let count = changeable(ids).count
        paste(clipboard, groups: groups, to: ids,
              actionName: count > 1 ? .init(.pasteMany, value: String(count)) : "粘贴显影设置",
              message: count == ids.count ? StudioMessage("studio.paste", "已粘贴“%@”的显影设置", clipboard.sourceFilename)
                  : StudioMessage("studio.pastedSome", "已粘贴到 %@ 张", count))
    }

    /// One undo step for all of them.
    private func paste(_ clipboard: AdjustmentClipboard, groups: AdjustmentSyncGroups, to targets: Set<UUID>,
                       actionName: EditAction, message: StudioMessage) {
        let ids = changeable(targets, orSay: true)
        guard !ids.isEmpty else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        isShowingOriginal = false
        guard registerUndo(actionName, changing: ids) else { return }

        // Orientation and border-only pastes must not silently develop a
        // negative; any look group from a developed source does.
        let developsTarget = clipboard.sourceWasConverted
            && !groups.isSubset(of: [.orientation, .sprocketBorder, .crop, .healSpots])
        var source = clipboard.adjustments
        if groups.contains(.colorLook), source.removeUnavailableColorLook(in: customColorLooks) {
            alert = StudioMessage("studio.pasteMissing", "“%@”的显影设置引用的 LUT 不在此图库中，已按无 LUT 套用", clipboard.sourceFilename)
        }
        for id in ids {
            mutateAsset(id) { asset in
                let previousMethod = asset.adjustments.resolvedNegativeConversionMethod
                let previousCalibration = asset.adjustments.densityCalibration
                asset.takeLook(asset.adjustments.pasting(source, groups: groups))
                if asset.adjustments.resolvedNegativeConversionMethod != previousMethod
                    || asset.adjustments.densityCalibration != previousCalibration {
                    asset.filmAnalysis?.densityStatistics = nil
                }
                if developsTarget { asset.markDeveloped() }
                asset.isEdited = true
            }
        }
        if let selectedAsset {
            filmAnalysis = selectedAsset.filmAnalysis ?? filmAnalysis
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: message, of: targets, counting: ids.count == targets.count)
    }

    // MARK: The last development

    /// The photo whose development was changed last, however many others have
    /// been looked at since. With its settings as they are now.
    var lastDevelopedPhoto: FilmAsset? {
        lastDevelopedID.flatMap { asset(withID: $0) }.flatMap { $0.trashedAt == nil ? $0 : nil }
    }

    private var reuseTargets: Set<UUID> {
        guard selectedSection != .trash, let lastDevelopedPhoto else { return [] }
        return effectiveSelectionIDs.subtracting([lastDevelopedPhoto.id])
    }

    var canReuseDevelopment: Bool { !isSelectionHeld() && !reuseTargets.isEmpty }

    /// Leaves the clipboard alone, and the photo it comes from stays the last
    /// one, so the next frames can follow it as well.
    func reuseLastDevelopment() {
        let ids = reuseTargets
        guard canReuseDevelopment, let source = lastDevelopedPhoto else { return }
        var values = source.adjustments
        values.pausedSections = nil
        isReusingDevelopment = true
        defer { isReusingDevelopment = false }
        paste(AdjustmentClipboard(adjustments: values, sourceWasConverted: source.isConverted, sourceFilename: source.filename),
              groups: .standard, to: ids, actionName: "沿用上次调整",
              message: StudioMessage("studio.reused", "已沿用“%@”的调整", source.filename))
    }

    /// Removing the mask, the film edge, the frame and repairs do not count,
    /// nor does going back to where every photo starts.
    internal func noteDevelopment(of id: UUID, from before: FilmAdjustments, to after: FilmAdjustments) {
        let look = { (values: FilmAdjustments) in
            var look = FilmAdjustments().pasting(values, groups: .standard.subtracting([.negativeConversion, .sprocketBorder]))
            look.toneModel = nil
            return look
        }
        guard !isReusingDevelopment, before != after, look(before) != look(after) else { return }
        if look(after) != look(FilmAdjustments()) { lastDevelopedID = id } else if lastDevelopedID == id { lastDevelopedID = nil }
    }

    func pasteAdjustmentsSelectively() {
        guard canPasteAdjustments else { return }
        isShowingSelectivePaste = true
    }
}

/// Copied development settings waiting to be pasted onto other frames.
package struct AdjustmentClipboard: Equatable, Codable {
    package var adjustments: FilmAdjustments
    package var sourceWasConverted: Bool
    package var sourceFilename: String
}
