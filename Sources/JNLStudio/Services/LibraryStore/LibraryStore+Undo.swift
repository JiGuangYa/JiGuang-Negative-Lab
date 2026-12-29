import Foundation
import JNLCore

// MARK: - Undo and redo

package struct EditStep: Codable, Identifiable, Sendable {
    package let id: UUID
    package let name: String
    package let nameParts: [StudioPhrase]
    package let date: Date
    package let position: Int
}

package extension LibraryStore {
    func clearEditHistory() {
        presetBlend = nil
        editHistory = []
        if !isBatchRunning { batchLog = BatchLog() }
        editPosition = 0
        removalStep = nil
        lastUndoCoalescingKey = nil
    }

    /// Only the visible list is bounded. The manager can still undo older edits.
    func recordStep(_ name: EditAction) -> Int {
        editHistory.removeAll { $0.position > editPosition }
        if undoManager?.continuesGroup == true, editHistory.last?.position == editPosition {
            editHistory.removeLast()
        } else {
            editPosition += 1
        }
        editHistory.append(EditStep(id: UUID(), name: name.message.text, nameParts: name.message.parts, date: .now, position: editPosition))
        if editHistory.count > 200 { editHistory.removeFirst() }
        return editPosition
    }

    func historyTitle(undo: Bool) -> String {
        let base = undo ? L10n.text("撤销") : L10n.text("重做")
        let target = undo && testStrip != nil ? L10n.catalogueTitle("windows.testStrip.title", fallback: "试条")
            : undo ? undoManager?.undoTitle : undoManager?.redoTitle
        guard let target else { return base }
        let format = undo ? L10n.catalogueTitle("history.undo", fallback: "撤销%@")
            : L10n.catalogueTitle("history.redo", fallback: "重做%@")
        return InterfaceText.fill(format, with: [target])
    }

    func jumpToStep(_ id: UUID) {
        guard !isBatchRunning, let undoManager,
              let target = editHistory.first(where: { $0.id == id })?.position else { return }
        isJumpingHistory = true
        defer {
            isJumpingHistory = false
            answer(statusNotice)
        }
        while editPosition != target {
            let before = editPosition
            if target < before { undoManager.undo() } else { undoManager.redo() }
            if before == editPosition || unwrittenSideFiles.contains(.albums) { break }
        }
    }

    func withBridgeGesture(_ group: String?, _ update: () -> Void) {
        activeDragID = group.flatMap(UUID.init(uuidString:))
        defer { activeDragID = nil }
        update()
    }

    /// SwiftUI owns the session lifetime. Scope coalescing to this event so
    /// cancellation needs no callback, even when the view disappears.
    func updateDrag<Origin>(
        _ session: inout DragSession<Origin>?, startingAt origin: @autoclosure () -> Origin,
        _ update: (Origin) -> Void
    ) {
        let drag = session ?? DragSession(start: origin())
        if session == nil { session = drag }
        activeDragID = drag.id
        defer { activeDragID = nil }
        update(drag.start)
    }

    /// Records the library as it is *before* a user edit. Calls that share a
    /// coalescing key within a short window (one slider or handle drag) form
    /// a single undo step.
    /// `changing` names the photos a step changes, and `picture` whether they
    /// look different afterwards, `framing` when it is in what the versions of a
    /// photo share. A step that names none may change anything.
    /// Returns false — and the caller must not mutate — when a running batch
    /// still has one of them before it, one of them is locked, or when none are named. What the batch
    /// writes after the step is kept when the step is undone, see `BatchLog`.
    @discardableResult
    func registerUndo(
        _ actionName: EditAction,
        coalescing key: String? = nil,
        snapshotRolls: [FilmRoll]? = nil,
        remembersRAWPolicy: Bool = false,
        keepsPreset: Bool = false,
        changing photos: [UUID]? = nil,
        picture: Bool = true,
        framing: Bool = false,
        undoNotice: StudioMessage? = nil
    ) -> Bool {
        if let photos {
            let reason = photos.lazy.compactMap { [self] in
                picture ? hold(on: $0, framing: framing) : isWaiting($0) ? waitingRefusal : nil
            }.first
            if let reason {
                statusNotice = reason
                return false
            }
        } else if isBatchRunning {
            let message = StudioMessage("studio.converting", "批量去色罩进行中，这一步要等它完成或取消。已完成的照片可以照常调整。")
            statusNotice = message
            if showingError == nil { alert = message }
            return false
        }
        defer { if !keepsPreset { presetBlend = nil } }
        cancelTestStrip()
        guard !isApplyingUndoSnapshot, let undoManager else { return true }
        let now = Date.now
        let key = key.map { control in activeDragID.map { "\($0)|\(control)" } ?? control }
        if let key,
           key == lastUndoCoalescingKey,
           activeDragID != nil || key.hasPrefix("speedEdit:") || now.timeIntervalSince(lastUndoRegistration) < 1.2 {
            lastUndoRegistration = now
            return true
        }
        lastUndoCoalescingKey = key
        lastUndoRegistration = now
        var snapshot = makeUndoSnapshot()
        if let snapshotRolls { snapshot.rolls = snapshotRolls }
        if remembersRAWPolicy { snapshot.lastRAWPolicy = lastRAWPolicy }
        let step = recordStep(actionName)
        undoManager.record(self, named: actionName) { store in
            store.applyUndoSnapshot(snapshot, actionName: actionName, step: step, undoNotice: undoNotice)
        }
        return true
    }

    internal var undoSelection: UndoSelection {
        UndoSelection(selectedRollID: selectedRollID, selectedSection: selectedSection,
                      selectedAlbumID: selectedAlbumID, selectedAssetID: selectedAssetID,
                      selectedAssetIDs: selectedAssetIDs)
    }

    internal func restoreSelection(_ snapshot: UndoSelection) {
        collectionNavigation &+= 1
        if let roll = activeRoll(snapshot.selectedRollID) {
            selectedRollID = roll.id
        } else if activeRoll(selectedRollID) == nil {
            selectedRollID = activeRolls.first?.id
        }
        // The album may have been deleted since.
        let album = hasAlbum(snapshot.selectedAlbumID) ? snapshot.selectedAlbumID : nil
        selectedAlbumID = album
        selectedSection = snapshot.selectedSection == .smartAlbum && album == nil ? .allPhotos : snapshot.selectedSection
        let visibleIDs = filteredAssets.map(\.id)
        let visibleSet = Set(visibleIDs)
        // Only restore what the current search and filters show.
        var selection = snapshot.selectedAssetIDs.intersection(visibleSet)
        let primary = snapshot.selectedAssetID.flatMap { visibleSet.contains($0) ? $0 : nil }
            ?? visibleIDs.first(where: selection.contains)
            ?? visibleIDs.first
        if selection.isEmpty, let primary { selection = [primary] }
        selectedAssetIDs = selection
        selectedAssetID = primary
        selectionAnchorID = primary
        placeDidChange()
    }

    private func makeUndoSnapshot() -> LibraryUndoSnapshot {
        LibraryUndoSnapshot(
            takenAt: .now,
            batch: batchLog.mark,
            presetBlend: presetBlend,
            rolls: rolls,
            colorLooks: customColorLooks,
            presets: customDevelopmentPresets,
            selection: undoSelection,
            photoAlbums: photoAlbums
        )
    }

    private func applyUndoSnapshot(_ snapshot: LibraryUndoSnapshot, actionName: EditAction, step: Int, undoNotice: StudioMessage?) {
        cancelTestStrip()
        speedEditSession = nil
        var current = makeUndoSnapshot()
        if let policy = snapshot.lastRAWPolicy {
            current.lastRAWPolicy = lastRAWPolicy
            lastRAWPolicy = policy
        }
        let isUndoing = undoManager?.isUndoing == true
        editPosition = isUndoing ? step - 1 : step
        undoManager?.record(self, named: actionName) { store in
            store.applyUndoSnapshot(current, actionName: actionName, step: step, undoNotice: undoNotice)
        }

        isApplyingUndoSnapshot = true
        defer { isApplyingUndoSnapshot = false }
        lastUndoCoalescingKey = nil
        // Going back to before the batch began ends it. Going back over an
        // edit made meanwhile does not.
        if isBatchRunning, snapshot.batch?.batch != batchLog.current {
            isBatchUndone = true
            cancelBatchOperation()
        }
        // A render started before the undo must not write its analysis back
        // over the restored state.
        invalidatePreviewRendering()
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        let tool = spatialEditingMode, maskID = selectedLocalAdjustmentID, focus = selectedAssetID
        spatialEditingMode = .none
        selectedLocalAdjustmentID = nil
        selectedHealSpotID = nil
        cancelDustTasks()
        let framed = isEditingFilmAperture
        isEditingFilmAperture = false
        isShowingOriginal = false

        // LUT catalog: re-add looks the snapshot had (undo of 删除 LUT) and
        // drop looks that existed when the snapshot was taken but were absent
        // from it (redo of 删除 LUT). Looks imported later are never removed.
        let knownLookIDs = Set(customColorLooks.map(\.id))
        let snapshotLookIDs = Set(snapshot.colorLooks.map(\.id))
        let restoredLooks = snapshot.colorLooks.filter { !knownLookIDs.contains($0.id) }
        let deletedLookIDs = Set(customColorLooks.filter {
            !snapshotLookIDs.contains($0.id) && $0.importedAt <= snapshot.takenAt
        }.map(\.id))
        if !restoredLooks.isEmpty || !deletedLookIDs.isEmpty {
            guard canEditSideFile(.looks) else { return }
            customColorLooks.removeAll { deletedLookIDs.contains($0.id) }
            customColorLooks.append(contentsOf: restoredLooks)
            sortColorLooks()
            // Undo spans multiple files. Preserve failed writes for the next flush.
            unwrittenSideFiles.insert(.looks)
            if customDevelopmentPresets.reconcileColorLooks(
                deleting: deletedLookIDs, restoring: Set(restoredLooks.map(\.id)), from: snapshot.presets
            ) {
                unwrittenSideFiles.insert(.presets)
            }
            retrySideFiles()
        }
        let displayedURL = previewAssetID.flatMap { asset(withID: $0)?.url }
        let retouched = isUndoing ? allAssets.filter { $0.isRetouched || $0.isStitched || $0.threeLightFrom != nil || $0.exposureBracketFrom != nil } : []
        rolls = keepingExports(keepingArrivals(batchLog.replaying(on: snapshot.rolls, since: snapshot.batch), since: snapshot.takenAt))
        if let previewAssetID, asset(withID: previewAssetID)?.url != displayedURL {
            clearPreview(message: .history(isUndoing, actionName))
            isAwaitingRelinkPreview = previewAssetID == selectedAssetID
        }
        let liveIDs = Set(allAssets.map(\.id))
        thumbnails = thumbnails.filter { liveIDs.contains($0.key) }

        if snapshot.photoAlbums != photoAlbums, canEditSideFile(.photoAlbums) {
            photoAlbums = snapshot.photoAlbums
            savePhotoAlbums()
        }
        restoreSelection(snapshot.selection)
        // A filter can hide some of the original targets while moving through history.
        presetBlend = snapshot.presetBlend.flatMap { selectedAssetIDs == Set($0.originals.keys) ? $0 : nil }
        filmAnalysis = selectedAsset?.filmAnalysis
        // Taking back one crop drag or dust stroke must not put the tool away.
        if let asset = selectedAsset, asset.id == focus, asset.isDeveloped {
            if framed, asset.isConverted, filmAnalysis != nil { isEditingFilmAperture = true }
            else if tool == .crop || tool == .healSpots { spatialEditingMode = tool }
            else if tool == .radialMask, asset.adjustments.resolvedLocalAdjustments.contains(where: { $0.id == maskID }) {
                selectedLocalAdjustmentID = maskID
                spatialEditingMode = tool
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()

        let message = (isUndoing ? undoNotice : nil) ?? StudioMessage.history(isUndoing, actionName) + keptRetouchFiles(retouched)
        statusNotice = message
        guard !isJumpingHistory else { return }
        Task { [weak self] in
            guard let self else { return }
            if selectedAssetID != nil {
                await renderSelectedPreview()
            } else {
                clearPreview(message: statusNotice)
            }
            await loadThumbnails()
            repeatAnswer(message)
        }
    }
}

/// One reversible state of the library. Value semantics keep snapshots cheap:
/// unchanged rolls and assets share storage with the live library.
private struct LibraryUndoSnapshot: Sendable {
    var takenAt: Date
    /// What the batch does later is not part of the snapshot.
    var batch: BatchLog.Mark?
    var presetBlend: PresetBlend?
    var lastRAWPolicy: RAWOrientationPolicy?
    var rolls: [FilmRoll]
    /// Merge catalog changes so undo preserves later imports and preset edits.
    var colorLooks: [ColorLook]
    var presets: [DevelopmentPreset]
    var selection: UndoSelection
    var photoAlbums: [PhotoAlbum]
}

struct UndoSelection: Sendable {
    var selectedRollID: UUID?
    var selectedSection: LibrarySection
    var selectedAlbumID: UUID?
    var selectedAssetID: UUID?
    var selectedAssetIDs: Set<UUID>
}

package struct DragSession<Origin> {
    package let start: Origin
    package let id = UUID()
}
