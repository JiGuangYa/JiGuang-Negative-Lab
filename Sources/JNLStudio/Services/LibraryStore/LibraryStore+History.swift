import Foundation
import JNLCore

package struct RollHistory: Codable, Sendable {
    package let rollID: UUID
    package let name: String
    package let fromSettings: Bool
    package var dates: [Date] = []
    package var selected: Date?
    package var busy = true
    package var changed: Int?
    /// Photos that differ but are locked, so they stay as they are.
    package var locked = 0
    package var missingLooks: [String] = []
    package var unreadable = false
    package var canRestore = false
}

struct RollHistoryPreview: Sendable {
    let before: FilmRoll
    let after: FilmRoll
    let count: Int
    let missing: [String]
    let changed: [UUID]
    let locked: [UUID]
    private let backup: HistoryBackup.Contents

    init?(roll: FilmRoll, backup: HistoryBackup.Contents, allIDs: Set<UUID>, looks: Set<UUID>, now: Date = .now) {
        guard var old = backup.rolls.first(where: { $0.id == roll.id }) else { return nil }
        _ = old.upgradeSavedData()
        old.setRAWOrientationPolicy(roll.resolvedRAWOrientationPolicy)
        let saved = Dictionary(old.assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next = roll, changes: [UUID] = [], held: [UUID] = [], unavailable = Set<String>()
        next.rollNotes = old.rollNotes
        for index in next.assets.indices {
            let current = roll.assets[index]
            guard var prior = saved[current.id] else { continue }
            // A dated restore brings back development and culling. Current file,
            // capture time, frame identity and export history win.
            prior.url = current.url
            prior.filename = current.filename
            prior.importedAt = current.importedAt
            prior.capturedAt = current.capturedAt
            prior.originalFileInfo = current.originalFileInfo
            prior.lastExport = current.lastExport
            prior.trashedAt = current.trashedAt
            prior.sourceCrop = current.sourceCrop
            prior.sourceFrameIndex = current.sourceFrameIndex
            prior.copyOf = current.copyOf
            prior.copyIndex = current.copyIndex
            prior.sourceAssetID = current.sourceAssetID
            prior.rawSourceOrientation = current.rawSourceOrientation
            prior.rawEXIFOrientation = current.rawEXIFOrientation
            prior.dngPreviewRevision = current.dngPreviewRevision
            prior.sourceSHA256 = current.sourceSHA256 ?? prior.sourceSHA256
            // Notes typed since then stay; lost ones come back.
            prior.record = current.record ?? prior.record
            prior.isLocked = current.isLocked
            guard current != prior else { continue }
            // The versions of a photo share its framing and kind of film.
            let family = current.copyOf ?? current.id
            let sharesLocked = roll.assets.contains { ($0.copyOf ?? $0.id) == family && $0.isLocked == true }
            if current.isLocked == true
                || sharesLocked && !(prior.keepsFraming(of: current) && prior.filmKind == current.filmKind) {
                held.append(current.id)
                continue
            }
            next.assets[index] = prior
            changes.append(current.id)
        }
        // An emptied trash can be recovered without duplicating a photo
        // that has merely moved to another roll.
        var known = allIDs
        for var asset in old.assets where known.insert(asset.id).inserted {
            asset.trashedAt = now
            next.assets.append(asset)
            changes.append(asset.id)
        }
        for asset in next.assets where saved[asset.id] != nil && !held.contains(asset.id) {
            if let id = asset.adjustments.colorLookID, !looks.contains(id) {
                unavailable.insert(backup.looks[id.uuidString] ?? id.uuidString)
            }
        }
        before = roll
        after = next
        count = changes.count
        changed = changes
        locked = held
        missing = unavailable.sorted()
        self.backup = backup
    }

    /// The same restore on the roll as it is now, if it still is the one that
    /// was shown. A render may have measured a photo in the meantime.
    func renewed(for roll: FilmRoll, allIDs: Set<UUID>, looks: Set<UUID>) -> Self? {
        guard let next = Self(roll: roll, backup: backup, allIDs: allIDs, looks: looks),
              Set(next.changed) == Set(changed), next.locked == locked, next.missing == missing,
              roll.rollNotes == before.rollNotes,
              zip(roll.assets, before.assets).allSatisfy({
                  $0.adjustments == $1.adjustments && $0.rating == $1.rating && $0.isFavorite == $1.isFavorite
                      && $0.colorLabel == $1.colorLabel && $0.record == $1.record
              }) else { return nil }
        return next
    }
}

package extension LibraryStore {
    func openRollHistory(_ id: UUID, fromSettings: Bool = false) {
        guard let roll = activeRoll(id), canPerform(.rollHistory, source: .roll(id)) else { return }
        closeRollHistory()
        rollHistory = RollHistory(rollID: id, name: roll.name, fromSettings: fromSettings)
        let history = HistoryBackup(library: storage.library)
        historyTask = Task { [weak self] in
            let dates = await Task.detached { history.entries().map(\.date) }.value
            guard !Task.isCancelled else { return }
            self?.rollHistory?.dates = dates
            self?.rollHistory?.busy = false
        }
    }

    func inspectHistory(_ date: Date) {
        guard var draft = rollHistory, draft.dates.contains(date), let original = activeRoll(draft.rollID) else { return }
        historyTask?.cancel()
        historyPreview = nil
        draft.selected = date
        draft.busy = true
        draft.canRestore = false
        draft.changed = nil
        draft.locked = 0
        draft.missingLooks = []
        draft.unreadable = false
        rollHistory = draft
        let history = HistoryBackup(library: storage.library)
        let ids = Set(allAssets.map(\.id)), available = Set(customColorLooks.map(\.id))
        historyTask = Task { [weak self] in
            let work = Task.detached { () throws -> RollHistoryPreview? in
                guard let file = history.entries().first(where: { $0.date == date }) else { throw CocoaError(.fileReadNoSuchFile) }
                let saved = try HistoryBackup.read(file.url)
                try Task.checkCancellation()
                return RollHistoryPreview(roll: original, backup: saved, allIDs: ids, looks: available)
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self else { return }
            rollHistory?.busy = false
            switch result {
            case .failure: rollHistory?.unreadable = true
            case .success(let preview):
                historyPreview = preview
                rollHistory?.changed = preview?.count
                rollHistory?.locked = preview?.locked.count ?? 0
                rollHistory?.missingLooks = preview?.missing ?? []
                rollHistory?.canRestore = preview.map { $0.before != $0.after } ?? false
            }
        }
    }

    func closeRollHistory() {
        historyTask?.cancel()
        historyTask = nil
        historyPreview = nil
        rollHistory = nil
    }

    func restoreRollHistory() {
        guard let shown = historyPreview, rollHistory?.canRestore == true else { return }
        guard let index = rolls.firstIndex(where: { $0.id == shown.before.id }),
              let preview = shown.renewed(for: rolls[index], allIDs: Set(allAssets.map(\.id)), looks: Set(customColorLooks.map(\.id))),
              !isLibraryWriteProtected, !isImporting, !isBatchRunning,
              Set(rolls.filter { $0.id != preview.before.id }.flatMap { $0.assets.map(\.id) })
                .isDisjoint(with: preview.after.assets.map(\.id)) else {
            closeRollHistory()
            alert = StudioMessage("studio.historyChanged", safetyText("studio.historyChanged", "胶卷已更改，请重新选择备份。"))
            return
        }
        guard registerUndo(.init("history.restoreBackup", fallback: "从备份恢复胶卷", subject: preview.before.name),
                           changing: preview.changed.isEmpty ? nil : preview.changed) else { return }
        closeRollHistory()
        rolls[index] = preview.after
        saveLibrary()
        statusNotice = StudioMessage("studio.historyRestored", safetyText("studio.historyRestored", "已恢复 %@ 张照片"), preview.count)
            + leftLocked(preview.locked)
        Task { await selectRoll(preview.after.id, showing: selectedAssetID) }
    }
}
