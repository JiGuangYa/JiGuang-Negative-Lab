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
            && !isBatchRunning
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
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        isShowingOriginal = false
        guard registerUndo(ids.count > 1 ? "粘贴显影设置到 \(ids.count) 张" : "粘贴显影设置") else { return }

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
                asset.adjustments = asset.adjustments.pasting(source, groups: groups)
                if asset.adjustments.resolvedNegativeConversionMethod != previousMethod
                    || asset.adjustments.densityCalibration != previousCalibration {
                    asset.filmAnalysis?.densityStatistics = nil
                }
                if developsTarget { asset.isConverted = true }
                asset.isEdited = true
            }
        }
        if let selectedAsset {
            filmAnalysis = selectedAsset.filmAnalysis ?? filmAnalysis
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: StudioMessage("studio.paste", "已粘贴“%@”的显影设置", clipboard.sourceFilename))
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
