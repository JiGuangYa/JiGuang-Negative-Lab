import Foundation
import JNLCore

// MARK: - Dust and scratch removal

package extension LibraryStore {
    static let healBrushRadiusDefaultsKey = "JNLHealBrushRadius"
    static let dustSensitivityDefaultsKey = "JNLDustSensitivity"

    static func storedHealBrushRadius(_ defaults: UserDefaults) -> Double {
        let stored = defaults.double(forKey: healBrushRadiusDefaultsKey)
        return stored > 0 ? HealSpot.clampedRadius(stored) : HealSpot.defaultRadius
    }

    static func storedDustSensitivity(_ defaults: UserDefaults) -> Double {
        guard defaults.object(forKey: dustSensitivityDefaultsKey) != nil else { return 0.0 }
        return min(1, max(0, defaults.double(forKey: dustSensitivityDefaultsKey)))
    }

    var selectedHealSpot: HealSpot? {
        guard let selectedHealSpotID else { return nil }
        return selectedAsset?.adjustments.resolvedHealSpots.first { $0.id == selectedHealSpotID }
    }

    var canEditHealSpots: Bool {
        guard let asset = selectedAsset else { return false }
        return selectedSection != .trash && !isSourceMissing(asset) && previewImage != nil
    }

    /// Spots that can be repaired inside: the picture aperture of a
    /// converted frame, otherwise the whole scan.
    private var healSourceArea: NormalizedRect? {
        selectedAsset?.isConverted == true ? selectedFraming?.scanArea(inside: true) : nil
    }

    func beginHealSpotEditing() {
        guard canEditHealSpots, !refuseHeld(framing: true) else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        selectedLocalAdjustmentID = nil
        spatialEditingMode = .healSpots
        refreshPreviewIfGeometryStale()
        statusNotice = StudioMessage("studio.brush", "点按灰尘或拖动涂抹划痕；拖动取样圈可手动选源")
    }

    func toggleHealSpotEditing() {
        if spatialEditingMode == .healSpots {
            finishSpatialEditing()
        } else {
            beginHealSpotEditing()
        }
    }

    /// Adds a spot (one point) or brush stroke (several points, source
    /// coordinates) and picks its source from the surroundings.
    func addHealSpot(points: [NormalizedPoint], id: UUID = UUID()) {
        guard spatialEditingMode == .healSpots, previewShowsSelectedPhoto,
              let asset = selectedAsset, !points.isEmpty else { return }
        guard asset.adjustments.resolvedHealSpots.count + pendingHealSpots.count < HealSpot.maximumCount else {
            statusNotice = StudioMessage("studio.healLimit", "每张最多 %@ 处除尘", HealSpot.maximumCount)
            return
        }
        var spot = HealSpot(
            id: id,
            points: Self.thinnedStroke(points),
            radius: healBrushRadius,
            mode: healSpotMode
        )
        spot.source = fallbackHealSource(for: spot)
        pendingHealSpots.append(spot)
        let existing = asset.adjustments.resolvedHealSpots
        let flatField = flatFieldProfile(for: asset)
        let area = healSourceArea
        statusNotice = StudioMessage("studio.finding", "正在寻找取样区域…")
        let request = UUID()
        healSourceTasks[request] = Task { [weak self] in
            guard let self else { return }
            defer { healSourceTasks[request] = nil }
            let suggested: NormalizedPoint?
            do {
                suggested = try await pipeline.suggestHealSource(
                    for: asset, spot: spot, otherSpots: existing, flatFieldProfile: flatField, allowedArea: area
                )
                try Task.checkCancellation()
            } catch {
                pendingHealSpots.removeAll { $0.id == spot.id }
                guard !(error is CancellationError), !Task.isCancelled,
                      selectedAssetID == asset.id, selectedAsset?.url == asset.url,
                      selectedAsset?.sourceCrop == asset.sourceCrop else { return }
                statusNotice = StudioMessage("studio.readFailed", "除尘读取失败，请重试")
                return
            }
            // Undo/redo and switching photos clear pending clicks
            // (`cancelDustTasks`); such a click is gone and must not come
            // back, nor register an undo step that would clear Redo.
            guard pendingHealSpots.contains(where: { $0.id == spot.id }) else { return }
            pendingHealSpots.removeAll { $0.id == spot.id }
            // The photo or its source changed meanwhile. Leaving the tool
            // right after a click still keeps that click's repair.
            guard selectedAssetID == asset.id,
                  let current = self.asset(withID: asset.id),
                  current.url == asset.url,
                  current.sourceCrop == asset.sourceCrop
            else { return }
            if let suggested { spot.source = suggested }
            guard registerUndo(spot.isStroke ? .init(.addStroke) : .init(.addSpot), changing: [asset.id], framing: true) else { return }
            mutateAsset(asset.id) { stored in
                var spots = stored.adjustments.resolvedHealSpots
                guard spots.count < HealSpot.maximumCount else { return }
                spots.append(spot)
                stored.adjustments.healSpots = spots
                stored.isEdited = true
            }
            selectedHealSpotID = spot.id
            schedulePreviewRender()
            statusNotice = suggested == nil
                ? StudioMessage("studio.near", "附近没有理想的取样区域，已就近取样；可拖动取样圈调整")
                : StudioMessage("studio.healed", "已修复；拖动取样圈可手动更换来源")
        }
    }

    func selectHealSpot(_ id: UUID?) {
        guard let id else {
            selectedHealSpotID = nil
            return
        }
        guard selectedAsset?.adjustments.resolvedHealSpots.contains(where: { $0.id == id }) == true else { return }
        selectedHealSpotID = id
    }

    /// Moves a spot's target; its source keeps the same offset.
    func moveHealSpot(_ id: UUID, anchor: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        updateHealSpot(id, actionName: "移动除尘点") { spot in
            spot = spot.moved(dx: anchor.x - spot.anchor.x, dy: anchor.y - spot.anchor.y)
        }
    }

    /// Chooses the source by hand.
    func setHealSpotSource(_ id: UUID, source: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        updateHealSpot(id, actionName: "更换除尘取样") { spot in
            spot.source = source.clamped()
            spot.isSourceManual = true
        }
    }

    func setSelectedHealSpotRadius(_ value: Double) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: "除尘半径") { $0.radius = HealSpot.clampedRadius(value) }
    }

    func setSelectedHealSpotFeather(_ value: Double) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: "除尘羽化") { $0.feather = min(1, max(0, value)) }
    }

    func setSelectedHealSpotOpacity(_ value: Double) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: "除尘不透明度") { $0.opacity = min(1, max(0, value)) }
    }

    func setSelectedHealSpotMode(_ mode: HealSpotMode) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: mode == .heal ? "除尘：修复" : "除尘：仿制") { $0.mode = mode }
    }

    /// Picks the selected spot's source automatically again.
    func repickSelectedHealSource() {
        guard let asset = selectedAsset, let spot = selectedHealSpot else { return }
        let others = asset.adjustments.resolvedHealSpots.filter { $0.id != spot.id }
        let flatField = flatFieldProfile(for: asset)
        let area = healSourceArea
        statusNotice = StudioMessage("studio.refinding", "正在重新寻找取样区域…")
        let request = UUID()
        healSourceTasks[request] = Task { [weak self] in
            guard let self else { return }
            defer { healSourceTasks[request] = nil }
            let suggested: NormalizedPoint?
            do {
                suggested = try await pipeline.suggestHealSource(
                    for: asset, spot: spot, otherSpots: others, flatFieldProfile: flatField, allowedArea: area
                )
            } catch {
                guard !(error is CancellationError), !Task.isCancelled,
                      selectedAssetID == asset.id, selectedAsset?.url == asset.url,
                      selectedAsset?.sourceCrop == asset.sourceCrop, selectedHealSpot == spot else { return }
                statusNotice = StudioMessage("studio.readFailed", "除尘读取失败，请重试")
                return
            }
            guard !Task.isCancelled, selectedAssetID == asset.id,
                  selectedAsset?.url == asset.url, selectedAsset?.sourceCrop == asset.sourceCrop else { return }
            guard let suggested else {
                statusNotice = StudioMessage("studio.best", "附近没有更合适的取样区域")
                return
            }
            // The spot was moved, resized, given a source by hand, undone or
            // deleted while the search ran: the answer is for a spot that
            // no longer exists as asked.
            guard self.asset(withID: asset.id)?.adjustments.resolvedHealSpots
                .first(where: { $0.id == spot.id }) == spot else { return }
            updateHealSpot(spot.id, actionName: "自动选源") { stored in
                stored.source = suggested
                stored.isSourceManual = false
            }
            statusNotice = StudioMessage("studio.changedSource", "已自动更换取样区域")
        }
    }

    func removeSelectedHealSpot() {
        guard let id = selectedHealSpotID, let asset = selectedAsset else { return }
        let spots = asset.adjustments.resolvedHealSpots
        guard let index = spots.firstIndex(where: { $0.id == id }) else { return }
        guard registerUndo("删除除尘点", changing: photoInView, framing: true) else { return }
        mutateSelectedAsset { stored in
            var remaining = stored.adjustments.resolvedHealSpots
            remaining.removeAll { $0.id == id }
            stored.adjustments.healSpots = remaining.isEmpty ? nil : remaining
            stored.isEdited = true
        }
        let remaining = selectedAsset?.adjustments.resolvedHealSpots ?? []
        selectedHealSpotID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
        schedulePreviewRender()
        statusNotice = StudioMessage("studio.removedSpot", "已删除除尘点")
    }

    /// Removes all spots, or only the detected ones.
    func removeHealSpots(detectedOnly: Bool) {
        guard let asset = selectedAsset else { return }
        let spots = asset.adjustments.resolvedHealSpots
        let remaining = detectedOnly ? spots.filter { !$0.origin.isDetected } : []
        guard remaining.count != spots.count else { return }
        guard registerUndo(detectedOnly ? "清除自动检测的除尘点" : .init(.clearDust), changing: photoInView, framing: true) else { return }
        mutateSelectedAsset { stored in
            stored.adjustments.healSpots = remaining.isEmpty ? nil : remaining
            stored.isEdited = true
        }
        if let selectedHealSpotID, !remaining.contains(where: { $0.id == selectedHealSpotID }) {
            self.selectedHealSpotID = nil
        }
        schedulePreviewRender()
        statusNotice = detectedOnly
            ? StudioMessage("studio.removedDetected", "已清除 %@ 处自动检测的除尘点", spots.count - remaining.count)
            : StudioMessage("studio.cleared", "已清除全部除尘点")
    }

    /// Detects dust automatically. With a trustworthy infrared channel the
    /// finds are repaired at once; visible-light finds are proposals to
    /// review and apply.
    func detectDust() {
        let selected = selectedAssets
        if selected.count > 1 {
            detectDustBatch(of: selected)
            return
        }
        guard canEditHealSpots, let asset = selectedAsset, !isDetectingDust else { return }
        guard !refuseHeld(framing: true) else { return }
        let existing = asset.adjustments.resolvedHealSpots
        guard existing.count < HealSpot.maximumCount else {
            statusNotice = StudioMessage("studio.healLimit", "每张最多 %@ 处除尘", HealSpot.maximumCount)
            return
        }
        let flatField = flatFieldProfile(for: asset)
        let framing = asset.isConverted ? selectedFraming : nil
        let area = framing?.scanArea(inside: false)
        let sensitivity = dustDetectionSensitivity
        let sourceAspect = previewCoordinateMapper.sourceAspect
        isDetectingDust = true
        statusNotice = metadata.mayHaveInfraredChannel ? StudioMessage("studio.readingIR", "正在读取红外通道检测灰尘…") : StudioMessage("studio.detecting", "正在检测灰尘与划痕…")
        dustDetectionTask?.cancel()
        dustDetectionGeneration &+= 1
        let generation = dustDetectionGeneration
        dustDetectionTask = Task { [weak self] in
            guard let self else { return }
            defer { if generation == dustDetectionGeneration { isDetectingDust = false } }
            do {
                let result = try await pipeline.detectDust(
                    for: asset,
                    flatFieldProfile: flatField,
                    sensitivity: sensitivity,
                    searchArea: area,
                    existing: existing, maxDimension: 3_000
                )
                #if JNL_STORE_DIAGNOSTICS
                await beforeDustCommit?(result.spots.count)
                #endif
                guard !Task.isCancelled, generation == dustDetectionGeneration else { return }
                guard selectedAssetID == asset.id, let current = self.asset(withID: asset.id),
                      current.url == asset.url, current.sourceCrop == asset.sourceCrop else { return }
                // Spots added or removed meanwhile stay; finds they already
                // cover are skipped.
                let currentSpots = current.adjustments.resolvedHealSpots
                let fresh = result.spots.filter { find in
                    // The searched area has corners outside of a tilted frame.
                    (framing?.canvas == nil || find.points.contains { framing?.showsPoint($0) == true }) &&
                    !currentSpots.contains { Self.healSpot($0, covers: find, sourceAspect: sourceAspect) }
                }
                let added = Array(fresh.prefix(max(0, HealSpot.maximumCount - currentSpots.count)))
                guard !added.isEmpty else {
                    statusNotice = result.infraredShowsPicture
                        ? StudioMessage("studio.irImage", "红外通道显示的是画面本身（黑白银盐胶片），可见光未发现明显灰尘")
                        : result.channel == .infrared ? StudioMessage("studio.noIR", "红外通道未发现新的灰尘") : StudioMessage("studio.noDust", "未发现明显灰尘")
                    return
                }
                let actionName: EditAction = result.channel == .infrared ? "红外除尘" : .init(.detect)
                guard registerUndo(actionName, changing: [asset.id], framing: true) else { return }
                mutateAsset(asset.id) { stored in
                    stored.adjustments.healSpots = stored.adjustments.resolvedHealSpots + added
                    stored.isEdited = true
                }
                // Show the finds in the heal tool, unless the user picked
                // another tool meanwhile (its sample would be dropped).
                if spatialEditingMode == .none { beginHealSpotEditing() }
                selectedHealSpotID = nil
                schedulePreviewRender()
                if result.channel == .infrared {
                    statusNotice = StudioMessage("studio.infrared", "红外通道检测并修复了 %@ 处；可逐个检查或删除", added.count)
                } else if result.infraredShowsPicture {
                    statusNotice = StudioMessage("studio.rejectedIR", "红外通道显示的是画面本身（黑白银盐胶片不透红外），已改用可见光检测：%@ 处候选待确认", added.count)
                } else {
                    statusNotice = StudioMessage("studio.visible", "可见光检测到 %@ 处候选（橙色虚线，尚未修复）；检查后点“应用候选”", added.count)
                }
            } catch {
                if error is CancellationError || Task.isCancelled { return }
                guard generation == dustDetectionGeneration, selectedAssetID == asset.id,
                      selectedAsset?.url == asset.url else { return }
                alert = .failure(error)
                statusNotice = StudioMessage("studio.dustFailed", "自动除尘失败")
            }
        }
    }

    /// Detects dust on a selection or a roll, keeping every photo's finds in
    /// the same undo step. Finished photos remain editable while later ones
    /// wait, and cancellation leaves the completed photos in place.
    func detectDustBatch(of supplied: [FilmAsset]? = nil) {
        guard !isBatchRunning, !isDetectingDust else { return }
        let scope = supplied ?? (selectedSection == .roll ? rollInView?.assets ?? [] : selectedAssets)
        let candidates = scope.filter {
            $0.trashedAt == nil && !isSourceMissing($0) && !isHeld($0.id, framing: true)
        }
        let candidateIDs = Set(candidates.map(\.id))
        let left = scope.filter { !candidateIDs.contains($0.id) }
        guard !candidates.isEmpty else {
            if let first = scope.first { statusNotice = hold(on: first.id, framing: true) ?? StudioMessage("studio.noDustPhotos", "当前范围没有可检测的照片") }
            else { statusNotice = StudioMessage("studio.selectFirst", "先选择一张照片") }
            return
        }
        let ids = candidates.map(\.id)
        guard registerUndo("批量自动除尘", changing: ids, framing: true) else { return }
        batchFailures = nil
        isShowingBatchFailures = false
        batchState = BatchOperationState(kind: .dust, total: ids.count, waiting: ids)
        batchLog.begin()
        isBatchUndone = false
        batchRolls = Set(rolls.filter { $0.assets.contains { ids.contains($0.id) } }.map(\.id))
        if isPhotoWaiting { finishSpatialEditing(silent: true) }
        isDetectingDust = true
        statusNotice = StudioMessage("studio.dustBatch", "正在检测 %@ 张照片的灰尘…", ids.count)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDustBatch(ids: ids, skipped: left.count)
        }
        dustDetectionTask = task
        batchTask = task
    }

    private func runDustBatch(ids: [UUID], skipped: Int) async {
        var found = 0
        var proposals = 0
        var failed = 0
        while !batchState.waiting.isEmpty {
            if Task.isCancelled { break }
            let id = selectedAssetID.flatMap { batchState.waiting.contains($0) ? $0 : nil } ?? batchState.waiting[0]
            defer { batchState.waiting.removeAll { $0 == id } }
            guard let asset = asset(withID: id) else { continue }
            batchState.currentFilename = asset.filename
            do {
                let framing = asset.filmAnalysis == nil ? nil : asset.framing(aspect: scanAspect(of: asset))
                let result = try await pipeline.detectDust(
                    for: asset,
                    flatFieldProfile: flatFieldProfile(for: asset),
                    sensitivity: dustDetectionSensitivity,
                    searchArea: framing?.scanArea(inside: false),
                    existing: asset.adjustments.resolvedHealSpots,
                    maxDimension: 3_000
                )
                try Task.checkCancellation()
                guard let currentAsset = self.asset(withID: id), currentAsset.url == asset.url,
                      currentAsset.sourceCrop == asset.sourceCrop,
                      !copyFamily(of: currentAsset).contains(where: { $0.isLocked == true }) else {
                    continue
                }
                let current = currentAsset.adjustments.resolvedHealSpots
                let aspect = scanAspect(of: asset)
                let fresh = result.spots.filter { find in
                    !current.contains { Self.healSpot($0, covers: find, sourceAspect: aspect) }
                }
                if !fresh.isEmpty {
                    recordingBatch([id]) {
                        mutateAsset(id) { stored in
                            stored.adjustments.healSpots = stored.adjustments.resolvedHealSpots + fresh
                            stored.isEdited = true
                        }
                    }
                    found += fresh.count
                    proposals += fresh.count { $0.needsReview }
                }
            } catch {
                if error is CancellationError || Task.isCancelled { break }
                failed += 1
            }
            batchState.completed += 1
            batchState.failed = failed
            if id == selectedAssetID { schedulePreviewRender() }
        }
        let cancelled = Task.isCancelled || batchState.isCancelling
        let completed = batchState.completed
        batchState = .idle
        if batchTask != nil { batchTask = nil }
        dustDetectionTask = nil
        isDetectingDust = false
        saveLibrary()
        if cancelled {
            statusNotice = StudioMessage("studio.dustBatchCancelled", "已取消，已检测 %@ 张，找到 %@ 处", completed, found)
        } else {
            statusNotice = StudioMessage("studio.dustBatchDone", "已检测 %@ 张，找到 %@ 处候选", completed, found)
        }
        if proposals > 0 {
            statusNotice += StudioMessage("studio.dustBatchReview", "，其中 %@ 处需要确认", proposals)
        }
        if skipped > 0 { statusNotice += StudioMessage("studio.dustBatchSkipped", "，跳过 %@ 张", skipped) }
        if failed > 0 { statusNotice += StudioMessage("studio.dustBatchFailed", "，%@ 张读取失败", failed) }
        if selectedAssetID.flatMap({ ids.contains($0) }) == true { await renderSelectedPreview() }
    }

    /// Proposed spots awaiting review on the selected photo.
    var healProposalCount: Int {
        selectedAsset?.adjustments.resolvedHealSpots.filter(\.needsReview).count ?? 0
    }

    /// Applies every proposed spot.
    func acceptHealProposals() {
        let requested = selectedAssetCount > 1 ? effectiveSelectionIDs : Set(photoInView)
        let locked = requested.filter { isHeld($0, framing: true) }
        let ids = requested.subtracting(locked)
        let counts = ids.compactMap { asset(withID: $0)?.adjustments.resolvedHealSpots.count(where: \.needsReview) }
        let count = counts.reduce(0, +)
        guard !ids.isEmpty else {
            if !locked.isEmpty { statusNotice = leftLocked(Array(locked)) }
            return
        }
        guard count > 0, registerUndo(.init(.applyDust), changing: Array(ids), framing: true) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.adjustments.healSpots = asset.adjustments.resolvedHealSpots.map { spot in
                    guard spot.needsReview else { return spot }
                    var accepted = spot
                    accepted.isEnabled = true
                    accepted.isPendingReview = false
                    return accepted
                }
                asset.isEdited = true
            }
        }
        schedulePreviewRender()
        statusNotice = StudioMessage("studio.accepted", "已应用 %@ 处除尘候选", count)
        if !locked.isEmpty { statusNotice += leftLocked(Array(locked)) }
    }

    /// Discards every proposed spot.
    func discardHealProposals() {
        let requested = selectedAssetCount > 1 ? effectiveSelectionIDs : Set(photoInView)
        let locked = requested.filter { isHeld($0, framing: true) }
        let ids = requested.subtracting(locked)
        let counts = ids.compactMap { asset(withID: $0)?.adjustments.resolvedHealSpots.count(where: \.needsReview) }
        let count = counts.reduce(0, +)
        guard !ids.isEmpty else {
            if !locked.isEmpty { statusNotice = leftLocked(Array(locked)) }
            return
        }
        guard count > 0, registerUndo(.init(.discardDust), changing: Array(ids), framing: true) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                let kept = asset.adjustments.resolvedHealSpots.filter { !$0.needsReview }
                asset.adjustments.healSpots = kept.isEmpty ? nil : kept
                asset.isEdited = true
            }
        }
        if let id = selectedHealSpotID, selectedAsset?.adjustments.resolvedHealSpots.contains(where: { $0.id == id }) != true {
            selectedHealSpotID = nil
        }
        schedulePreviewRender()
        statusNotice = StudioMessage("studio.discarded", "已丢弃 %@ 处除尘候选", count)
        if !locked.isEmpty { statusNotice += leftLocked(Array(locked)) }
    }

    /// Applies or withdraws the selected spot (proposals start withdrawn).
    func setSelectedHealSpotEnabled(_ enabled: Bool) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: enabled ? "应用除尘点" : "停用除尘点") { spot in
            guard spot.isEnabled != enabled || spot.needsReview else { return }
            spot.isEnabled = enabled
            spot.isPendingReview = false
        }
    }

    /// Whether `spot` already repairs where `find` is, measured in pixels of
    /// a frame whose width / height is `sourceAspect`.
    internal static func healSpot(_ spot: HealSpot, covers find: HealSpot, sourceAspect: Double) -> Bool {
        let width = 1_000 * max(1, sourceAspect)
        let height = width / max(0.000_1, sourceAspect)
        let repaired = spot.pixelSpot(imageWidth: Int(width), imageHeight: Int(height))
        let candidate = find.pixelSpot(imageWidth: Int(width), imageHeight: Int(height))
        return candidate.path.allSatisfy { repaired.distance(to: $0) <= repaired.radius }
    }

    func cancelDustTasks() {
        for task in healSourceTasks.values { task.cancel() }
        healSourceTasks.removeAll()
        dustDetectionTask?.cancel()
        dustDetectionTask = nil
        dustDetectionGeneration &+= 1
        isDetectingDust = false
        pendingHealSpots.removeAll()
    }

    /// The [ and ] keys size the brush for new spots (the selected spot
    /// keeps its own radius slider).
    func stepHealBrushRadius(larger: Bool) {
        healBrushRadius = HealSpot.clampedRadius(healBrushRadius * (larger ? 1.25 : 0.8))
    }

    private func updateHealSpot(_ id: UUID, actionName: EditAction, _ mutation: (inout HealSpot) -> Void) {
        guard let selectedAssetID,
              let current = selectedAsset?.adjustments.resolvedHealSpots.first(where: { $0.id == id })
        else { return }
        var proposed = current
        mutation(&proposed)
        proposed = proposed.clamped
        guard proposed != current else { return }
        guard registerUndo(actionName, coalescing: "heal|\(selectedAssetID)|\(id)|\(actionName.message.text)", changing: photoInView, framing: true) else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            var spots = asset.adjustments.resolvedHealSpots
            guard let index = spots.firstIndex(where: { $0.id == id }) else { return }
            spots[index] = proposed
            asset.adjustments.healSpots = spots
            asset.isEdited = true
        }
        schedulePreviewRender()
    }

    /// A source beside the target, toward the frame's center, until the
    /// automatic pick (or when none fits).
    private func fallbackHealSource(for spot: HealSpot) -> NormalizedPoint {
        let aspect = previewCoordinateMapper.sourceAspect
        let distance = 2.8 * spot.radius
        // Short side relative to width and height.
        let dx = aspect >= 1 ? distance / aspect : distance
        let dy = aspect >= 1 ? distance : distance * aspect
        let anchor = spot.anchor
        if abs(anchor.x - 0.5) >= abs(anchor.y - 0.5) {
            return NormalizedPoint(x: anchor.x + (anchor.x > 0.5 ? -dx : dx), y: anchor.y).clamped()
        }
        return NormalizedPoint(x: anchor.x, y: anchor.y + (anchor.y > 0.5 ? -dy : dy)).clamped()
    }

    /// Caps a brush stroke at `HealSpot.maximumPathPoints`, keeping its ends.
    static func thinnedStroke(_ points: [NormalizedPoint]) -> [NormalizedPoint] {
        let limit = HealSpot.maximumPathPoints
        guard points.count > limit, let last = points.last else { return points }
        let stride = Double(points.count - 1) / Double(limit - 1)
        return (0..<(limit - 1)).map { points[Int(Double($0) * stride)] } + [last]
    }
}
