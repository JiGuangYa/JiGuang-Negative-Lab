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

struct FileRename: Equatable {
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

    static func perform(_ moves: [Self], commit: () throws -> Void) throws {
        try validate(moves)
        var completed: [Self] = []
        do {
            for move in moves {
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
        for asset in selectedAssets {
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
            do {
                moves.append(try FileRename(from: original, to: target, identity: OriginalIdentity(original)))
                // Lightroom uses frame.xmp. Some applications use frame.nef.xmp.
                let folder = original.deletingLastPathComponent()
                if sidecars[folder] == nil {
                    let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    sidecars[folder] = Dictionary(grouping: entries.filter { $0.pathExtension.lowercased() == "xmp" }) {
                        $0.deletingPathExtension().lastPathComponent.lowercased()
                    }
                }
                for (old, new) in [(stem, target.deletingPathExtension()), (original, target)] {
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

    private func renameFiles(_ moves: [FileRename]) -> Bool {
        let previous = rolls
        do {
            guard !blocksUpdateRestart, !isLibraryWriteProtected, flushPendingSave(),
                  libraryWriter.canWrite() else { throw CocoaError(.fileWriteNoPermission) }
            try FileRename.perform(moves) {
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
        } catch {
            refreshSourceAvailability()
            alert = error is FileRename.Failure
                ? StudioMessage("studio.rollbackFailed", "部分原片无法恢复原名，请检查文件夹并重新定位。")
                : StudioMessage("studio.renameFailed", "无法重命名，请检查文件名、权限和图库状态。")
            return false
        }
        refreshSourceAvailability()
        let inverse = moves.reversed().map(\.inverse)
        undoManager?.record(self) { store in
            // Earlier snapshots still point to the old names.
            if !store.renameFiles(inverse) { store.undoManager?.removeAllActions() }
        }
        undoManager?.setActionName(L10n.catalogueTitle("windows.photo.rename", fallback: "重命名文件"))
        lastUndoCoalescingKey = nil
        Task { [weak self] in await self?.renderSelectedPreview() }
        return true
    }
}
