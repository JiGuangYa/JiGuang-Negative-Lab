import Foundation
import JNLCore

// MARK: - Which photos an export takes

package extension FilmAsset {
    var canExportMaster: Bool { isConverted && isSlide != true && !isRetouched }
}

package extension StudioMessage {
    static func skippedMasters(_ count: Int, includesDNG: Bool = false) -> Self {
        if includesDNG {
            return StudioMessage("studio.skippedNegatives", "负片母片跳过 %@ 张，仅限已去色罩的负片", count)
        }
        return StudioMessage("studio.skippedMasters", "平光母片跳过 %@ 张，仅限已去色罩的负片", count)
    }
}

/// What an export leaves out, and why.
package struct ExportSkipped: Codable, Equatable, Sendable {
    package var undeveloped: [UUID] = []
    package var offline: [UUID] = []

    package var ids: [UUID] { undeveloped + offline }

    /// "跳过 3 张：2 张未去色罩，1 张原片离线"
    package var summary: String {
        func text(_ key: String, _ fallback: String, _ value: CVarArg) -> String {
            String(format: L10n.catalogueTitle("windows.export.skipped." + key, fallback: fallback), value)
        }
        let reasons = [
            undeveloped.isEmpty ? nil : text("undeveloped", "%@ 张未去色罩", "\(undeveloped.count)"),
            offline.isEmpty ? nil : text("offline", "%@ 张原片离线", "\(offline.count)"),
        ].compactMap { $0 }
        return text("title", "跳过 %@ 张：", "\(ids.count)") + reasons.joined(separator: text("separator", "，%@", ""))
    }
}

package struct ExportScope: Equatable {
    package var ready: [FilmAsset] = []
    package var skipped = ExportSkipped()
}

