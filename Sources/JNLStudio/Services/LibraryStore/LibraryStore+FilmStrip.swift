import Foundation
import JNLCore

// MARK: - Film strip splitting and templates

package extension LibraryStore {
    var builtInFilmStripTemplates: [FilmStripTemplate] {
        StudioOptions.stripTemplates
    }

    var allFilmStripTemplates: [FilmStripTemplate] {
        builtInFilmStripTemplates + customFilmStripTemplates
    }

    func recommendedFilmStripTemplate(for draft: FilmStripSplitDraft) -> FilmStripTemplate? {
        FilmStripTemplateCatalog.recommendedTemplate(
            for: draft.automaticSegmentation,
            pixelSize: (Int(draft.previewPixelSize.width), Int(draft.previewPixelSize.height)),
            from: allFilmStripTemplates, rawCoordinates: draft.previewRAWCoordinates
        )
    }

    func importFilmStripTemplatesWithPanel() {
        guard canEditSideFile(.templates) else { return }
        importFilmStripTemplates(from: platform.choose(.importTemplates))
    }

    func importFilmStripTemplates(from urls: [URL]) {
        guard canEditSideFile(.templates), !urls.isEmpty else { return }
        var staged = pendingTemplates ?? customFilmStripTemplates
        var count = 0
        let now = Date.now
        for url in urls {
            do {
                let document = try FilmStripTemplateDocument.decodePortable(from: Data(contentsOf: url))
                for var template in document.templates {
                    func matches(_ other: FilmStripTemplate) -> Bool {
                        other.name.compare(template.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                    }
                    if builtInFilmStripTemplates.contains(where: matches) {
                        let base = template.name + L10n.catalogueTitle("split.customSuffix", fallback: "（自定义）")
                        template.name = base
                        var suffix = 2
                        while staged.contains(where: matches) {
                            template.name = "\(base) \(suffix)"
                            suffix += 1
                        }
                    }
                    template.updatedAt = now
                    if let index = staged.firstIndex(where: matches) {
                        template.name = staged[index].name
                        template.id = staged[index].id
                        template.createdAt = staged[index].createdAt
                        staged[index] = template
                    } else {
                        template.id = UUID()
                        staged.append(template)
                    }
                    count += 1
                }
            } catch {
                alert = StudioMessage("studio.importTemplateError", "分帧模板导入失败，未导入任何模板。“%@”：", url.lastPathComponent)
                    + .templateFailure(error)
                return
            }
        }
        guard saveFilmStripTemplates(staged) else { return }
        retrySideFiles()
        statusNotice = StudioMessage("studio.importedTemplates", "已导入 %@ 个分帧模板", count)
    }

    func exportFilmStripTemplateWithPanel(_ id: UUID) {
        guard let template = allFilmStripTemplates.first(where: { $0.id == id }) else { return }
        let name = safeCatalogFilename(template.name, fallback: "JNL-Template")
        guard let url = platform.choose(.exportTemplate(name + ".jnltemplate.json")).first else { return }
        exportFilmStripTemplate(template, to: url)
    }

    func exportFilmStripTemplate(_ template: FilmStripTemplate, to url: URL) {
        do {
            let document = FilmStripTemplateDocument(templates: [try template.portable()])
            try presetEncoder.encode(document).write(to: url, options: .atomic)
            statusNotice = StudioMessage("studio.exportedTemplate", "已导出分帧模板“%@”", template.name)
        } catch {
            alert = StudioMessage("studio.exportTemplateError", "分帧模板导出失败：") + .templateFailure(error)
        }
    }

    var canSplitSelectedFilmStrip: Bool {
        let candidates = filmStripSplitCandidates
        return selectedSection != .trash
            && !candidates.isEmpty
            && candidates.count == selectedAssets.count
            && !isBatchRunning
            && !isAnalyzingFilmStrip
    }

    var filmStripSplitCandidates: [FilmAsset] {
        guard selectedSection != .trash else { return [] }
        return selectedAssets.filter {
            !$0.isVirtualFrame && !isSourceMissing($0)
        }
    }

    func beginFilmStripSplit() {
        let sources = filmStripSplitCandidates
        guard
            canSplitSelectedFilmStrip,
            let asset = selectedAsset.flatMap({ selected in
                sources.first(where: { $0.id == selected.id })
            }) ?? sources.first
        else { return }
        let sourceIDs = sources.map(\.id)
        let sourceIDSet = Set(sourceIDs)
        guard !refuseLocked(allAssets.filter { $0.sourceAssetID.map(sourceIDSet.contains) == true }) else { return }
        let existingCount = allAssets.filter {
            $0.sourceAssetID.map(sourceIDSet.contains) == true
        }.count
        if existingCount > 0 {
            platform.prompt(.init(
                kind: .replaceStrip,
                title: sources.count > 1
                ? StudioMessage("studio.splitMany", "重新分割所选 %@ 张长条？", sources.count)
                : StudioMessage("studio.splitAgain", "重新分割“%@”？", asset.filename),
                message: StudioMessage("studio.replaceText", "现有 %@ 个虚拟画格会在确认新结果时被替换，链接的原片文件不会修改。", existingCount),
                accept: StudioMessage("studio.continue", "继续分割"),
                warning: true
            )) { [weak self] answer in
                guard let self, answer != nil, !isAnalyzingFilmStrip, !isBatchRunning,
                      filmStripSplitCandidates.map(\.id) == sourceIDs else { return }
                analyzeStrip(asset, sources: sources, existingCount: existingCount)
            }
        } else {
            analyzeStrip(asset, sources: sources, existingCount: 0)
        }
    }

    private func analyzeStrip(_ asset: FilmAsset, sources: [FilmAsset], existingCount: Int) {
        let sourceIDs = sources.map(\.id)
        isAnalyzingFilmStrip = true
        statusNotice = StudioMessage("studio.analyzingStrip", "正在识别长条底片画格…")
        Task { [weak self] in
            guard let self else { return }
            defer { isAnalyzingFilmStrip = false }
            do {
                let analyzed = try await pipeline.analyzeFilmStrip(
                    for: asset,
                    batchSources: sources.filter { $0.id != asset.id },
                    flatFieldProfile: flatFieldProfile(for: asset), previewMaxDimension: 1_600, analysisMaxDimension: 1_000
                )
                guard sources.allSatisfy({ self.asset(withID: $0.id)?.url == $0.url }) else { return }
                filmStripSplitDraft = FilmStripSplitDraft(
                    sourceAssetID: asset.id,
                    sourceURL: asset.url,
                    targetSourceAssetIDs: sourceIDs,
                    sourceFilename: asset.filename,
                    previewImage: analyzed.image,
                    previewPixelSize: CGSize(width: CGFloat(analyzed.image.width), height: CGFloat(analyzed.image.height)),
                    automaticSegmentation: analyzed.segmentation,
                    rawCoordinates: analyzed.rawCoordinates,
                    replacingFrameCount: existingCount
                )
                let scope = sources.count > 1 ? StudioMessage("studio.stripScope", "，将应用到 %@ 张长条", sources.count) : .empty
                statusNotice = analyzed.segmentation.hasUsableFrames
                    ? StudioMessage("studio.frames", "自动识别到 %@ 个画格", analyzed.segmentation.frames.count) + scope
                    : StudioMessage("studio.manual", "未找到稳定间隔，请手动设置画格") + scope
            } catch {
                alert = .failure(error)
                statusNotice = StudioMessage("studio.stripFailure", "长条底片识别失败")
            }
        }
    }

    func cancelFilmStripSplit() {
        filmStripSplitDraft = nil
        statusNotice = StudioMessage("studio.cancelStrip", "已取消分割")
    }

    private func stripSources(_ ids: [UUID]) -> [FilmAsset]? {
        var seen = Set<UUID>()
        let unique = ids.filter { seen.insert($0).inserted }
        let sources = unique.compactMap { asset(withID: $0) }
        guard !sources.isEmpty, sources.count == unique.count,
              sources.allSatisfy({ !$0.isVirtualFrame && !isSourceMissing($0) }) else { return nil }
        return sources
    }

    func commitAutomaticBatchFilmStrips(from draft: FilmStripSplitDraft) {
        guard draft.isBatch, !isBatchRunning, !isAnalyzingFilmStrip else { return }
        guard let sources = stripSources(draft.targetSourceAssetIDs), sources.allSatisfy({ $0.trashedAt == nil })
        else {
            alert = StudioMessage("studio.invalidStrip", "分割结果无效，请检查画格数量与边界。")
            return
        }

        filmStripSplitDraft = nil
        isAnalyzingFilmStrip = true
        statusNotice = StudioMessage("studio.batchAutoProgress", "正在逐条自动识别长条（%@/%@）…", 1, sources.count)
        Task { [weak self] in
            guard let self else { return }
            defer { isAnalyzingFilmStrip = false }

            var detections: [UUID: [FilmStripFrame]] = [:]
            var reasons: [UUID: StudioMessage] = [:]
            batchFailures = nil
            isShowingBatchFailures = false
            for (offset, source) in sources.enumerated() {
                let segmentation: FilmStripSegmentation
                if source.id == draft.sourceAssetID && source.url == draft.sourceURL {
                    segmentation = draft.automaticSegmentation
                } else {
                    guard asset(withID: source.id)?.url == source.url else { continue }
                    statusNotice = StudioMessage("studio.batchAutoProgress", "正在逐条自动识别长条（%@/%@）…",
                                                 offset + 1, sources.count)
                    do {
                        segmentation = try await pipeline.analyzeFilmStrip(
                            for: source, batchSources: [], flatFieldProfile: flatFieldProfile(for: source),
                            previewMaxDimension: 256, analysisMaxDimension: 1_000
                        ).segmentation
                    } catch {
                        reasons[source.id] = .failure(error)
                        continue
                    }
                }
                guard segmentation.hasUsableFrames else {
                    reasons[source.id] = StudioMessage("studio.stripUnclear", "没有识别到稳定画格")
                    continue
                }
                detections[source.id] = FilmStripLayout.reindexed(segmentation.frames, axis: segmentation.axis)
            }

            // A relink, removal or undo during any later decode can invalidate
            // even the first result. Revalidate all targets at the commit boundary.
            let layouts = sources.compactMap { source -> (UUID, [FilmStripFrame])? in
                guard let frames = detections[source.id], let current = self.asset(withID: source.id),
                      current.url == source.url, !current.isVirtualFrame, current.trashedAt == nil,
                      !self.isSourceMissing(current) else { return nil }
                return (source.id, frames)
            }
            let split = Set(layouts.map(\.0))
            let left = sources.filter { !split.contains($0.id) }.map {
                BatchFailures.Photo($0, reasons[$0.id] ?? StudioMessage("studio.stripChanged", "识别期间原片已离线或更改"))
            }
            batchFailures = BatchFailures(.splitting, left)
            guard !layouts.isEmpty else {
                let failure = StudioMessage("studio.batchAutoFailed", "所选长条均未识别到稳定画格，请改用共用布局或手动分割。")
                alert = failure
                statusNotice = failure
                return
            }
            commitStripLayouts(layouts, automaticTotal: sources.count)
        }
    }

    func commitFilmStripFrames(
        sourceAssetIDs: [UUID],
        axis: FilmStripAxis,
        frames: [FilmStripFrame],
        rawCoordinates: FilmStripRAWCoordinates? = nil
    ) {
        let safeFrames = FilmStripLayout.reindexed(frames, axis: axis, preservingNumbers: rawCoordinates != nil)
        guard FilmStripLayout.isUsable(safeFrames, axis: axis), let sources = stripSources(sourceAssetIDs) else {
            alert = StudioMessage("studio.invalidStrip", "分割结果无效，请检查画格数量与边界。")
            return
        }

        commitStripLayouts(sources.map { source in
            (source.id, FilmStripLayout.mapped(
                safeFrames, from: rawCoordinates, to: filmStripSplitDraft?.rawCoordinates[source.id]
            ))
        })
    }

    private func commitStripLayouts(
        _ layouts: [(sourceID: UUID, frames: [FilmStripFrame])], automaticTotal: Int? = nil
    ) {
        var removedIDs = Set<UUID>()
        var createdChildren: [FilmAsset] = []
        var affectedRollIDs = Set<UUID>()
        let action: EditAction = automaticTotal == nil ? .init(.split)
            : .init("split.batchAutoUndo", fallback: "逐条自动分割长条")
        let sources = Set(layouts.map(\.sourceID))
        guard !refuseLocked(allAssets.filter { $0.sourceAssetID.map(sources.contains) == true }), registerUndo(action) else { return }

        for (sourceID, targetFrames) in layouts {
            guard
                let rollIndex = rolls.firstIndex(where: { roll in
                    roll.assets.contains(where: { $0.id == sourceID })
                }),
                let source = rolls[rollIndex].assets.first(where: { $0.id == sourceID })
            else { continue }

            removedIDs.formUnion(
                rolls[rollIndex].assets
                    .filter { $0.sourceAssetID == sourceID }
                    .map(\.id)
            )
            rolls[rollIndex].assets.removeAll { $0.sourceAssetID == sourceID }
            guard let sourceIndex = rolls[rollIndex].assets.firstIndex(where: { $0.id == sourceID }) else {
                continue
            }

            let sourceExtension = source.url.pathExtension
            let children = targetFrames.enumerated().map { offset, frame in
                let frameNumber = offset + 1
                let displayName = "\(source.filenameStem)-帧\(String(format: "%02d", frameNumber))"
                    + (sourceExtension.isEmpty ? "" : ".\(sourceExtension)")
                var child = FilmAsset(
                    url: source.url,
                    filename: displayName,
                    importedAt: source.importedAt,
                    capturedAt: source.capturedAt,
                    isFavorite: source.isFavorite,
                    rating: source.rating,
                    colorLabel: source.colorLabel,
                    isConverted: source.isConverted,
                    isEdited: source.isEdited,
                    adjustments: source.adjustments.adjustmentsForVirtualFrame,
                    filmAnalysis: nil,
                    sourceCrop: frame.crop,
                    sourceAssetID: source.id,
                    sourceFrameIndex: frameNumber,
                    rawSourceOrientation: source.rawSourceOrientation,
                    rawEXIFOrientation: source.rawEXIFOrientation,
                    originalFileInfo: source.originalFileInfo
                )
                child.isSlide = source.isSlide
                child.dngPreviewRevision = source.dngPreviewRevision
                child.retouchedFrom = source.retouchedFrom
                child.stitchedFrom = source.stitchedFrom
                child.threeLightFrom = source.threeLightFrom
                child.exposureBracketFrom = source.exposureBracketFrom
                child.isBlackAndWhite = source.isBlackAndWhite
                child.otherMonochrome = source.otherMonochrome
                return child
            }
            rolls[rollIndex].assets.insert(contentsOf: children, at: sourceIndex + 1)
            createdChildren.append(contentsOf: children)
            affectedRollIDs.insert(rolls[rollIndex].id)
        }

        thumbnails = thumbnails.filter { !removedIDs.contains($0.key) }
        let childIDs = Set(createdChildren.map(\.id))
        selectedRollID = affectedRollIDs.count == 1 ? affectedRollIDs.first : selectedRollID
        selectedSection = affectedRollIDs.count == 1 ? .roll : .allPhotos
        let notice = revealCreated(createdChildren)
        selectedAssetID = createdChildren.first?.id
        selectedAssetIDs = childIDs
        selectionAnchorID = createdChildren.first?.id
        syncActiveDevelopmentPreset()
        filmStripSplitDraft = nil
        isShowingOriginal = false
        saveLibrary()
        let summary: StudioMessage
        if let automaticTotal, automaticTotal > layouts.count {
            summary = StudioMessage("studio.batchAutoPartial", "已逐条自动将 %@/%@ 张长条创建为 %@ 个无损画格，%@ 张未识别到稳定画格已保留原样",
                                    layouts.count, automaticTotal, createdChildren.count, automaticTotal - layouts.count)
            if alert == nil { alert = summary }
        } else if automaticTotal != nil {
            summary = StudioMessage("studio.batchAutoDone", "已逐条自动将 %@ 张长条创建为 %@ 个无损画格", layouts.count, createdChildren.count)
        } else {
            summary = layouts.count > 1
                ? StudioMessage("studio.strips", "已将 %@ 张长条创建为 %@ 个无损画格", layouts.count, createdChildren.count)
                : StudioMessage("studio.virtual", "已创建 %@ 个无损虚拟画格", createdChildren.count)
        }
        let completion = notice + summary
        statusNotice = completion

        let primaryID = selectedAssetID
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            guard selectedAssetID == primaryID else { return }
            await renderSelectedPreview()
            if selectedAssetID == primaryID && selectedAssetIDs == childIDs { repeatAnswer(completion) }
        }
    }

    /// New photos must not disappear behind the current search or filter.
    func revealCreated(_ created: [FilmAsset]) -> StudioMessage {
        guard libraryFilter.isActive || !searchText.isEmpty,
              !Set(created.map(\.id)).isSubset(of: Set(filteredAssets.map(\.id))) else { return .empty }
        let filter = libraryFilter.revealing(created)
        let notice = searchText.isEmpty ? StudioMessage("studio.filters", "已清除筛选以显示新画格。")
            : filter == libraryFilter ? StudioMessage("studio.search", "已清除搜索以显示新画格。") : StudioMessage("studio.filtersSearch", "已清除搜索和筛选以显示新画格。")
        searchText = ""
        libraryFilter = filter
        return notice
    }

    func saveFilmStripTemplateWithPrompt(
        axis: FilmStripAxis,
        frames: [FilmStripFrame],
        onSave: @escaping @MainActor (FilmStripTemplate) -> Void
    ) {
        guard canEditSideFile(.templates) else { return }
        guard FilmStripLayout.isUsable(frames, axis: axis) else {
            alert = StudioMessage("studio.invalidLayout", "当前分帧边界无效，无法存储为模板。")
            return
        }

        platform.prompt(.init(
            kind: .saveTemplate,
            title: StudioMessage("studio.saveTemplate", "存储当前分帧模板"),
            message: StudioMessage("studio.templateText", "模板保存所有已微调边界，可快速应用到同一翻拍机位的其他长条。"),
            accept: StudioMessage("studio.save", "存储"),
            initialText: suggestedFilmStripTemplateName(frameCount: frames.count)
        )) { [weak self] input in
            guard let self, let input else { return }

            do {
                guard case .saved(let template) = try saveFilmStripTemplate(
                    named: input,
                    axis: axis,
                    frames: frames
                ) else { return }
                statusNotice = StudioMessage("studio.savedLayout", "已存储分帧模板“%@”", template.name)
                onSave(template)
            } catch {
                alert = .failure(error)
                return
            }
        }
    }

    func deleteFilmStripTemplateWithConfirmation(_ id: UUID) {
        guard canEditSideFile(.templates) else { return }
        guard let template = customFilmStripTemplates.first(where: { $0.id == id }) else { return }
        platform.prompt(.init(
            kind: .deleteTemplate,
            title: StudioMessage("studio.removeTemplate", "删除分帧模板“%@”？", template.name),
            message: StudioMessage("studio.removeTemplateText", "已使用该模板创建的虚拟画格不会改变。"),
            accept: StudioMessage("studio.deleteTemplate", "删除模板"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil else { return }

            deleteFilmStripTemplate(id)
        }
    }

    func deleteFilmStripTemplate(_ id: UUID) {
        guard canEditSideFile(.templates),
              let template = customFilmStripTemplates.first(where: { $0.id == id }) else { return }
        let staged = (pendingTemplates ?? customFilmStripTemplates).filter { $0.id != id }
        guard saveFilmStripTemplates(staged) else { return }
        statusNotice = StudioMessage("studio.removedLayout", "已删除分帧模板“%@”", template.name)
    }

    @discardableResult
    func saveFilmStripTemplate(
        named rawName: String,
        axis: FilmStripAxis,
        frames: [FilmStripFrame],
        now: Date = .now
    ) throws -> FilmStripTemplateSaveResult {
        guard canEditSideFile(.templates) else { return .rejected }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw FilmStripTemplateStoreError.emptyName }
        guard !builtInFilmStripTemplates.contains(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw FilmStripTemplateStoreError.reservedName(name)
        }

        let coordinates = filmStripSplitDraft?.previewRAWCoordinates
        let reusableFrames = FilmStripLayout.reindexed(frames, axis: axis, preservingNumbers: coordinates != nil).map {
            FilmStripFrame(index: $0.index, crop: $0.crop, confidence: 1)
        }
        guard FilmStripLayout.isUsable(reusableFrames, axis: axis) else {
            throw FilmStripTemplateStoreError.invalidLayout
        }

        var staged = pendingTemplates ?? customFilmStripTemplates
        let index = staged.firstIndex {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let existing = index.map { staged[$0] }
        let template = FilmStripTemplate(
            version: existing?.version ?? FilmStripTemplate.currentVersion,
            id: existing?.id ?? UUID(),
            name: name,
            summary: L10n.text("用户自定义 %@ 格分帧边界", reusableFrames.count),
            axis: axis,
            frames: reusableFrames,
            rawCoordinates: coordinates,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        if let index { staged[index] = template } else { staged.append(template) }
        if saveFilmStripTemplates(staged) { return .saved(template) }
        guard libraryLockMessage == nil else { return .rejected }
        // Preserve quit-time retry without advertising a template that is not on disk.
        pendingTemplates = staged
        if let alert { reportSideFileFailure(alert + StudioMessage("studio.retry", " 下次保存或退出时会重试。")) }
        unwrittenSideFiles.insert(.templates)
        return .pending(template.id)
    }

    private func suggestedFilmStripTemplateName(frameCount: Int) -> StudioMessage {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return StudioMessage("studio.suggestTemplate", "我的 %@ 格布局 %@", frameCount, formatter.string(from: .now))
    }
}

private extension StudioMessage {
    static func templateFailure(_ error: Error) -> StudioMessage {
        guard let validation = error as? FilmStripTemplateDocument.ValidationError else { return .failure(error) }
        return switch validation {
        case .emptyDocument: StudioMessage("studio.noTemplates", "文件中没有可导入的分帧模板。")
        case .emptyName: FilmStripTemplateStoreError.emptyName.notice
        case .invalidLayout: FilmStripTemplateStoreError.invalidLayout.notice
        case .unsupportedSchema(let version): FilmStripTemplateStoreError.unsupportedSchema(version).notice
        }
    }
}

package enum FilmStripTemplateStoreError: StudioMessageError {
    case emptyName
    case reservedName(String)
    case invalidLayout
    case unsupportedSchema(Int)

    package var errorDescription: String? { notice.text }

    package var notice: StudioMessage {
        switch self {
        case .emptyName:
            StudioMessage("studio.emptyLayout", "分帧模板名称不能为空。")
        case let .reservedName(name):
            StudioMessage("studio.reservedLayout", "“%@”是内置分帧模板名称，请换一个名称。", name)
        case .invalidLayout:
            StudioMessage("studio.badLayout", "分帧边界重叠或过小，无法存储为模板。")
        case let .unsupportedSchema(version):
            StudioMessage("studio.layoutVersion", "分帧模板文件版本 %@ 新于当前 JNL，请先升级软件。", version)
        }
    }
}

package struct FilmStripSplitDraft: Identifiable {
    package var sourceAssetID: UUID
    package var sourceURL: URL
    package var targetSourceAssetIDs: [UUID]
    package var sourceFilename: String
    package var previewImage: StudioImage
    package var previewPixelSize: CGSize
    package var automaticSegmentation: FilmStripSegmentation
    package var rawCoordinates: [UUID: FilmStripRAWCoordinates]
    package var replacingFrameCount: Int

    package var id: UUID { sourceAssetID }

    package var targetCount: Int { targetSourceAssetIDs.count }

    package var isBatch: Bool { targetCount > 1 }

    package var previewRAWCoordinates: FilmStripRAWCoordinates? { rawCoordinates[sourceAssetID] }

    package var suggestedFrameCount: Int {
        if automaticSegmentation.hasUsableFrames {
            return automaticSegmentation.frames.count
        }
        let long = max(previewPixelSize.width, previewPixelSize.height)
        let short = max(1, min(previewPixelSize.width, previewPixelSize.height))
        let counts = StudioOptions.stripCounts
        return min(counts.upperBound, max(counts.lowerBound, Int((long / short / 1.45).rounded())))
    }
}
