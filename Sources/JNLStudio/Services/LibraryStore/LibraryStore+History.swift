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
    package var missingLooks: [String] = []
    package var unreadable = false
    package var canRestore = false
}

struct RollHistoryPreview: Sendable {
    let before: FilmRoll
    let after: FilmRoll
    let count: Int
    let missing: [String]

    init?(roll: FilmRoll, backup: HistoryBackup.Contents, allIDs: Set<UUID>, looks: Set<UUID>, now: Date = .now) {
        guard var old = backup.rolls.first(where: { $0.id == roll.id }) else { return nil }
        _ = old.upgradeSavedData()
        old.setRAWOrientationPolicy(roll.resolvedRAWOrientationPolicy)
        let saved = Dictionary(old.assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next = roll, changes = 0, unavailable = Set<String>()
        next.rollNotes = old.rollNotes
        for index in next.assets.indices {
            let current = roll.assets[index]
            guard var prior = saved[current.id] else { continue }
            // Current disk identity, relationships and export history win.
            prior.url = current.url
            prior.filename = current.filename
            prior.originalFileInfo = current.originalFileInfo
            prior.lastExport = current.lastExport
            prior.trashedAt = current.trashedAt
            prior.copyOf = current.copyOf
            prior.copyIndex = current.copyIndex
            prior.sourceAssetID = current.sourceAssetID
            prior.rawSourceOrientation = current.rawSourceOrientation
            prior.rawEXIFOrientation = current.rawEXIFOrientation
            next.assets[index] = prior
            if current != prior { changes += 1 }
        }
        // An emptied trash can be recovered without duplicating a photo
        // that has merely moved to another roll.
        var known = allIDs
        for var asset in old.assets where known.insert(asset.id).inserted {
            asset.trashedAt = now
            next.assets.append(asset)
            changes += 1
        }
        for asset in next.assets where saved[asset.id] != nil {
            if let id = asset.adjustments.colorLookID, !looks.contains(id) {
                unavailable.insert(backup.looks[id.uuidString] ?? id.uuidString)
            }
        }
        before = roll
        after = next
        count = changes
        missing = unavailable.sorted()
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
        guard let preview = historyPreview, rollHistory?.canRestore == true else { return }
        guard let index = rolls.firstIndex(where: { $0.id == preview.before.id }), rolls[index] == preview.before,
              !isLibraryWriteProtected, !isImporting, !isBatchRunning,
              Set(rolls.filter { $0.id != preview.before.id }.flatMap { $0.assets.map(\.id) })
                .isDisjoint(with: preview.after.assets.map(\.id)) else {
            closeRollHistory()
            alert = StudioMessage("studio.historyChanged", safetyText("studio.historyChanged", "胶卷已更改，请重新选择备份。"))
            return
        }
        guard registerUndo(safetyText("history.restore", "恢复这一卷")) else { return }
        closeRollHistory()
        rolls[index] = preview.after
        saveLibrary()
        Task { await selectRoll(preview.after.id, showing: selectedAssetID) }
    }
}
