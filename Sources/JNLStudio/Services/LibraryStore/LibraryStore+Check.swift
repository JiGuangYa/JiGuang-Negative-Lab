import Foundation

package extension LibraryStore {
    private var checkWritable: Bool {
        !isLibraryWriteProtected && didReadLibraryIntact && !blocksUpdateRestart && !archive.pending
            && !hasFailedWrites && protectedSideFiles.isEmpty && !hasUnwrittenLibraryChanges
            && !hasUnwrittenExportChanges && exportRecipeSaveTask == nil
            && interruptedImport == nil && libraryWriter.canWrite() && libraryWriter.ownsImports()
    }

    @discardableResult
    func startLibraryCheck(rollID: UUID?, checksums: Bool) -> Bool {
        guard libraryCheckTask == nil, rollID == nil || activeRoll(rollID) != nil else { return false }
        libraryCheckPlan = nil
        let report = LibraryCheckReport(id: UUID(), phase: .checking)
        libraryCheck = report
        let plan = LibraryCheckPlan(rolls: rolls, storage: storage, generation: checkGeneration,
            checksums: checksums, rollID: rollID,
            exports: exportJobs.flatMap { [$0.asset.url, $0.destinationURL] } + allAssets.compactMap { $0.lastExport?.url },
            exportFolder: exportDestinationFolder, report: report)
        let progress = checkProgress(report.id, phase: .checking)
        libraryCheckTask = Task { [weak self] in
            let work = Task.detached(priority: .utility) {
                var plan = plan
                try plan.scan(progress: progress)
                return plan
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard let self else { return }
            defer { libraryCheckTask = nil }
            guard !Task.isCancelled, case var .success(checked) = result else {
                libraryCheck?.phase = .cancelled
                return
            }
            if checkGeneration != plan.generation {
                checked.report.phase = .stale
            } else if !checkWritable {
                checked.report.blocked = true
            }
            libraryCheck = checked.report
            if !checked.report.blocked, checked.report.phase == .ready, !checked.actions.isEmpty {
                libraryCheckPlan = checked
            }
            platform.announce(checked.report.phase == .stale
                ? safetyText("check.stale", "图库或原片已变化，请重新检查后再保存。")
                : safetyText("check.ready", "图库检查完成"))
        }
        return true
    }

    private func checkProgress(_ id: UUID, phase: LibraryCheckPhase) -> @Sendable (Int, Int) -> Void {
        { [weak self] completed, total in
            Task { @MainActor [weak self] in
                guard let self, libraryCheck?.id == id, libraryCheck?.phase == phase else { return }
                libraryCheck?.completed = completed
                libraryCheck?.total = total
            }
        }
    }

    func cancelLibraryCheck() {
        libraryCheckTask?.cancel()
    }

    func closeLibraryCheck() {
        guard libraryCheckTask == nil else { return }
        libraryCheckPlan = nil
        libraryCheck = nil
    }

    @discardableResult
    func applyLibraryCheck(_ id: UUID, change: LibraryCheckChange) -> Bool {
        guard libraryCheckTask == nil, let plan = libraryCheckPlan, plan.report.id == id,
              plan.actions.values.contains(change) else { return false }
        libraryCheckPlan = nil
        guard checkWritable, checkGeneration == plan.generation else {
            libraryCheck?.phase = .stale
            return false
        }
        libraryCheck = LibraryCheckReport(id: id, phase: .saving)
        let progress = checkProgress(id, phase: .saving)
        libraryCheckTask = Task { [weak self, libraryWriter, afterCheckBackup] in
            let work = Task.detached(priority: .utility) {
                try plan.prepare(change: change, writer: libraryWriter, afterBackup: afterCheckBackup, progress: progress)
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            defer { self?.libraryCheckTask = nil }
            do {
                let prepared = try result.get()
                defer { prepared.discardStage() }
                try Task.checkCancellation()
                // No suspension between the last validation, publication and
                // registration of this one undo step. A failed write installs
                // neither a speculative edit nor a spurious undo.
                guard let self, checkWritable, checkGeneration == plan.generation else {
                    throw LibraryCheckPlan.Failure.stale
                }
                try libraryWriter.publishCheck(prepared, generation: librarySaveGeneration + 1)
                librarySaveGeneration += 1
                let title: EditAction = switch change {
                case .baseline: EditAction("check.baseline", fallback: "记录校验值")
                case .filename: EditAction("check.filename", fallback: "补全空文件名")
                case .refresh: EditAction("check.refresh", fallback: "更新已核实原片的日期")
                }
                registerUndo(title, keepsPreset: true, changing: [], picture: false)
                rolls = prepared.rolls
                libraryCheck = LibraryCheckReport(id: id, phase: .saved, backup: prepared.backup.path)
                platform.announce(safetyText("check.saved", "已核对备份并保存更改。可撤销。"))
            } catch {
                self?.libraryCheck?.phase = Task.isCancelled ? .cancelled
                    : (error as? LibraryCheckPlan.Failure) == .stale ? .stale : .failed
            }
        }
        return true
    }
}
