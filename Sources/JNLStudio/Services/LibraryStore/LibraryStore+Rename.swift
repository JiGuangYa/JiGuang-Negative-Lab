import Foundation
import JNLCore

package struct RenameRow: Codable, Equatable, Identifiable {
    package let id: UUID
    package let before: String
    package let after: String
}

package struct RenameDraft: Codable, Equatable {
    package let template: String
    package var rows: [RenameRow] = []
    package var offline = 0
    package var conflict = false
    package var canApply = false
}

struct FileRename: Codable, Equatable {
    let from: URL
    let to: URL
    let identity: OriginalIdentity

    var inverse: Self { Self(from: to, to: from, identity: identity) }

    static func validate(_ moves: [Self]) throws {
        var targets = Set<String>(), sources = Set<URL>()
        for move in moves {
            guard sources.insert(move.from).inserted,
                  targets.insert(move.to.path.lowercased()).inserted,
                  !FileManager.default.fileExists(atPath: move.to.path),
                  try OriginalIdentity(move.from) == move.identity else { throw CocoaError(.fileWriteFileExists) }
        }
    }

    enum Failure: Error { case rollback }

    static func perform(_ moves: [Self], canMove: () -> Bool = { true }, commit: () throws -> Void) throws {
        try validate(moves)
        var completed: [Self] = []
        do {
            for move in moves {
                guard canMove() else { throw CocoaError(.fileWriteNoPermission) }
                try move.identity.move(move.from, to: move.to)
                completed.append(move)
            }
            try commit()
        } catch {
            var failed = false
            for move in completed.reversed() {
                do { try move.identity.move(move.to, to: move.from) }
                catch { failed = true }
            }
            if failed { throw Failure.rollback }
            throw error
        }
    }
}

