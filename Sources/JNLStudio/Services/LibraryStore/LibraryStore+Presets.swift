import Foundation
import JNLCore

// MARK: - Development presets and color looks

struct PresetBlend: Sendable {
    var amount = 100.0
    let preset: FilmAdjustments
    var originals: [UUID: (adjustments: FilmAdjustments, converted: Bool, edited: Bool)] = [:]
}

package extension LibraryStore {
    var presetAmount: Double? { presetBlend?.amount }

    func setPresetAmount(_ value: Double) {
        let amount = min(FilmAdjustments.presetAmounts.upperBound, max(0, value))
        guard value.isFinite, var blend = presetBlend, blend.amount != amount,
              registerUndo(.init(.presetAmount), coalescing: "presetAmount", keepsPreset: true, changing: Array(blend.originals.keys)) else { return }
        blend.amount = amount
        presetBlend = blend
        for (id, original) in blend.originals {
            mutateAsset(id) { asset in
                asset.adjustments = original.adjustments
                asset.takeLook(original.adjustments.applyingPreset(blend.preset, amount: amount))
                asset.isConverted = original.converted
                if amount > 0 { asset.markDeveloped() }
                asset.isEdited = amount > 0 || original.edited
            }
        }
        isShowingOriginal = false
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
        if blend.originals.count > 1 { scheduleSelectionThumbnails() }
    }

    func scheduleSelectionThumbnails() {
        selectionThumbnailTask?.cancel()
        selectionThumbnailTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.loadThumbnails()
        }
    }

    var builtInDevelopmentPresets: [DevelopmentPreset] {
        StudioOptions.builtInPresets
    }

    var allDevelopmentPresets: [DevelopmentPreset] {
        builtInDevelopmentPresets + customDevelopmentPresets
    }

    var activeDevelopmentPreset: DevelopmentPreset? {
        guard let id = activeDevelopmentPresetID ?? partiallyAppliedPresetID else { return nil }
        return developmentPreset(withID: id)
    }

    var activeColorLook: ColorLook? {
        guard let id = selectedAsset?.adjustments.colorLookID else { return nil }
        return customColorLooks.first { $0.id == id }
    }

    var selectedColorLookUnavailable: Bool {
        selectedAsset?.adjustments.colorLookID != nil && activeColorLook == nil
    }

    var canDeleteActiveDevelopmentPreset: Bool {
        activeDevelopmentPreset.map { !$0.isBuiltIn } == true
    }

    var canExportActiveDevelopmentPreset: Bool {
        activeDevelopmentPreset != nil
    }

    /// The inspector describes the primary photo. Other selected photos may
    /// have perfectly good LUTs.
    func removeUnavailableColorLook() {
        guard selectedSection != .trash, selectedColorLookUnavailable else { return }
        updateAdjustment(\.colorLookID, nil, actionName: "移除不可用的 LUT")
    }

    func applyColorLook(_ id: UUID?) {
        guard selectedSection != .trash else { return }
        if let id, !customColorLooks.contains(where: { $0.id == id }) { return }
        let selected = effectiveSelectionIDs, ids = changeable(selected, orSay: true)
        guard !ids.isEmpty else { return }
        guard registerUndo(id == nil ? .init(.removeLook) : "应用 LUT", changing: ids) else { return }
        for assetID in ids {
            mutateAsset(assetID) { asset in
                asset.adjustments.colorLookID = id
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        let lookName = id.flatMap { selectedID in
            customColorLooks.first { $0.id == selectedID }?.name
        }
        answer((selected.count > 1
            ? StudioMessage("studio.applied", "已对 %@ 张应用 %@", ids.count, lookName ?? "无 LUT", keys: lookName == nil ? ["1": "studio.noLUT"] : nil)
            : StudioMessage("studio.loaded", "已应用 %@", lookName ?? "无 LUT", keys: lookName == nil ? ["0": "studio.noLUT"] : nil)) + leftAlone(of: selected))
    }

    func importColorLookWithPanel() {
        guard canEditSideFile(.looks) else { return }
        let urls = platform.choose(.importLooks)
        guard !urls.isEmpty else { return }

        importColorLooks(from: urls)
    }

    func importColorLooks(from urls: [URL]) {
        guard canEditSideFile(.looks), !urls.isEmpty else { return }
        var staged = customColorLooks
        do {
            for url in urls { try staged.importCube(from: url) }
        } catch {
            reportSideFileFailure(StudioMessage("studio.lutImport", "LUT 导入失败：") + .failure(error))
            return
        }
        let last = staged.last
        staged.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard saveSideFile(ColorLookDocument(looks: staged), as: .looks) else { return }
        customColorLooks = staged
        if let last { applyColorLook(last.id) }
        statusNotice = StudioMessage("studio.imported", "已导入 %@ 个 Cube LUT", urls.count)
    }

    func deleteActiveColorLookWithConfirmation() {
        guard canEditSideFile(.looks) else { return }
        guard let look = activeColorLook else { return }
        let affectedCount = allAssets.filter { $0.adjustments.colorLookID == look.id }.count
        let presetCount = customDevelopmentPresets.filter { $0.adjustments.colorLookID == look.id }.count
        platform.prompt(.init(
            kind: .deleteLook,
            title: StudioMessage("studio.removeLUT", "删除 LUT“%@”？", look.name),
            message: StudioMessage("studio.removeLUTText", "删除后，%@ 张照片和 %@ 个自定义预设将改用无 LUT，其他显影参数保持不变。", affectedCount, presetCount),
            accept: StudioMessage("studio.deleteLUT", "删除 LUT"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil else { return }
            deleteColorLook(look)
        }
    }

    private func photos(using look: ColorLook) -> [FilmAsset] {
        allAssets.filter { $0.adjustments.colorLookID == look.id }
    }

    func deleteColorLook(_ look: ColorLook) {
        guard canEditSideFile(.looks), customColorLooks.contains(where: { $0.id == look.id }),
              !refuseDuringBatch("删除 LUT"), !refuseLocked(photos(using: look)) else { return }
        var presets = customDevelopmentPresets
        let affectsPresets = presets.reconcileColorLooks(deleting: [look.id])
        guard !affectsPresets || canEditSideFile(.presets) else { return }
        let staged = customColorLooks.filter { $0.id != look.id }
        guard saveSideFile(ColorLookDocument(looks: staged), as: .looks) else { return }
        if affectsPresets && !saveSideFile(DevelopmentPresetDocument(presets: presets), as: .presets) {
            // An earlier undo may have restored a look only in memory.
            if !saveSideFile(ColorLookDocument(looks: customColorLooks), as: .looks) {
                unwrittenSideFiles.insert(.looks)
                reportSideFileFailure(StudioMessage("studio.rollback", "预设保存失败，LUT 目录恢复失败，将在下次保存时重试。"))
            }
            return
        }
        // No suspension since the batch check. Undo must capture the old lists.
        guard registerUndo(.init("studio.deleteLUT", fallback: "删除 LUT", subject: look.name)) else { return }
        customColorLooks = staged
        if affectsPresets { customDevelopmentPresets = presets }
        // Publish once so removing a shared LUT invalidates library indexes once.
        var updated = rolls
        for rollIndex in updated.indices {
            for assetIndex in updated[rollIndex].assets.indices {
                let asset = updated[rollIndex].assets[assetIndex]
                if asset.adjustments.colorLookID == look.id {
                    updated[rollIndex].assets[assetIndex].adjustments.colorLookID = nil
                }
                for (index, snapshot) in (asset.snapshots ?? []).enumerated()
                where snapshot.adjustments.colorLookID == look.id {
                    updated[rollIndex].assets[assetIndex].snapshots![index].adjustments.colorLookID = nil
                }
            }
        }
        rolls = updated
        syncActiveDevelopmentPreset()
        saveLibrary()
        answer(StudioMessage("studio.deletedLUT", "已删除 LUT“%@”", look.name))
    }

    func applyDevelopmentPreset(_ id: UUID) {
        guard
            selectedSection != .trash,
            let preset = developmentPreset(withID: id)
        else { return }

        let selected = effectiveSelectionIDs, ids = changeable(selected, orSay: true)
        guard !ids.isEmpty else { return }

        isShowingOriginal = false
        isEditingFilmAperture = false
        guard registerUndo(.init("command.applyPreset", fallback: "应用显影预设", subject: preset.isBuiltIn ? nil : preset.name), changing: ids) else { return }
        var adjustments = preset.adjustments
        let missingLook = adjustments.removeUnavailableColorLook(in: customColorLooks)
        var blend = PresetBlend(preset: adjustments)
        for assetID in ids {
            mutateAsset(assetID) { asset in
                blend.originals[assetID] = (asset.adjustments, asset.isConverted, asset.isEdited)
                asset.takeLook(asset.adjustments.applyingPreset(adjustments))
                asset.markDeveloped()
                asset.isEdited = true
            }
        }
        presetBlend = blend
        activeDevelopmentPresetID = missingLook ? nil : id
        if missingLook { partiallyAppliedPresetID = id }
        syncActiveDevelopmentPreset()
        saveLibrary()
        let filename = preset.colorLookSourceFilename.map { "（\($0)）" } ?? ""
        let presetKey = preset.isBuiltIn ? StudioOptions.presetKeys[preset.id] : nil
        let message = missingLook
            ? StudioMessage("studio.missingLUT", "预设“%@”引用的 LUT%@ 不在此图库中，已按无 LUT 套用", preset.name, filename)
            : selected.count > 1
                ? StudioMessage("studio.batchPreset", "已对 %@ 张应用“%@”", ids.count, preset.name,
                                keys: presetKey.map { ["1": $0] })
                : StudioMessage("studio.appliedPreset", "已应用“%@”", preset.name, keys: presetKey.map { ["0": $0] })
        if missingLook { alert = message }

        answer(message + leftAlone(of: selected))
    }

    func saveCurrentDevelopmentPresetWithPrompt() {
        guard canEditSideFile(.presets) else { return }
        guard let asset = selectedAsset, selectedSection != .trash else { return }

        platform.prompt(.init(
            kind: .savePreset,
            title: StudioMessage("studio.savePreset", "存储当前显影预设"),
            message: StudioMessage("studio.presetText", "保存去色罩、明暗、白平衡与齿孔设置；不保存每张照片的旋转和翻转。"),
            accept: StudioMessage("studio.save", "存储"),
            initialText: suggestedDevelopmentPresetName
        )) { [weak self] input in
            guard let self, let input else { return }

            do {
                guard let preset = try saveDevelopmentPreset(
                    named: input,
                    adjustments: asset.adjustments
                ) else { return }
                activeDevelopmentPresetID = preset.id
                statusNotice = StudioMessage("studio.savedPreset", "已存储显影预设“%@”", preset.name)
            } catch {
                alert = .failure(error)
            }
        }
    }

    func importDevelopmentPresetWithPanel() {
        guard canEditSideFile(.presets) else { return }
        let urls = platform.choose(.importPresets)
        guard !urls.isEmpty else { return }

        importDevelopmentPresets(from: urls)
    }

    func importDevelopmentPresets(from urls: [URL]) {
        guard canEditSideFile(.presets) else { return }
        var staged = customDevelopmentPresets
        var importedCount = 0
        var missingLooks: [String] = []
        for url in urls {
            do {
                let count = try importDevelopmentPresetData(
                    Data(contentsOf: url), into: &staged, missingLooks: &missingLooks
                )
                guard count > 0 else { throw DevelopmentPresetStoreError.noImportablePresets }
                importedCount += count
            } catch {
                alert = StudioMessage("studio.importPresetError", "显影预设导入失败，未导入任何预设。“%@”：", url.lastPathComponent) + .failure(error)
                return
            }
        }
        guard importedCount > 0 else { return }
        guard saveDevelopmentPresets(staged) else { return }
        retrySideFiles()
        syncActiveDevelopmentPreset()
        statusNotice = StudioMessage("studio.importedPresets", "已导入 %@ 个显影预设", importedCount)
        if !missingLooks.isEmpty {
            statusNotice += StudioMessage("studio.missingLooks", "，已移除以下预设中不可用的 LUT 引用：") + .literal(missingLooks.joined(separator: "、"))
            if showingError == nil { alert = statusNotice }
        }
    }

    func exportActiveDevelopmentPresetWithPanel() {
        guard let preset = activeDevelopmentPreset else { return }

        let name = safeCatalogFilename(preset.name, fallback: "JNL-Preset")
        guard let url = platform.choose(.exportPreset(name + ".jnlpreset.json")).first else { return }

        exportDevelopmentPreset(preset, to: url)
    }

    func exportDevelopmentPreset(_ preset: DevelopmentPreset, to url: URL) {
        do {
            var portable = preset
            portable.isBuiltIn = false
            portable.adjustments = reusableAdjustments(from: portable.adjustments)
            if let look = customColorLooks.first(where: { $0.id == portable.adjustments.colorLookID }) {
                portable.colorLookSourceFilename = look.sourceFilename
            }
            let document = DevelopmentPresetDocument(presets: [portable])
            try presetEncoder.encode(document).write(to: url, options: .atomic)
            statusNotice = StudioMessage("studio.exportedPreset", "已导出显影预设“%@”", preset.name)
        } catch {
            alert = StudioMessage("studio.exportPresetError", "显影预设导出失败：%@", error.localizedDescription)
        }
    }

    func renameActiveDevelopmentPresetWithPrompt() {
        guard canEditSideFile(.presets) else { return }
        guard let preset = activeDevelopmentPreset, !preset.isBuiltIn else { return }
        platform.prompt(.init(
            kind: .renamePreset,
            title: StudioMessage("studio.renamePreset", "重命名显影预设"),
            accept: StudioMessage("studio.rename", "重命名"),
            initialText: .literal(preset.name)
        )) { [weak self] input in
            guard let self, let input else { return }
            renameDevelopmentPreset(preset.id, to: input)
        }
    }

    func renameDevelopmentPreset(_ id: UUID, to rawName: String) {
        guard canEditSideFile(.presets) else { return }
        guard let index = customDevelopmentPresets.firstIndex(where: { $0.id == id }) else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            alert = .failure(DevelopmentPresetStoreError.emptyName)
            return
        }
        guard !allDevelopmentPresets.contains(where: {
            $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            alert = StudioMessage("studio.duplicatePreset", "已有名为“%@”的显影预设，请换一个名称。", name)
            return
        }
        var staged = customDevelopmentPresets
        staged[index].name = name
        staged[index].updatedAt = .now
        guard saveDevelopmentPresets(staged) else { return }
        statusNotice = StudioMessage("studio.renamedPreset", "显影预设已重命名为“%@”", name)
    }

    func deleteActiveDevelopmentPresetWithConfirmation() {
        guard canEditSideFile(.presets) else { return }
        guard let preset = activeDevelopmentPreset, !preset.isBuiltIn else { return }

        platform.prompt(.init(
            kind: .deletePreset,
            title: StudioMessage("studio.removePreset", "删除显影预设“%@”？", preset.name),
            message: StudioMessage("studio.removePresetText", "已套用到照片上的非破坏性参数不会改变。"),
            accept: StudioMessage("studio.deletePreset", "删除预设"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil else { return }

            deleteDevelopmentPreset(preset)
        }
    }

    func deleteDevelopmentPreset(_ preset: DevelopmentPreset) {
        guard canEditSideFile(.presets) else { return }
        guard !preset.isBuiltIn else { return }
        guard saveDevelopmentPresets(customDevelopmentPresets.filter { $0.id != preset.id }) else { return }
        activeDevelopmentPresetID = nil
        syncActiveDevelopmentPreset()
        statusNotice = StudioMessage("studio.deletedPreset", "已删除显影预设“%@”", preset.name)
    }

    func developmentPreset(withID id: UUID) -> DevelopmentPreset? {
        allDevelopmentPresets.first { $0.id == id }
    }

    func syncActiveDevelopmentPreset() {
        guard let asset = selectedAsset else {
            activeDevelopmentPresetID = nil
            return
        }
        func matches(_ preset: FilmAdjustments) -> Bool {
            var shown = asset
            shown.takeLook(asset.adjustments.applyingPreset(preset))
            var preset = preset
            preset.monochrome = shown.adjustments.monochrome
            return asset.adjustments.matchesPreset(preset)
        }

        if let current = activeDevelopmentPreset {
            var applied = current.adjustments
            if partiallyAppliedPresetID != nil {
                if applied.removeUnavailableColorLook(in: customColorLooks),
                   matches(applied) { return }
            } else if matches(applied) {
                return
            }
        }

        activeDevelopmentPresetID = (customDevelopmentPresets + builtInDevelopmentPresets)
            .first { matches($0.adjustments) }?.id
    }

    @discardableResult
    func saveDevelopmentPreset(
        named rawName: String,
        adjustments: FilmAdjustments,
        summary: String = "",
        now: Date = .now
    ) throws -> DevelopmentPreset? {
        guard canEditSideFile(.presets) else { return nil }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw DevelopmentPresetStoreError.emptyName }
        guard !builtInDevelopmentPresets.contains(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw DevelopmentPresetStoreError.reservedName(name)
        }

        var staged = customDevelopmentPresets
        let index = staged.firstIndex {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let existing = index.map { staged[$0] }
        let preset = DevelopmentPreset(
            version: existing?.version ?? DevelopmentPreset.currentVersion,
            id: existing?.id ?? UUID(),
            name: name,
            summary: summary.isEmpty ? L10n.text("用户自定义显影参数") : summary,
            adjustments: reusableAdjustments(from: adjustments),
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        if let index { staged[index] = preset } else { staged.append(preset) }
        return saveDevelopmentPresets(staged) ? preset : nil
    }

    @discardableResult
    private func importDevelopmentPresetData(
        _ data: Data, into staged: inout [DevelopmentPreset], missingLooks: inout [String], now: Date = .now
    ) throws -> Int {
        let document = try JSONDecoder().decode(DevelopmentPresetDocument.self, from: data)
        guard document.schemaVersion <= DevelopmentPresetDocument.currentSchemaVersion else {
            throw DevelopmentPresetStoreError.unsupportedSchema(document.schemaVersion)
        }

        var importedCount = 0
        for source in document.presets {
            var name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            if builtInDevelopmentPresets.contains(where: {
                $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                name = uniqueCustomPresetName(base: L10n.text("%@（自定义）", name), in: staged)
            }

            var reusable = reusableAdjustments(from: source.adjustments)
            if reusable.removeUnavailableColorLook(in: customColorLooks) {
                let filename = source.colorLookSourceFilename.map { "（\($0)）" } ?? ""
                missingLooks.append("“\(name)”\(filename)")
            }
            if let index = staged.firstIndex(where: {
                $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                staged[index].adjustments = reusable
                staged[index].colorLookSourceFilename = nil
                staged[index].summary = source.summary.isEmpty
                    ? L10n.text("导入的显影预设")
                    : source.summary
                staged[index].updatedAt = now
            } else {
                let preset = DevelopmentPreset(
                    name: name,
                    summary: source.summary.isEmpty ? L10n.text("导入的显影预设") : source.summary,
                    adjustments: reusable,
                    createdAt: source.createdAt,
                    updatedAt: now
                )
                staged.append(preset)
            }
            importedCount += 1
        }
        return importedCount
    }

    private var suggestedDevelopmentPresetName: StudioMessage {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return StudioMessage("studio.suggestPreset", "我的显影 %@", formatter.string(from: .now))
    }

    func reusableAdjustments(from adjustments: FilmAdjustments) -> FilmAdjustments {
        adjustments.reusablePresetAdjustments
    }

    internal func uniqueCustomPresetName(base: String, in presets: [DevelopmentPreset]) -> String {
        let existing = Set(presets.map { $0.name.lowercased() })
        guard existing.contains(base.lowercased()) else { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }

    func safeCatalogFilename(_ name: String, fallback: String) -> String {
        let invalid = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-_ "))
            .inverted
        let sanitized = name.components(separatedBy: invalid).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? fallback : sanitized
    }
}

package enum DevelopmentPresetStoreError: StudioMessageError {
    case emptyName
    case reservedName(String)
    case noImportablePresets
    case unsupportedSchema(Int)

    package var errorDescription: String? { notice.text }

    package var notice: StudioMessage {
        switch self {
        case .emptyName:
            StudioMessage("studio.emptyPreset", "显影预设名称不能为空。")
        case let .reservedName(name):
            StudioMessage("studio.reservedPreset", "“%@”是内置显影预设名称，请换一个名称。", name)
        case .noImportablePresets:
            StudioMessage("studio.noPresets", "文件中没有可导入的显影预设。")
        case let .unsupportedSchema(version):
            StudioMessage("studio.presetVersion", "预设文件版本 %@ 新于当前 JNL，请先升级软件。", version)
        }
    }
}
