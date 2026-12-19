import AppKit
import JNLCore
import UniformTypeIdentifiers

// MARK: - Development presets and color looks

extension LibraryStore {
    var builtInDevelopmentPresets: [DevelopmentPreset] {
        DevelopmentPresetCatalog.builtIn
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
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        guard registerUndo(id == nil ? "移除 LUT" : "应用 LUT") else { return }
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
        } ?? "无 LUT"
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            await renderSelectedPreview()
            statusMessage = ids.count > 1
                ? "已对 \(ids.count) 张应用 \(lookName)"
                : "已应用 \(lookName)"
        }
    }

    func importColorLookWithPanel() {
        guard canEditSideFile(.looks) else { return }
        let panel = NSOpenPanel()
        panel.title = "导入 3D Cube LUT"
        panel.prompt = "导入"
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }

        importColorLooks(from: panel.urls)
    }

    func importColorLooks(from urls: [URL]) {
        guard canEditSideFile(.looks), !urls.isEmpty else { return }
        var staged = customColorLooks
        do {
            for url in urls { try staged.importCube(from: url) }
        } catch {
            reportSideFileFailure("LUT 导入失败：\(error.localizedDescription)")
            return
        }
        let last = staged.last
        staged.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard saveSideFile(ColorLookDocument(looks: staged), as: .looks) else { return }
        customColorLooks = staged
        if let last { applyColorLook(last.id) }
        statusMessage = "已导入 \(urls.count) 个 Cube LUT"
    }

    func deleteActiveColorLookWithConfirmation() {
        guard canEditSideFile(.looks) else { return }
        guard let look = activeColorLook else { return }
        let affectedCount = allAssets.filter { $0.adjustments.colorLookID == look.id }.count
        let presetCount = customDevelopmentPresets.filter { $0.adjustments.colorLookID == look.id }.count
        let alert = NSAlert()
        alert.messageText = "删除 LUT“\(look.name)”？"
        alert.informativeText = "删除后，\(affectedCount) 张照片和 \(presetCount) 个自定义预设将改用无 LUT，其他显影参数保持不变。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除 LUT")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        deleteColorLook(look)
    }

    func deleteColorLook(_ look: ColorLook) {
        guard canEditSideFile(.looks), customColorLooks.contains(where: { $0.id == look.id }),
              !refuseDuringBatch("删除 LUT") else { return }
        var presets = customDevelopmentPresets
        let affectsPresets = presets.reconcileColorLooks(deleting: [look.id])
        guard !affectsPresets || canEditSideFile(.presets) else { return }
        let staged = customColorLooks.filter { $0.id != look.id }
        guard saveSideFile(ColorLookDocument(looks: staged), as: .looks) else { return }
        if affectsPresets && !saveSideFile(DevelopmentPresetDocument(presets: presets), as: .presets) {
            // An earlier undo may have restored a look only in memory.
            if !saveSideFile(ColorLookDocument(looks: customColorLooks), as: .looks) {
                unwrittenSideFiles.insert(.looks)
                reportSideFileFailure("预设保存失败，LUT 目录恢复失败，将在下次保存时重试。")
            }
            return
        }
        // No suspension since the batch check. Undo must capture the old lists.
        guard registerUndo("删除 LUT") else { return }
        customColorLooks = staged
        if affectsPresets { customDevelopmentPresets = presets }
        // Publish once so removing a shared LUT invalidates library indexes once.
        var updated = rolls
        for rollIndex in updated.indices {
            for assetIndex in updated[rollIndex].assets.indices
            where updated[rollIndex].assets[assetIndex].adjustments.colorLookID == look.id {
                updated[rollIndex].assets[assetIndex].adjustments.colorLookID = nil
            }
        }
        rolls = updated
        syncActiveDevelopmentPreset()
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            await renderSelectedPreview()
            statusMessage = "已删除 LUT“\(look.name)”"
        }
    }

    func applyDevelopmentPreset(_ id: UUID) {
        guard
            selectedSection != .trash,
            let preset = developmentPreset(withID: id)
        else { return }

        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }

        isShowingOriginal = false
        isEditingFilmAperture = false
        guard registerUndo("应用显影预设") else { return }
        var adjustments = preset.adjustments
        let missingLook = adjustments.removeUnavailableColorLook(in: customColorLooks)
        for assetID in ids {
            mutateAsset(assetID) { asset in
                asset.adjustments = asset.adjustments.applyingPreset(adjustments)
                asset.isConverted = true
                asset.isEdited = true
            }
        }
        activeDevelopmentPresetID = missingLook ? nil : id
        if missingLook { partiallyAppliedPresetID = id }
        syncActiveDevelopmentPreset()
        saveLibrary()
        let filename = preset.colorLookSourceFilename.map { "（\($0)）" } ?? ""
        let message = missingLook
            ? "预设“\(preset.name)”引用的 LUT\(filename) 不在此图库中，已按无 LUT 套用"
            : ids.count > 1 ? "已对 \(ids.count) 张应用“\(preset.name)”" : "已应用“\(preset.name)”"
        if missingLook { showingError = message }

        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            await renderSelectedPreview()
            statusMessage = message
        }
    }

    func saveCurrentDevelopmentPresetWithPrompt() {
        guard canEditSideFile(.presets) else { return }
        guard let asset = selectedAsset, selectedSection != .trash else { return }

        let field = NSTextField(string: suggestedDevelopmentPresetName)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)

        let alert = NSAlert()
        alert.messageText = "存储当前显影预设"
        alert.informativeText = "保存去色罩、明暗、白平衡与齿孔设置；不保存每张照片的旋转和翻转。"
        alert.accessoryView = field
        alert.addButton(withTitle: "存储")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            guard let preset = try saveDevelopmentPreset(
                named: field.stringValue,
                adjustments: asset.adjustments
            ) else { return }
            activeDevelopmentPresetID = preset.id
            statusMessage = "已存储显影预设“\(preset.name)”"
        } catch {
            showingError = error.localizedDescription
        }
    }

    func importDevelopmentPresetWithPanel() {
        guard canEditSideFile(.presets) else { return }
        let panel = NSOpenPanel()
        panel.title = "导入 JNL 显影预设"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK else { return }

        importDevelopmentPresets(from: panel.urls)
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
                showingError = "显影预设导入失败，未导入任何预设。“\(url.lastPathComponent)”：\(error.localizedDescription)"
                return
            }
        }
        guard importedCount > 0 else { return }
        guard saveDevelopmentPresets(staged) else { return }
        retrySideFiles()
        syncActiveDevelopmentPreset()
        statusMessage = "已导入 \(importedCount) 个显影预设"
        if !missingLooks.isEmpty {
            statusMessage += "，已移除以下预设中不可用的 LUT 引用：" + missingLooks.joined(separator: "、")
            if showingError == nil { showingError = statusMessage }
        }
    }

    func exportActiveDevelopmentPresetWithPanel() {
        guard let preset = activeDevelopmentPreset else { return }

        let panel = NSSavePanel()
        panel.title = "导出 JNL 显影预设"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = safePresetFilename(preset.name) + ".jnlpreset.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }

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
            statusMessage = "已导出显影预设“\(preset.name)”"
        } catch {
            showingError = "显影预设导出失败：\(error.localizedDescription)"
        }
    }

    func renameActiveDevelopmentPresetWithPrompt() {
        guard canEditSideFile(.presets) else { return }
        guard let preset = activeDevelopmentPreset, !preset.isBuiltIn else { return }
        let field = NSTextField(string: preset.name)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        let alert = NSAlert()
        alert.messageText = "重命名显影预设"
        alert.accessoryView = field
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        renameDevelopmentPreset(preset.id, to: field.stringValue)
    }

    func renameDevelopmentPreset(_ id: UUID, to rawName: String) {
        guard canEditSideFile(.presets) else { return }
        guard let index = customDevelopmentPresets.firstIndex(where: { $0.id == id }) else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showingError = DevelopmentPresetStoreError.emptyName.localizedDescription
            return
        }
        guard !allDevelopmentPresets.contains(where: {
            $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            showingError = "已有名为“\(name)”的显影预设，请换一个名称。"
            return
        }
        var staged = customDevelopmentPresets
        staged[index].name = name
        staged[index].updatedAt = .now
        guard saveDevelopmentPresets(staged) else { return }
        statusMessage = "显影预设已重命名为“\(name)”"
    }

    func deleteActiveDevelopmentPresetWithConfirmation() {
        guard canEditSideFile(.presets) else { return }
        guard let preset = activeDevelopmentPreset, !preset.isBuiltIn else { return }

        let alert = NSAlert()
        alert.messageText = "删除显影预设“\(preset.name)”？"
        alert.informativeText = "已套用到照片上的非破坏性参数不会改变。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除预设")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        deleteDevelopmentPreset(preset)
    }

    func deleteDevelopmentPreset(_ preset: DevelopmentPreset) {
        guard canEditSideFile(.presets) else { return }
        guard !preset.isBuiltIn else { return }
        guard saveDevelopmentPresets(customDevelopmentPresets.filter { $0.id != preset.id }) else { return }
        activeDevelopmentPresetID = nil
        syncActiveDevelopmentPreset()
        statusMessage = "已删除显影预设“\(preset.name)”"
    }

    private func developmentPreset(withID id: UUID) -> DevelopmentPreset? {
        allDevelopmentPresets.first { $0.id == id }
    }

    func syncActiveDevelopmentPreset() {
        guard let adjustments = selectedAsset?.adjustments else {
            activeDevelopmentPresetID = nil
            return
        }

        if let current = activeDevelopmentPreset {
            var applied = current.adjustments
            if partiallyAppliedPresetID != nil {
                if applied.removeUnavailableColorLook(in: customColorLooks),
                   adjustments.matchesPreset(applied) { return }
            } else if adjustments.matchesPreset(applied) {
                return
            }
        }

        activeDevelopmentPresetID = (customDevelopmentPresets + builtInDevelopmentPresets)
            .first { adjustments.matchesPreset($0.adjustments) }?.id
    }

    @discardableResult
    func saveDevelopmentPreset(
        named rawName: String,
        adjustments: FilmAdjustments,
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
            summary: "用户自定义显影参数",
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
                name = uniqueCustomPresetName(base: "\(name)（自定义）", in: staged)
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
                    ? "导入的显影预设"
                    : source.summary
                staged[index].updatedAt = now
            } else {
                let preset = DevelopmentPreset(
                    name: name,
                    summary: source.summary.isEmpty ? "导入的显影预设" : source.summary,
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

    private var suggestedDevelopmentPresetName: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "我的显影 \(formatter.string(from: .now))"
    }

    func reusableAdjustments(from adjustments: FilmAdjustments) -> FilmAdjustments {
        adjustments.reusablePresetAdjustments
    }

    private func uniqueCustomPresetName(base: String, in presets: [DevelopmentPreset]) -> String {
        let existing = Set(presets.map { $0.name.lowercased() })
        guard existing.contains(base.lowercased()) else { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }

    private func safePresetFilename(_ name: String) -> String {
        let invalid = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-_ "))
            .inverted
        let sanitized = name.components(separatedBy: invalid).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? "JNL-Preset" : sanitized
    }
}

enum DevelopmentPresetStoreError: LocalizedError {
    case emptyName
    case reservedName(String)
    case noImportablePresets
    case unsupportedSchema(Int)

    var errorDescription: String? {
        switch self {
        case .emptyName:
            "显影预设名称不能为空。"
        case let .reservedName(name):
            "“\(name)”是内置显影预设名称，请换一个名称。"
        case .noImportablePresets:
            "文件中没有可导入的显影预设。"
        case let .unsupportedSchema(version):
            "预设文件版本 \(version) 新于当前 JNL，请先升级软件。"
        }
    }
}