package extension LibraryStore {
    var canRenameFiles: Bool {
        selectedSection != .trash && !effectiveSelectionIDs.isEmpty && !isLibraryWriteProtected && !blocksUpdateRestart
    }

    func beginRename() {
        guard canRenameFiles else { return }
        renameDate = .now
        updateRename("{roll}-{seq}")
    }

    func updateRename(_ template: String) {
        let plan = renamePlan(String(template.prefix(160)))
        renameDraft = plan.draft
        renameMoves = plan.moves
    }

    func closeRename() {
        renameDraft = nil
        renameMoves = []
    }

    private func renamePlan(_ template: String) -> (draft: RenameDraft, moves: [FileRename]) {
        var draft = RenameDraft(template: template)
        var moves: [FileRename] = []
        var seen = Set<URL>()
        var sidecars: [URL: [String: [URL]]] = [:]
        let files = FileManager.default
        let catalogued = Set(allAssets.map { $0.url.standardizedFileURL.path.lowercased() })
        let selected = selectedAssets
        // A shared `frame.xmp` belongs to the RAW even when only its paired
        // JPEG is selected. Look across the whole library so renaming that
        // JPEG never steals the RAW's sidecar.
        var rawStems = Set(allAssets.map(\.url).filter(StudioGeometry.isRAW).map {
            $0.standardizedFileURL.deletingPathExtension().path.lowercased()
        })
        for asset in selected {
            let original = asset.url.standardizedFileURL
            guard seen.insert(original).inserted else { continue }
            guard files.fileExists(atPath: original.path) else { draft.offline += 1; continue }
            var values = exportTemplateValues(for: asset, sequence: draft.rows.count + 1, date: renameDate)
            let stem = original.deletingPathExtension()
            values["name"] = stem.lastPathComponent
            let name = ExportFilenameTemplate.render(template, values: values) + "." + original.pathExtension
            let target = original.deletingLastPathComponent().appendingPathComponent(name)
            draft.rows.append(RenameRow(id: asset.id, before: original.lastPathComponent, after: name))
            guard original != target else { continue }
            if catalogued.contains(target.path.lowercased()) { draft.conflict = true }
            do {
                moves.append(try FileRename(from: original, to: target, identity: OriginalIdentity(original)))
                // Lightroom uses frame.xmp. Some applications use frame.nef.xmp.
                let folder = original.deletingLastPathComponent()
                if sidecars[folder] == nil {
                    let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    rawStems.formUnion(entries.filter(StudioGeometry.isRAW).map {
                        $0.standardizedFileURL.deletingPathExtension().path.lowercased()
                    })
                    sidecars[folder] = Dictionary(grouping: entries.filter { $0.pathExtension.lowercased() == "xmp" }) {
                        $0.deletingPathExtension().lastPathComponent.lowercased()
                    }
                }
                for (old, new) in [(stem, target.deletingPathExtension()), (original, target)] {
                    // A paired JPEG has its own appended sidecar. The shared
                    // stem belongs to the RAW, even when the JPEG comes first.
                    if old == stem && !StudioGeometry.isRAW(original) && rawStems.contains(stem.path.lowercased()) { continue }
                    let matches = sidecars[folder]?[old.lastPathComponent.lowercased()] ?? []
                    if matches.count > 1 || sidecars[folder]?[new.lastPathComponent.lowercased()] != nil {
                        draft.conflict = true
                    }
                    if let sidecar = matches.first {
                        moves.append(try FileRename(from: folder.appendingPathComponent(sidecar.lastPathComponent),
                                                    to: new.appendingPathExtension(sidecar.pathExtension),
                                                    identity: OriginalIdentity(sidecar)))
                    }
                }
            } catch { draft.conflict = true }
        }
        do { try FileRename.validate(moves) } catch { draft.conflict = true }
        draft.canApply = !draft.conflict && !moves.isEmpty && !template.trimmingCharacters(in: .whitespaces).isEmpty
        return (draft, moves)
    }

    func applyRename() {
        guard canRenameFiles, let draft = renameDraft, draft.canApply else { return }
        let plan = renamePlan(draft.template)
        guard plan.draft == draft, plan.moves == renameMoves else {
            updateRename(draft.template)
            alert = StudioMessage("studio.renameChanged", "文件已更改，请重新核对文件名。")
            return
        }
        if renameFiles(plan.moves) {
            closeRename()
            statusNotice = StudioMessage("studio.renamedFiles", "已重命名 %@ 个文件，跳过离线原片 %@ 个",
                                         draft.rows.filter { $0.before != $0.after }.count, draft.offline)
        }
    }

    private func renameFiles(_ moves: [FileRename], step: Int? = nil) -> Bool {
        let previous = rolls
        var started = false
        let files = Set(moves.flatMap { [$0.from, $0.to] })
        func renamed() -> [FilmAsset] {
            rolls.flatMap { $0.assets.filter { files.contains($0.url.standardizedFileURL) } }
        }
        do {
            guard !blocksUpdateRestart, !isLibraryWriteProtected, flushPendingSave(),
                  libraryWriter.canWrite() else { throw CocoaError(.fileWriteNoPermission) }
            try FileRename.validate(moves)
            guard !FileManager.default.fileExists(atPath: renameRecoveryURL.path) else {
                throw CocoaError(.fileWriteFileExists)
            }
            try libraryWriter.writeSideFile(try JSONEncoder().encode(moves), to: renameRecoveryURL)
            started = true
            try FileRename.perform(moves, canMove: libraryWriter.canWrite) {
                let paths = Dictionary(uniqueKeysWithValues: moves.map { ($0.from, $0.to) })
                var updated = previous
                for r in updated.indices {
                    for i in updated[r].assets.indices {
                        var asset = updated[r].assets[i]
                        let old = asset.url.standardizedFileURL
                        guard let url = paths[old] else { continue }
                        let stem = old.deletingPathExtension().lastPathComponent
                        if !asset.isVirtualCopy && !asset.isVirtualFrame {
                            asset.filename = url.lastPathComponent
                        } else if asset.filename.hasPrefix(stem) {
                            asset.filename = url.deletingPathExtension().lastPathComponent + asset.filename.dropFirst(stem.count)
                        }
                        asset.url = url
                        updated[r].assets[i] = asset
                    }
                }
                rolls = updated
                saveLibrary()
                guard flushPendingSave(), !hasUnwrittenLibraryChanges else {
                    rolls = previous
                    saveLibrary()
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            if libraryWriter.canWrite() { try? FileManager.default.removeItem(at: renameRecoveryURL) }
        } catch {
            if started, !(error is FileRename.Failure), libraryWriter.canWrite() {
                try? FileManager.default.removeItem(at: renameRecoveryURL)
            }
            refreshSourceAvailability(of: renamed())
            alert = error is FileRename.Failure
                ? StudioMessage("studio.rollbackFailed", "部分原片无法恢复原名，请检查文件夹并重新定位。")
                : StudioMessage("studio.renameFailed", "无法重命名，请检查文件名、权限和图库状态。")
            return false
        }
        refreshSourceAvailability(of: renamed())
        recordEvent(.renamed)
        let inverse = moves.reversed().map(\.inverse)
        let title = EditAction("windows.photo.rename", fallback: "重命名文件")
        if step != nil { statusNotice = .history(undoManager?.isUndoing == true, title) }
        let step = step ?? recordStep(title)
        editPosition = undoManager?.isUndoing == true ? step - 1 : step
        undoManager?.record(self, named: title) { store in
            // Earlier snapshots still point to the old names.
            if !store.renameFiles(inverse, step: step) {
                store.undoManager?.removeAllActions()
                store.clearEditHistory()
            }
        }
        lastUndoCoalescingKey = nil
        Task { [weak self] in await self?.renderSelectedPreview() }
        return true
    }
}

extension LibraryStore {
    var renameRecoveryURL: URL { storage.library.appendingPathExtension("rename.json") }

    /// The atomically written library decides which names survived. Replaying
    /// this after an interrupted rollback is safe as well.
    func recoverRename(in loaded: [FilmRoll]) {
        let journal = renameRecoveryURL
        guard FileManager.default.fileExists(atPath: journal.path), libraryWriter.canWrite() else { return }
        do {
            let moves = try JSONDecoder().decode([FileRename].self, from: Data(contentsOf: journal))
            let originals = moves.filter { StudioGeometry.supportedExtensions.contains($0.from.pathExtension.lowercased()) }
            let paths = Set(loaded.flatMap(\.assets).map { $0.url.standardizedFileURL })
            guard !originals.isEmpty else { throw FileRename.Failure.rollback }
            let saved = originals.allSatisfy { paths.contains($0.to) }
            guard saved || originals.allSatisfy({ paths.contains($0.from) }) else { throw FileRename.Failure.rollback }
            // Only a photo in this library or its matching sidecar may move.
            var sidecars: [URL: Set<URL>] = [:]
            for move in originals {
                guard move.from.isFileURL, move.to.isFileURL, move.from.pathExtension == move.to.pathExtension,
                      move.from.deletingLastPathComponent() == move.to.deletingLastPathComponent() else {
                    throw FileRename.Failure.rollback
                }
                sidecars[move.from, default: []].insert(move.to)
                sidecars[move.from.deletingPathExtension(), default: []].insert(move.to.deletingPathExtension())
            }
            for move in moves where !StudioGeometry.supportedExtensions.contains(move.from.pathExtension.lowercased()) {
                guard move.from.pathExtension.lowercased() == "xmp", move.to.pathExtension.lowercased() == "xmp",
                      sidecars[move.from.deletingPathExtension()]?.contains(move.to.deletingPathExtension()) == true
                else { throw FileRename.Failure.rollback }
            }
            for move in moves.reversed() {
                let restore = saved ? move : move.inverse
                if (try? OriginalIdentity(restore.to)) == restore.identity { continue }
                guard libraryWriter.canWrite() else { throw FileRename.Failure.rollback }
                try restore.identity.move(restore.from, to: restore.to)
            }
            guard libraryWriter.canWrite() else { return }
            try FileManager.default.removeItem(at: journal)
        } catch {
            alert = StudioMessage("studio.rollbackFailed", "部分原片无法恢复原名，请检查文件夹并重新定位。")
        }
    }
}