package extension LibraryStore {
    func includesLinearDNG(_ recipe: ExportRecipe) -> Bool {
        recipe.isLinearDNG || exportPlans.active.contains { $0.recipe.isLinearDNG }
    }

    /// The one answer to which photos can be exported, for the selection, a
    /// roll, exporting again and the Windows interface.
    func exportScope(of photos: [FilmAsset]) -> ExportScope {
        settleSources(of: photos)
        var scope = ExportScope()
        for photo in photos where photo.trashedAt == nil {
            if isSourceMissing(photo) { scope.skipped.offline.append(photo.id) }
            else if !photo.isDeveloped { scope.skipped.undeveloped.append(photo.id) }
            else { scope.ready.append(photo) }
        }
        return scope
    }

    /// Opens the export settings for the photos that are ready. The panel
    /// names the others. When none is ready, says what has to happen first.
    func beginExport(_ photos: [FilmAsset], previous: Bool = false) {
        beginExport(photos, offersConversion: true, previous: previous)
    }

    var exportDateNotice: StudioMessage {
        let dates = exportDraftAssets.compactMap { $0.record?.exposedAt }
        guard let date = dates.first else {
            return StudioMessage("export.noDate", "未填写拍摄日期，保留原有的翻拍日期")
        }
        if dates.count == exportDraftAssets.count, dates.allSatisfy({ $0 == date }) {
            return StudioMessage("export.oneDate", "拍摄日期：%@（来自拍摄记录）", date)
        }
        return StudioMessage("export.manyDates", "%@ 张照片使用拍摄记录中的日期，共 %@ 张", dates.count, exportDraftAssets.count)
    }

    var previousExportSummary: String? {
        guard let previousExport else { return nil }
        return ([ExportPlan.suggestedName(for: previousExport.recipe)] + exportPlans.active.map(\.name))
            .joined(separator: " + ") + " → " + previousExport.folder.lastPathComponent
    }

    private func beginExport(_ photos: [FilmAsset], offersConversion: Bool, previous: Bool = false) {
        if let protection = exportQueueProtectionNotice {
            alert = protection
            return
        }
        let scope = exportScope(of: photos)
        guard !scope.ready.isEmpty else {
            if !scope.skipped.undeveloped.isEmpty {
                if previous, let last = previousExport, masterPlanCount(for: last.recipe) > 0 {
                    statusNotice = .skippedMasters(scope.skipped.undeveloped.count, includesDNG: includesLinearDNG(last.recipe))
                } else if isBatchRunning {
                    statusNotice = StudioMessage("studio.waitForBatch", "批量去色罩完成后再试")
                } else if offersConversion { offerConversion(of: scope.skipped, for: photos.map(\.id)) }
            } else if !scope.skipped.offline.isEmpty {
                alert = StudioMessage("studio.exportOffline", "%@ 张照片的原片都已离线，无法导出。请先重新定位原片。", scope.skipped.offline.count)
            }
            return
        }
        // A quick export restores all three settings. Reject an unsafe
        // destination before it can change a running capture.
        if previous, let last = previousExport, !acceptExportFolder(last.folder) { return }
        exportSetupReason = nil
        exportDraftAssets = scope.ready
        exportDraftSkipped = scope.skipped
        endCastView()
        if previous, let last = previousExport {
            exportRecipe = last.recipe
            // Recalling a path must not grant consent to its current occupant.
            if let saved = previousExportDestination, saved.folder.path == last.folder.path {
                exportDestination = saved
            } else if exportDestinationFolder?.path != last.folder.path {
                exportDestination = ExportDestination(folder: last.folder, directory: try? ExportDirectory(last.folder))
            }
            exportSameName = last.policy
            enqueueExportDraft(quick: true)
            return
        }
        if exportDestinationFolder == nil, let folder = storage.exportDestination ?? platform.defaultExportFolder,
           acceptExportFolder(folder) {
            exportDestinationFolder = folder
        } else if let saved = exportDestination, saved.directory == nil, let verified = try? saved.checked() {
            exportDestination = verified
        }
        if previous { exportSetupReason = StudioMessage("studio.firstExport", "首次导出，请先确认设置和保存位置。") }
        isShowingExportSetup = true
    }

    private func offerConversion(of skipped: ExportSkipped, for ids: [UUID]) {
        platform.prompt(.init(
            kind: .convertForExport,
            title: StudioMessage("studio.exportConvert", "先去色罩？"),
            message: StudioMessage("studio.exportConvertHint", "%@ 张底片还没有去色罩。完成后会接着打开导出设置。", skipped.undeveloped.count),
            accept: StudioMessage("studio.exportConvertAccept", "先去色罩")
        )) { [weak self] input in
            if input != nil { self?.convertForExport(skipped.undeveloped, thenExport: ids) }
        }
    }

    /// "Convert first" in the export panel: converts what was skipped and
    /// comes back with all the photos that were asked for.
    func convertSkippedForExport() {
        let skipped = exportDraftSkipped.undeveloped
        guard !skipped.isEmpty, !isBatchRunning else { return }
        let wanted = Set(exportDraftAssets.map(\.id) + exportDraftSkipped.ids)
        // In the order of the screen, which numbers the files.
        let shown = filteredAssets.map(\.id).filter(wanted.contains)
        let ids = shown + allAssets.map(\.id).filter(wanted.subtracting(shown).contains)
        cancelExportSetup()
        convertForExport(skipped, thenExport: ids)
    }

    private func convertForExport(_ undeveloped: [UUID], thenExport ids: [UUID]) {
        let photos = exportScope(of: undeveloped.compactMap(asset(withID:))).skipped.undeveloped.compactMap(asset(withID:))
        startBatchConversion(of: photos) { [weak self] in
            // Something else was opened meanwhile, which the panel would cover.
            guard let self, !hasOpenPanel, lightbox == nil, !isShowingExportQueue, spatialEditingMode == .none else { return }
            beginExport(ids.compactMap(asset(withID:)), offersConversion: false)
        }
    }

    /// "Select the skipped photos" in the export panel.
    func selectSkippedExports() async {
        let ids = Set(exportDraftSkipped.ids)
        guard !ids.isEmpty else { return }
        cancelExportSetup()
        if !ids.isSubset(of: filteredAssets.map(\.id)) {
            clearLibraryFilter()
            searchText = ""
            if !ids.isSubset(of: filteredAssets.map(\.id)) { await selectSection(.allPhotos) }
        }
        let visible = filteredAssets.map(\.id).filter(ids.contains)
        guard let first = visible.first else { return }
        selectAssetWithoutWaiting(first)
        selectedAssetIDs = Set(visible)
        statusNotice = StudioMessage("studio.select", "已选择 %@ 张", visible.count)
    }
}
