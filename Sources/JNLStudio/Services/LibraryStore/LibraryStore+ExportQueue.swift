import Foundation
import JNLCore

// MARK: - Export queue

package extension LibraryStore {
    var canExportSelection: Bool {
        selectedSection != .trash && !selectedAssets.isEmpty
    }

    var activeExportJob: ExportJob? {
        guard libraryLockMessage == nil || exportQueueTask != nil else { return nil }
        return exportJobs.first { $0.status == .running }
    }

    var pendingExportCount: Int {
        // A cancelled encoder can still be unwinding after lock loss.
        if libraryLockMessage != nil { return activeExportJob == nil ? 0 : 1 }
        return exportJobs.filter { $0.status == .queued || $0.status == .running }.count
    }

    var failedExportCount: Int {
        guard libraryLockMessage == nil else { return 0 }
        return exportJobs.filter { $0.status == .failed }.count
    }

    var finishedExportCount: Int {
        exportJobs.filter { $0.status.isFinished }.count
    }

    var exportQueueProgress: Double {
        let current = exportJobs.filter { $0.status == .queued || $0.status == .running || $0.status == .completed || $0.status == .failed }.count
        guard current > 0 else { return 0 }
        let finished = exportJobs.filter { $0.status == .completed || $0.status == .failed }.count
        return (Double(finished) + (sequenceExportProgress ?? 0)) / Double(current)
    }

    func exportSelected() {
        exportSelection()
    }

    func exportSelection() { beginExport(selectedAssets) }

    var exportDraftAssetCount: Int { exportDraftAssets.count }

    /// A web draft can be cancelled without changing the destination used
    /// by an active tether session.
    var exportSetupFolder: URL? {
        if isShowingExportSetup, let checkedExportDestination { return checkedExportDestination.folder }
        return exportDestinationFolder
    }

    /// The Windows Settings tab edits a recipe and its default folder together.
    /// The export sheet and tethered captures keep using their own destinations.
    var exportSettingsFolder: URL? { exportSettingsDestination?.folder }

    func cancelExportSettings() { exportSettingsDestination = nil }

    func saveExportSettings(_ recipe: ExportRecipe, folder: URL) -> StudioMessage? {
        if let selected = exportSettingsDestination {
            guard selected.folder.path == folder.path else { return .exportFolderChanged }
            if let conflict = exportFolderConflict(folder) { return conflict }
            do { exportDestination = try selected.checked() }
            catch { return ExportDestination.problem(error) }
        } else if folder.path != (exportDestinationFolder ?? platform.defaultExportFolder)?.path {
            // A stale Save cannot reinstate a discarded picker result.
            return .reviewExportFolder
        }
        exportRecipe = recipe.normalizedDraft
        cancelExportSettings()
        return nil
    }

    @discardableResult
    func chooseExportDestinationFolder(forDraft: Bool = false) -> Bool {
        let settings = forDraft && !isShowingExportSetup
        let initial = settings ? exportSettingsFolder ?? exportDestinationFolder : exportSetupFolder
        guard let folder = platform.choose(.exportFolder(initial)).first?.standardizedFileURL else { return false }
        guard let directory = try? ExportDirectory(folder) else { alert = .reviewExportFolder; return false }
        guard acceptExportFolder(folder) else { return false }
        // A picker result is fresh authorization even when the path is the same.
        let selected = ExportDestination(folder: folder, directory: directory)
        if settings {
            exportSettingsDestination = selected
            return true
        }
        endExportCheck()
        if forDraft { checkedExportDestination = selected }
        else { exportDestination = selected }
        clearExportFolderProblem()
        return true
    }

    /// The bridge can also submit a checked path directly. A recipe refresh
    /// or a confirmation is never another picker result.
    func useExportDestination(_ folder: URL) -> Bool {
        guard acceptExportFolder(folder) else { return false }
        if exportDestinationFolder?.path == folder.path,
           checkedExportDestination?.folder.path != folder.path || checkedExportDestination == exportDestination {
            // Enqueue validates the current selection before using it.
            return true
        }
        guard let live = try? ExportDirectory(folder) else {
            // No selection or completed preflight for this proposed path.
            if isProposedExportFolder { endExportCheck() }
            exportPreflight = nil
            alert = .reviewExportFolder
            return false
        }
        if let checked = checkedExportDestination, checked.folder.path == folder.path,
           let expected = checked.directory, expected != live {
            exportPreflight = nil
            exportSetupReason = .exportFolderChanged
            alert = .exportFolderChanged
            return false
        }
        exportDestination = ExportDestination(folder: folder, directory: live)
        return true
    }

    internal func clearExportFolderProblem() {
        if exportSetupReason == .reviewExportFolder || exportSetupReason == .exportFolderChanged {
            exportSetupReason = nil
        }
    }

    func cancelExportSetup() {
        exportDraftAssets = []
        exportDraftSkipped = ExportSkipped()
        isShowingExportSetup = false
        endExportCheck()
    }

    /// A legacy negative also uses density for a master. Only the probe
    /// changes method. The queue and export history keep the original edits.
    internal func exportRollDensityReference(for asset: FilmAsset, recipe: ExportRecipe) -> RollDensityReference? {
        if recipe.isLinearDNG { return nil }
        var probe = asset
        if recipe.isFlatMaster { probe.adjustments.negativeConversionMethod = .densityV1 }
        return renderedRollDensityReference(for: probe)
    }

    func enqueueExportDraft(photos: [FilmAsset]? = nil, quick: Bool = false) {
        guard canWriteExportQueue else { return }
        // The export sheet already set unconverted photos aside. Keep them
        // in the result even when only the ready IDs come back from the UI.
        let wantsMaster = masterPlanCount(for: exportRecipe) > 0
        let undeveloped = wantsMaster ? Set(exportDraftSkipped.undeveloped) : []
        // All three entry points take the latest library snapshot at confirmation.
        // Keep it local so a rejected destination leaves the full draft intact.
        var latest = ExportScope(ready: exportDraftAssets, skipped: exportDraftSkipped)
        if let photos = photos ?? (isShowingExportSetup ? exportDraftAssets : nil) {
            let scope = exportScope(of: photos.compactMap { asset(withID: $0.id) })
            guard !scope.ready.isEmpty else {
                cancelExportSetup()
                if wantsMaster, !scope.skipped.undeveloped.isEmpty {
                    statusNotice = .skippedMasters(undeveloped.union(scope.skipped.undeveloped).count, includesDNG: includesLinearDNG(exportRecipe))
                    return
                }
                alert = StudioMessage("studio.noReadyExport", "没有可导出的照片，请检查原片和去色罩状态。")
                return
            }
            latest = scope
        }
        guard let folder = exportDestinationFolder, !latest.ready.isEmpty else {
            alert = StudioMessage("studio.chooseFolder", "请先选择导出文件夹。")
            return
        }

        let recipe = exportRecipe.normalizedDraft
        let masterSkips = wantsMaster
            ? skippedMasterCount(for: recipe, in: latest.ready) + undeveloped.union(latest.skipped.undeveloped).count : 0
        enqueueExports(latest.ready, recipe: recipe, folder: folder, quick: quick, masterSkips: masterSkips)
    }

    /// One set of naming, snapshot and collision rules. A tethered arrival is a
    /// single output and must leave the user's export panel and previous batch alone.
    internal func enqueueExports(
        _ photos: [FilmAsset], recipe: ExportRecipe, folder: URL, quick: Bool = false, masterSkips: Int = 0,
        tetherSequences: [UUID: Int]? = nil
    ) {
        let automatic = tetherSequences != nil
        let now = Date.now
        let requests = exportRequests(recipe: recipe, folder: folder, date: now, photos: photos, sequences: tetherSequences)
        let directories = Set(requests.map(\.request.folder))
        guard acceptExportFolder(folder), directories.allSatisfy({ acceptExportFolder($0) }) else {
            if automatic { stopTetherExport(.overlap) }
            return
        }
        if requests.isEmpty, masterSkips > 0 {
            if !automatic { cancelExportSetup() }
            statusNotice = .skippedMasters(masterSkips, includesDNG: includesLinearDNG(recipe))
            return
        }
        let policy = exportSameName
        func review(_ reason: StudioMessage) {
            exportSetupReason = reason
            isShowingExportSetup = true
        }
        func unavailable(_ reason: StudioMessage) {
            if automatic { return stopTetherExport(.folder) }
            exportPreflight = nil
            review(reason)
            if !quick { alert = reason }
        }
        let selected = exportDestination.flatMap { $0.folder.path == folder.path ? $0 : nil }
            ?? ExportDestination.requested(folder)
        let verified: ExportDestination
        do { verified = try selected.checked() }
        catch { return unavailable(ExportDestination.problem(error)) }
        if verified != selected, exportDestination == selected { exportDestination = verified }
        if quick {
            guard let identity = verified.directory else { return review(.reviewExportFolder) }
            previousExportDestination = verified
            guard FileManager.default.isWritableFile(atPath: folder.path) else {
                return review(.reviewExportFolder)
            }
            let free = exportFreeSpace(folder)
            do { try identity.check(folder) }
            catch { return unavailable(ExportDestination.problem(error)) }
            var probe = exportTargets(policy)
            let check = probe.preflight(requests.map(\.request), freeBytes: free)
            if check.isShortOfSpace || check.freeBytes == 0 {
                return review(StudioMessage("studio.reviewSpace", "磁盘空间不足，请检查保存位置或调整导出设置。"))
            }
            if check.replaced > 0 {
                return review(StudioMessage("studio.reviewReplace", "将替换已有文件，请先确认同名文件的处理方式。"))
            }
        }
        let prepared: [URL: ExportDirectory], root: ExportDirectory
        do {
            if let existing = verified.directory {
                root = existing
            } else {
                guard !automatic, !quick, verified.newParent != nil else { return unavailable(.reviewExportFolder) }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                root = try ExportDirectory(folder)
                if exportDestination == selected { exportDestination = ExportDestination(folder: folder, directory: root) }
            }
            prepared = try ExportPause.prepare(directories, in: folder, identity: root)
        } catch is ExportDirectory.Changed {
            return unavailable(.exportFolderChanged)
        } catch {
            if automatic {
                stopTetherExport((error as NSError).code == CocoaError.fileWriteOutOfSpace.rawValue ? .space : .folder)
                return
            }
            if quick { return review(.reviewExportFolder) }
            alert = StudioMessage("studio.createFolder", "无法创建导出文件夹：%@", error.localizedDescription)
            return
        }

        if !automatic { exportRecipe = recipe }
        // A file appearing after the quick check was never approved for replacement.
        let effectivePolicy: SameNamePolicy = quick && policy == .replace ? .rename : policy
        var targets = exportTargets(effectivePolicy), skipped = 0
        var directoriesByJob = [UUID: ExportDirectory]()
        let indices = filmOrderForExport(photos)
        // Photo by photo, so that each scan is decoded once.
        let jobs = requests.compactMap { asset, recipe, request -> ExportJob? in
            let (destination, outcome) = targets.place(request)
            var job = ExportJob(
                asset: asset,
                colorLook: colorLook(for: asset),
                flatFieldProfile: flatFieldProfile(for: asset),
                rollDensityReference: exportRollDensityReference(for: asset, recipe: recipe),
                destinationURL: destination,
                recipe: recipe,
                metadata: signedMetadata(exportMetadata(for: asset, exposureIndex: indices[asset.familyID]), date: now)
            )
            if asset.wantsRollEdge { job.filmEdge = .init(source: filmEdge(around: asset)) }
            job.tetherSessionID = automatic ? tether?.id : nil
            job.exportRoot = folder.standardizedFileURL
            job.requestedName = request.baseName
            job.requestedPolicy = effectivePolicy == .rename ? nil : effectivePolicy
            switch outcome {
            case .skipped:
                skipped += 1
                return nil
            // The file may appear or go before the job gets its turn.
            case .new, .replaced: job.onSameName = effectivePolicy == .rename ? nil : effectivePolicy
            // This name was free, and is not the one that was asked for.
            case .renamed: break
            }
            job.failureMessage = job.missingColorLookWarning
            directoriesByJob[job.id] = prepared[request.folder]
            return job
        }
        do { try root.check(folder) }
        catch { return unavailable(ExportDestination.problem(error)) }
        guard !jobs.isEmpty else {
            if !automatic { cancelExportSetup() }
            statusNotice = StudioMessage("studio.allSkipped", "同名文件都已存在，没有需要导出的照片")
            if masterSkips > 0 { statusNotice += .literal(" · ") + .skippedMasters(masterSkips, includesDNG: includesLinearDNG(recipe)) }
            return
        }
        pendingMasterSkips += masterSkips
        if masterSkips > 0, includesLinearDNG(recipe) { pendingDNGSkips = true }
        // The photos without a conversion are already among the skipped masters.
        let skippedPhotos = quick
            ? (masterPlanCount(for: recipe) > 0 ? exportDraftSkipped.offline.count : exportDraftSkipped.ids.count) : 0
        quickExportSkipped += skippedPhotos
        exportDirectories.merge(directoriesByJob) { _, new in new }
        exportJobs.append(contentsOf: jobs)
        if !automatic {
            previousExport = PreviousExport(recipe: recipe, folder: folder, policy: policy)
            previousExportDestination = ExportDestination(folder: folder, directory: root)
            cancelExportSetup()
        }
        saveExportQueue()
        statusNotice = (exportPlans.active.isEmpty ? StudioMessage("studio.queued", "已加入导出队列 %@ 张", jobs.count)
            : StudioMessage("studio.queuedFiles", "已加入导出队列：%@ 个文件", jobs.count))
            + (skipped > 0 ? StudioMessage("studio.sameNameSkipped", "，跳过 %@ 个已有文件", skipped) : .empty)
        if skippedPhotos > 0 { statusNotice += StudioMessage("studio.skippedPhotos", "，跳过 %@ 张未去色罩或离线的照片", skippedPhotos) }
        if masterSkips > 0 { statusNotice += .literal(" · ") + .skippedMasters(masterSkips, includesDNG: includesLinearDNG(recipe)) }
        if let exportPauseNotice { statusNotice = exportPauseNotice }
        startExportQueueIfNeeded()
    }

    func cancelExportJob(_ id: UUID) {
        guard canWriteExportQueue else { return }
        guard let index = exportJobs.firstIndex(where: { $0.id == id }) else { return }
        switch exportJobs[index].status {
        case .queued:
            exportJobs[index].status = .cancelled
            exportJobs[index].finishedAt = .now
        case .running:
            exportJobs[index].cancellationRequested = true
            exportQueueTask?.cancel()
        case .completed, .failed, .cancelled:
            return
        }
        saveExportQueue()
    }

    func cancelPendingExports() {
        guard canWriteExportQueue else { return }
        var hasRunning = false
        for index in exportJobs.indices {
            switch exportJobs[index].status {
            case .queued:
                exportJobs[index].status = .cancelled
                exportJobs[index].finishedAt = .now
            case .running:
                exportJobs[index].cancellationRequested = true
                hasRunning = true
            case .completed, .failed, .cancelled:
                break
            }
        }
        if hasRunning { exportQueueTask?.cancel() }
        saveExportQueue()
        statusNotice = hasRunning ? StudioMessage("studio.cancelling", "正在取消当前导出…") : StudioMessage("studio.cancelledExports", "已取消待处理导出")
    }

    func retryExportJob(_ id: UUID) {
        guard canWriteExportQueue else { return }
        guard
            let index = exportJobs.firstIndex(where: { $0.id == id }),
            exportJobs[index].canRetry
        else { return }
        prepareRetry(at: index)
        saveExportQueue()
        startExportQueueIfNeeded()
    }

    var retryableFailureCount: Int {
        exportJobs.filter { $0.status == .failed && $0.canRetry }.count
    }

    func retryFailedExports() {
        guard canWriteExportQueue else { return }
        for index in exportJobs.indices where exportJobs[index].status == .failed && exportJobs[index].canRetry {
            prepareRetry(at: index)
        }
        saveExportQueue()
        startExportQueueIfNeeded()
    }

    private func prepareRetry(at index: Int) {
        let id = exportJobs[index].id
        let original = exportJobs[index].destinationURL
        // Skipping and replacing are about this very name.
        if exportJobs[index].onSameName != nil {
            var targets = ExportTargets()
            let name = targets.key(original)
            let isTaken = exportJobs.contains { $0.id != id && !$0.status.isFinished && targets.key($0.destinationURL) == name }
            if !isTaken {
                exportJobs[index].prepareForRetry()
                adoptRelinkedSource(forJobAt: index)
                return
            }
            exportJobs[index].onSameName = nil
        }
        var reserved = Set(
            exportJobs.enumerated().compactMap { offset, job in
                offset == index ? nil : job.destinationURL.standardizedFileURL
            }
        )
        let destination = uniqueExportDestinationURL(
            folder: original.deletingLastPathComponent(),
            baseName: original.deletingPathExtension().lastPathComponent,
            pathExtension: exportJobs[index].recipe.fileExtension,
            reserved: &reserved
        )
        exportJobs[index].prepareForRetry(destinationURL: destination)
        adoptRelinkedSource(forJobAt: index)
    }

    /// A job renders the snapshot taken when it was queued, including the
    /// original's location. When that file is gone and the photo has since
    /// been relinked, export from where the library now finds it.
    private func adoptRelinkedSource(forJobAt index: Int) {
        let job = exportJobs[index]
        guard let current = asset(withID: job.asset.id),
              current.url != job.asset.url,
              !FileManager.default.fileExists(atPath: job.asset.url.path),
              FileManager.default.fileExists(atPath: current.url.path) else { return }
        // A pending analysis can also mean a degraded preview. Only a
        // complete identity match justifies reusing measurements at a new URL.
        let previous = job.asset.originalFileInfo
        let changed = previous?.byteCount == nil || previous?.modifiedAt == nil || previous != current.originalFileInfo
        exportJobs[index].asset.relink(to: current.url, info: current.originalFileInfo, changed: changed)
        if changed { exportJobs[index].rollDensityReference = nil }
    }

    func clearFinishedExports() {
        guard canWriteExportQueue else { return }
        for job in exportJobs where job.status.isFinished { exportDirectories[job.id] = nil }
        exportJobs.removeAll { $0.status.isFinished }
        saveExportQueue()
    }

    /// What a tap on the notice of a finished export or batch does.
    var exportNotice: ExportNotice? {
        if !openBatchFailures.isEmpty, statusNotice.parts.contains(where: { BatchFailures.notices.contains($0.key) }) { return .failures }
        if statusNotice.parts.contains(where: { ["studio.leftLocked", "studio.rollLocked"].contains($0.key) }) {
            return canSelectSkippedLocked ? .locked : nil
        }
        return switch statusNotice.parts.first?.key {
        case "studio.photoLocked": isSelectionLocked ? .unlock : nil
        case "studio.done": lastExportedFile == nil ? nil : .reveal
        case "studio.failed", "studio.fullDisk", "studio.lostFolder", "studio.deniedFolder",
             "studio.unsaved", "studio.queueSavePending": .queue
        case "studio.import":
            isBatchRunning || importedNegatives.isEmpty ? nil : importedOneRoll ? .convertRoll : .convertAll
        case "studio.stockBlackAndWhite":
            lastStockRoll.flatMap(activeRoll).map { canTreat(as: .blackAndWhite, roll: $0) } == true ? .blackAndWhite : nil
        case "studio.allConverted": canPerform(.reanalyze) ? .reanalyze : nil
        // Only while it takes back the roll and nothing else.
        case "studio.removedRoll", "studio.removedEmptyRoll":
            removalStep != nil && editHistory.last(where: { $0.position == editPosition })?.id == removalStep
                && undoManager?.canUndo == true && !isBatchRunning ? .undo : nil
        default: nil
        }
    }

    /// Goes where the hand wants to go after an export: to the files, or to
    /// the reasons of the ones that failed.
    func followExportNotice() {
        switch exportNotice {
        case .reveal: if let file = lastExportedFile { revealExport(file) }
        case .queue: isShowingExportQueue = true
        case .failures: showBatchFailures()
        case .undo: perform(.undo)
        case .reanalyze: perform(.reanalyze)
        case .blackAndWhite: if let lastStockRoll { perform(.treatAsBlackAndWhite, source: .roll(lastStockRoll)) }
        case .unlock: setLocked(false, effectiveSelectionIDs)
        case .locked: selectSkippedLocked()
        case .convertRoll, .convertAll: convertImport()
        case nil: break
        }
    }

    func revealExportJob(_ id: UUID) {
        if let job = exportJobs.first(where: { $0.id == id }) { revealExport(job.destinationURL) }
    }

    func revealExport(_ file: URL) {
        if FileManager.default.fileExists(atPath: file.path) {
            platform.reveal(file)
        } else {
            platform.open(file.deletingLastPathComponent())
        }
    }

    func resumeExportQueue() {
        guard canWriteExportQueue else { return }
        guard isExportQueuePaused else { return }
        if isExportQueuePausedForSave, pendingExportCount == 0 {
            if saveExportQueue() { statusNotice = StudioMessage("studio.queueSaved", "导出队列已保存。") }
            return
        }
        exportPause = nil
        isExportQueuePausedForSave = false
        startExportQueueIfNeeded()
    }

    var canWriteExportQueue: Bool {
        libraryWriter.canWrite() && exportQueueWriteProtection == nil
    }

    func startExportQueueIfNeeded() {
        guard canWriteExportQueue, !isExportQueuePaused else { return }
        guard exportQueueTask == nil, exportJobs.contains(where: { $0.status == .queued }) else { return }
        exportQueueTask = Task { [weak self] in
            await self?.runExportQueue()
        }
    }

    /// The running job and the exact path it can commit to must be on disk
    /// before rendering or renaming, including after a name collision.
    private func persistRunningJob(at index: Int) -> Bool {
        if saveExportQueue() { return true }
        exportJobs[index].prepareForRetry()
        pauseForQueueSave()
        return false
    }

    private func pauseForQueueSave() {
        exportQueueTask = nil
        if let lock = libraryWriter.lockNotice {
            statusNotice = lock
            return
        }
        isExportQueuePausedForSave = true
        if pendingExportCount == 0 {
            quickExportSkipped = 0
            pendingMasterSkips = 0
            pendingDNGSkips = false
        }
        statusNotice = pendingExportCount == 0
            ? StudioMessage("studio.queueSavePending", "导出队列未保存，已完成的文件仍保留。请检查磁盘空间和写入权限后重试保存。")
            : StudioMessage("studio.unsaved", "导出队列保存失败，已暂停。恢复可写后请点按“继续导出”。")
    }

    private func pauseExport(_ pause: ExportPause, at index: Int, since start: TimeInterval) {
        exportJobs[index].prepareForRetry()
        exportPause = pause
        if tether != nil, tetherSettings.autoExport == true {
            stopTetherExport(pause.reason == .space ? .space : .folder)
        }
        exportQueueTask = nil
        saveExportQueue()
        statusNotice = pause.message(pendingExportCount)
        exportPaused(since: start)
    }

    private func runExportQueue() async {
        var analysedRolls = Set<UUID>()
        // Count what this run did: the list keeps what earlier ones left and
        // may be cleared while the last file is still being recorded.
        var completed = 0, failed = 0, skipped = 0
        let start = uptime()
        var identities = [URL: OriginalIdentity?]()
        while canWriteExportQueue, let queuedIndex = exportJobs.firstIndex(where: { $0.status == .queued }) {
            var index = queuedIndex
            adoptRelinkedSource(forJobAt: index)
            // A borderless frame enqueued before its siblings were analysed
            // gets the roll base now, independent of what was browsed.
            let pending = exportJobs[index]
            if pending.tetherSessionID == nil, pending.rollDensityReference == nil,
               pending.asset.isConverted, !pending.recipe.isLinearDNG,
               pending.recipe.isFlatMaster || pending.asset.adjustments.resolvedNegativeConversionMethod == .densityV1,
               pending.asset.filmAnalysis?.densityStatistics?.hasOwnFilmBorder != true,
               let location = location(of: pending.asset.id) {
                if analysedRolls.insert(rolls[location.roll].id).inserted {
                    await analyzeMissingRollDensity(forRollOf: pending.asset.id)
                }
                // The queue may have changed while siblings were analysed.
                guard canWriteExportQueue else { break }
                guard let refreshed = exportJobs.firstIndex(where: { $0.id == pending.id }),
                      exportJobs[refreshed].status == .queued else { continue }
                index = refreshed
                adoptRelinkedSource(forJobAt: index)
                guard exportJobs[index].asset.url == pending.asset.url else { continue }
                var probe = pending.asset
                if probe.filmAnalysis?.densityStatistics == nil {
                    probe.filmAnalysis = asset(withID: pending.asset.id)?.filmAnalysis
                }
                exportJobs[index].rollDensityReference = exportRollDensityReference(for: probe, recipe: pending.recipe)
            }
            // Queued before its flat-field map was turned upright: take the
            // library's re-measured samples where there are any.
            let needsNewSamples = adoptRemeasuredSamples(forJobAt: index)
            var replacement: OriginalIdentity?
            // Even a skip or rename must be decided on the selected disk.
            let directory = pending.destinationURL.deletingLastPathComponent()
            if let expected = exportDirectories[pending.id] {
                do { try expected.check(directory) }
                catch {
                    let pause = ExportPause(error: error, job: pending, encoding: false, freeWhileStaged: nil)
                    return pauseExport(pause ?? .init(missingDestinationOf: pending), at: index, since: start)
                }
            }
            if exportJobs[index].onSameName == .skip, ExportTargets.existing(at: exportJobs[index].destinationURL) != .nothing {
                guard markSkipped(at: index) else { return pauseForQueueSave() }
                skipped += 1
                continue
            }
            if exportJobs[index].onSameName == .replace {
                let id = exportJobs[index].id
                let result = await replacementAnswer(for: exportJobs[index], identities: identities)
                identities = result.identities
                guard canWriteExportQueue else { break }
                guard let refreshed = exportJobs.firstIndex(where: { $0.id == id }), exportJobs[refreshed].status == .queued else { continue }
                index = refreshed
                switch result.answer {
                case .nothingThere: break
                case .allowed(let identity): replacement = identity
                case .denied: exportJobs[index].onSameName = nil
                }
            }
            var job = exportJobs[index]
            if replacement == nil { job.destinationURL = availableDestinationForProcessing(job) }
            job.status = .running
            job.startedAt = .now
            job.finishedAt = nil
            job.failureMessage = job.missingColorLookWarning
            job.cancellationRequested = false
            exportJobs[index] = job
            guard persistRunningJob(at: index) else { return }
            statusNotice = StudioMessage("studio.export", "正在导出 %@…", job.asset.filename)

            var encoding = false
            var freeWhileStaged: Int?
            do {
                try checkTetherDestination(of: job)
                try job.checkNegativeSource()
                // Never recreate the mount point of an unplugged disk.
                if !ExportPause.isDirectory(job.destinationURL.deletingLastPathComponent()) {
                    throw CocoaError(.fileNoSuchFile)
                }
                if replacement != nil { try ExportFile.checkReplaceable(job.destinationURL) }
                var output = try ExportFile(for: job, directory: exportDirectories[job.id])
                defer {
                    // A generic encoder error can hide ENOSPC. Measure before
                    // removing the partial file gives that space back.
                    if encoding { freeWhileStaged = exportFreeSpace(output.temporaryURL.deletingLastPathComponent()) }
                    output.discardIfNeeded()
                }
                guard libraryWriter.canWrite() else { throw CancellationError() }
                encoding = true
                let edge = filmEdge(for: job)
                let metadataWritten: Bool
                if let sequence = job.sequence {
                    guard sequence.settings.recipe == job.recipe else { throw SequenceFailure.changed }
                    let strip = try sequenceOutput(sequence)
                    sequenceExportProgress = 0
                    defer { sequenceExportProgress = nil }
                    try await strip.write(output.temporaryURL) { [weak self] count in
                        self?.sequenceExportProgress = Double(count) / Double(sequence.sources.count + 1)
                    }
                    metadataWritten = true
                } else {
                    metadataWritten = try await exportPipeline.mounting(edge) {
                        try await exportPipeline.export(
                            asset: job.asset,
                            colorLook: job.colorLook,
                            flatFieldProfile: job.flatFieldProfile,
                            rollDensityReference: job.rollDensityReference,
                            to: output.temporaryURL,
                            recipe: job.recipe,
                            metadata: job.metadata
                        )
                    }
                }
                encoding = false
                #if DEBUG || JNL_STORE_DIAGNOSTICS
                try beforeExportCommit?(output.temporaryURL)
                #endif
                // Replacements are flushed inside the guarded swap. New
                // names need the same check for empty files and late errors.
                if replacement == nil {
                    try Task.checkCancellation()
                    try await Task.detached(priority: .userInitiated) { [output] in
                        try output.flushEncodedImage()
                    }.value
                }
                guard var current = exportJobs.firstIndex(where: { $0.id == job.id }) else { continue }
                var collisions = Set<URL>(), looks = 0, isSkipped = false
                while true {
                    try checkTetherDestination(of: exportJobs[current])
                    if replacement != nil, !mayStillReplace(exportJobs[current]) { replacement = nil }
                    try job.checkNegativeSource()
                    if try output.commit(
                        to: exportJobs[current].destinationURL, replacing: replacement, canPublish: libraryWriter.canWrite
                    ) { break }
                    if exportJobs[current].onSameName == .skip {
                        isSkipped = true
                        break
                    }
                    if exportJobs[current].onSameName == .replace, looks < 3 {
                        // The file appeared, went or was replaced meanwhile.
                        looks += 1
                        let result = await replacementAnswer(for: exportJobs[current], identities: identities)
                        identities = result.identities
                        guard let refreshed = exportJobs.firstIndex(where: { $0.id == job.id }) else { throw CancellationError() }
                        current = refreshed
                        switch result.answer {
                        case .nothingThere: replacement = nil; continue
                        case .allowed(let identity):
                            replacement = identity
                            try ExportFile.checkReplaceable(exportJobs[current].destinationURL)
                            continue
                        case .denied: break
                        }
                    }
                    replacement = nil
                    exportJobs[current].onSameName = nil
                    // fileExists misses dangling symlinks, but the rename sees them.
                    collisions.insert(exportJobs[current].destinationURL.standardizedFileURL)
                    exportJobs[current].destinationURL = availableDestinationForProcessing(exportJobs[current], excluding: collisions)
                    guard persistRunningJob(at: current) else { return }
                }
                if isSkipped {
                    guard markSkipped(at: current) else { return pauseForQueueSave() }
                    skipped += 1
                    continue
                }
                exportJobs[current].status = .completed
                if sourceAvailability[job.asset.url] == false { refreshSourceAvailability(of: [job.asset]) }
                completed += 1
                lastExportedFile = exportJobs[current].destinationURL
                // Starts with what was known before rendering (a missing LUT).
                var warnings = [job.failureMessage].compactMap { $0 }
                if !job.recipe.isLinearDNG, job.asset.wantsRollEdge, edge == nil {
                    warnings.append(L10n.catalogueTitle("filmEdge.exportedBare", fallback: "本卷还没有选片边，照片没有带片边"))
                }
                if !metadataWritten {
                    warnings.append(ImagePipelineError.metadataWriteFailed.localizedDescription)
                }
                if needsNewSamples {
                    warnings.append(L10n.text("平场方向已更正，部分 Dmin/Dmax 或区域白平衡取样需要重新取样，本次导出未使用它们"))
                }
                if !warnings.isEmpty {
                    exportJobs[current].failureMessage = warnings.joined(separator: "；")
                }
                exportJobs[current].finishedAt = .now
                exportJobs[current].cancellationRequested = false
                recordExport(exportJobs[current])
                finishTetherExport(exportJobs[current])
            } catch {
                let pause = Task.isCancelled ? nil : ExportPause(error: error, job: job, encoding: encoding, freeWhileStaged: freeWhileStaged)
                let failure = job.sequence == nil && encoding && pause == nil && !Task.isCancelled
                    ? await readFailure(error, for: job.asset).text : error.localizedDescription
                guard let current = exportJobs.firstIndex(where: { $0.id == job.id }) else { continue }
                if !libraryWriter.canWrite() || exportJobs[current].cancellationRequested || Task.isCancelled {
                    exportJobs[current].status = .cancelled
                } else if let pause {
                    return pauseExport(pause, at: current, since: start)
                } else {
                    exportJobs[current].status = .failed
                    finishTetherExport(exportJobs[current])
                    failed += 1
                    exportJobs[current].failureMessage = failure
                }
                exportJobs[current].finishedAt = .now
                exportJobs[current].cancellationRequested = false
            }
            // The next writer owns recovery of the on-disk running job.
            if libraryLockMessage != nil { break }
            // A committed image remains finished. Only the queue record
            // needs to be retried, including for the last job of the run.
            guard saveExportQueue() else { return pauseForQueueSave() }
            if Task.isCancelled { break }
        }

        exportQueueTask = nil
        if let lock = libraryWriter.lockNotice {
            statusNotice = lock
            return
        }
        if exportJobs.contains(where: { $0.status == .queued }) {
            startExportQueueIfNeeded()
        } else if failed > 0 {
            statusNotice = StudioMessage("studio.failed", "导出队列完成，%@ 项失败", failed)
            exportFinished(since: start, completed: completed, failed: failed)
        } else if completed > 0 {
            recordEvent(.exported)
            statusNotice = StudioMessage("studio.done", "导出队列完成，共 %@ 项", completed)
                + (skipped > 0 ? StudioMessage("studio.sameNameSkipped", "，跳过 %@ 个已有文件", skipped) : .empty)
            exportFinished(since: start, completed: completed, failed: failed)
        } else if skipped > 0 {
            statusNotice = StudioMessage("studio.allSkipped", "同名文件都已存在，没有需要导出的照片")
        }
        if pendingExportCount == 0, pendingMasterSkips > 0 {
            statusNotice += .literal(" · ") + .skippedMasters(pendingMasterSkips, includesDNG: pendingDNGSkips)
            pendingMasterSkips = 0
            pendingDNGSkips = false
        }
        if pendingExportCount == 0, quickExportSkipped > 0 {
            statusNotice += StudioMessage("studio.skippedPhotos", "，跳过 %@ 张未去色罩或离线的照片", quickExportSkipped)
            quickExportSkipped = 0
        }
    }

    /// Finished, but the file is not from this job.
    private func markSkipped(at index: Int) -> Bool {
        exportJobs[index].status = .completed
        exportJobs[index].skipped = true
        exportJobs[index].failureMessage = nil
        exportJobs[index].finishedAt = .now
        exportJobs[index].cancellationRequested = false
        return saveExportQueue()
    }

    /// Analyses converted density frames of a roll that have no current
    /// statistics, so the roll base an export snapshots does not depend on
    /// which photos were browsed.
    internal func analyzeMissingRollDensity(forRollOf assetID: UUID) async {
        guard let location = location(of: assetID) else { return }
        let roll = rolls[location.roll]
        let revision = roll.flatFieldProfile?.effectiveRenderRevision
        let missing = roll.assets.filter { asset in
            asset.trashedAt == nil && asset.isConverted
                && asset.adjustments.resolvedNegativeConversionMethod == .densityV1
                && (asset.filmAnalysis?.densityStatistics == nil
                    || asset.filmAnalysis?.sourceFlatFieldRevision != revision)
                && !isSourceMissing(asset)
        }
        for asset in missing {
            if Task.isCancelled { return }
            guard let analysis = try? await exportPipeline.densityAnalysis(
                for: asset,
                flatFieldProfile: roll.flatFieldProfile, maxDimension: 240
            ), let current = self.asset(withID: asset.id),
               current.filmAnalysis == asset.filmAnalysis,
               current.url == asset.url,
               current.sourceCrop == asset.sourceCrop,
               current.isConverted else { continue }
            mutateAsset(asset.id) { $0.filmAnalysis = analysis }
        }
        if !missing.isEmpty { saveLibrary() }
    }

    private func uniqueExportDestinationURL(
        folder: URL,
        baseName: String,
        pathExtension: String,
        reserved: inout Set<URL>
    ) -> URL {
        let fileManager = FileManager.default
        var candidate = folder
            .appendingPathComponent(baseName)
            .appendingPathExtension(pathExtension)
        var suffix = 2

        while fileManager.fileExists(atPath: candidate.path)
            || reserved.contains(candidate.standardizedFileURL) {
            candidate = folder
                .appendingPathComponent("\(baseName)-\(suffix)")
                .appendingPathExtension(pathExtension)
            suffix += 1
        }
        reserved.insert(candidate.standardizedFileURL)
        return candidate
    }

    private func availableDestinationForProcessing(_ job: ExportJob, excluding collisions: Set<URL> = []) -> URL {
        guard !collisions.isEmpty || FileManager.default.fileExists(atPath: job.destinationURL.path) else {
            return job.destinationURL
        }
        var reserved = Set(
            exportJobs.compactMap { candidate in
                candidate.id == job.id ? nil : candidate.destinationURL.standardizedFileURL
            }
        )
        reserved.formUnion(collisions)
        return uniqueExportDestinationURL(
            folder: job.destinationURL.deletingLastPathComponent(),
            baseName: job.destinationURL.deletingPathExtension().lastPathComponent,
            pathExtension: job.recipe.fileExtension,
            reserved: &reserved
        )
    }

    func loadExportQueue() {
        isLoadingExportQueue = true
        defer { isLoadingExportQueue = false }
        let url = storage.exportQueue
        guard FileManager.default.fileExists(atPath: url.path) else {
            exportJobs = []
            exportRecipe = .standardJPEG
            return
        }

        do {
            let data = try Data(contentsOf: url)
            var document = try JSONDecoder().decode(ExportQueueDocument.self, from: data)
            guard document.schemaVersion <= ExportQueueDocument.currentSchemaVersion else {
                throw ExportQueueStoreError.unsupportedSchema(document.schemaVersion)
            }
            // The other writer's running jobs and temporary files are live.
            if !libraryWriter.canWrite() {
                exportJobs = document.jobs
                exportRecipe = document.lastRecipe.normalizedDraft
                return
            }
            ExportFile.removeStaleFiles(for: document.jobs)
            document.recoverInterruptedJobs(wasCommitted: ExportFile.wasCommitted)
            for index in document.jobs.indices {
                if document.jobs[index].asset.filmAnalysis?.version == -1 {
                    document.jobs[index].asset.filmAnalysis?.version = FilmAnalysis.pendingSourceVersion
                }
                guard let profile = document.jobs[index].flatFieldProfile else { continue }
                let upgraded = profile.upgradedFromMirroredRows()
                guard upgraded != profile else { continue }
                document.jobs[index].flatFieldProfile = upgraded
                // Measured through the old map; recomputed before export.
                if document.jobs[index].rollDensityReference?.sourceFlatFieldRevision == profile.renderRevision {
                    document.jobs[index].rollDensityReference = nil
                }
            }
            exportJobs = document.jobs
            exportPause = document.pause
            previousExport = document.previous
            if previousExportDestination?.folder.path != previousExport?.folder.path { previousExportDestination = nil }
            exportRecipe = document.lastRecipe.normalizedDraft
            saveExportQueue()
        } catch {
            exportJobs = []
            exportRecipe = .standardJPEG
            reportUnreadableSideFile(url, StudioMessage("studio.readQueue", "导出队列读取失败：") + .failure(error))
        }
    }

    @discardableResult
    func saveExportQueue() -> Bool {
        guard canWriteExportQueue else { return false }
        exportRecipeSaveTask?.cancel()
        exportRecipeSaveTask = nil
        do {
            if let pause = exportPause, !exportJobs.contains(where: { $0.status == .queued && $0.rootFolder.path == pause.root.path }) {
                exportPause = nil
                startExportQueueIfNeeded()
            }
            var document = ExportQueueDocument(lastRecipe: exportRecipe, jobs: exportJobs)
            document.pause = exportPause
            document.previous = previousExport
            try libraryWriter.writeSideFile(JSONEncoder().encode(document), to: storage.exportQueue)
            if isExportQueuePausedForSave && !exportJobs.contains(where: { $0.status == .queued }) {
                isExportQueuePausedForSave = false
            }
            hasUnwrittenExportChanges = false
            exportWriteFailed = false
            return true
        } catch {
            hasUnwrittenExportChanges = true
            exportWriteFailed = true
            let message = StudioMessage("studio.queueSave", "导出队列保存失败：%@", error.localizedDescription)
            if isLoadingExportQueue, let previous = alert {
                alert = previous + .literal("\n\n") + message
            } else {
                alert = message
            }
            return false
        }
    }
}

private enum ExportQueueStoreError: StudioMessageError {
    case unsupportedSchema(Int)

    var errorDescription: String? { notice.text }

    var notice: StudioMessage {
        switch self {
        case let .unsupportedSchema(version):
            StudioMessage("studio.queueVersion", "导出队列版本 %@ 新于当前 JNL，请先升级软件。", version)
        }
    }
}

// MARK: - Dock feedback

package extension LibraryStore {
    /// Shows queued, running and failed exports on the Dock icon so progress
    /// stays visible while JNL is in the background.
    func updateDockBadge() {
        let attention = pendingExportCount + failedExportCount
        let label = attention > 0 ? "\(attention)" : nil
        platform.setExportBadge(label)
    }
}

// MARK: - Export naming and metadata

package extension LibraryStore {
    /// Token values for `ExportFilenameTemplate`; `seq` is the photo's
    /// position in this export batch.
    func exportTemplateValues(for asset: FilmAsset, sequence: Int, date: Date) -> [String: String] {
        let roll = location(of: asset.id).map { rolls[$0.roll] }
        return [
            "name": asset.filenameStem,
            "title": asset.title ?? "",
            "caption": asset.caption ?? "",
            "roll": roll?.name ?? "",
            "stock": roll?.filmStock ?? "",
            "seq": String(format: "%03d", sequence),
            "date": Self.exportDateFormatter.string(from: date),
            "rating": String(asset.rating),
            "camera": roll?.filmCamera ?? "",
            "iso": roll?.ratedISO.map { "ISO\($0)" } ?? "",
            "frame": frameLabel(of: asset) ?? "",
            "shot": asset.record?.compactDate ?? "",
            "sleeve": roll?.processing?.sleeve ?? "",
            "developer": roll?.processing?.developer ?? "",
            "push": roll?.processing?.pushForFilename ?? ""
        ]
    }

    /// Gregorian digits regardless of the user's calendar and locale.
    private static let exportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()

    func exportBaseName(for asset: FilmAsset, sequence: Int, date: Date, recipe: ExportRecipe) -> String {
        guard let template = recipe.normalized.filenameTemplate else { return asset.filenameStem }
        return ExportFilenameTemplate.render(
            template,
            values: exportTemplateValues(for: asset, sequence: sequence, date: date)
        )
    }

    /// First filename the current recipe would produce, for the export sheet.
    var exportFilenamePreview: String {
        let recipe = exportRecipe.normalized
        let photos = exportDraftAssets.isEmpty ? [selectedAsset].compactMap { $0 } : exportDraftAssets
        guard let i = photos.firstIndex(where: { !recipe.isNegativeMaster || $0.canExportMaster }) else { return "" }
        let asset = photos[i]
        var number = i + 1
        if i > 0, usesRollFolders, let roll = location(of: asset.id)?.roll {
            number = 1 + photos.prefix(i).count { location(of: $0.id)?.roll == roll }
        }
        return exportBaseName(for: asset, sequence: number, date: .now, recipe: recipe)
            + recipe.filenameSuffix + "." + recipe.fileExtension
    }

    /// Where a photo sits on its roll. Versions of a photo share its number.
    func frameNumber(of asset: FilmAsset) -> Int? {
        guard let place = location(of: asset.id) else { return nil }
        var seen = Set<UUID>()
        for other in rolls[place.roll].assets where other.trashedAt == nil {
            seen.insert(other.familyID)
            if other.familyID == asset.familyID { return seen.count }
        }
        return nil
    }

    /// Caption fields the recipe asks for that some photo in the draft
    /// cannot fill, so the sheet can say where to add them.
    var missingCaptionFields: [FrameCaptionField] {
        guard let frame = exportRecipe.frame?.normalized else { return [] }
        let details = exportDraftAssets.map { exportMetadata(for: $0) }
        return frame.caption.filter { field in
            details.contains { metadata in
                switch field {
                case .stock: metadata.filmStock?.isEmpty != false
                case .camera: metadata.filmCamera?.isEmpty != false
                case .lens: (metadata.record?.lens ?? metadata.filmLens)?.isEmpty != false
                case .exposure: metadata.record?.exposure.isEmpty != false
                case .date: metadata.record?.exposedAt == nil
                case .number: false
                }
            }
        }
    }

    /// Independent of the selection and its screen sort. Copies share one second.
    internal func filmOrderForExport(_ photos: [FilmAsset]) -> [UUID: Int] {
        let wanted = Set(photos.compactMap { asset in
            asset.record?.exposedAt?.count == 10 ? location(of: asset.id)?.roll : nil
        })
        guard !wanted.isEmpty else { return [:] }
        let frames = wanted.flatMap { rolls[$0].assets.filter { $0.trashedAt == nil } }
        var result = [UUID: Int](), counts = [Int: Int]()
        for frame in sortedByFrameNumber(frames) where result[frame.familyID] == nil {
            guard let roll = location(of: frame.id)?.roll else { continue }
            result[frame.familyID] = counts[roll, default: 0]
            counts[roll, default: 0] += 1
        }
        return result
    }

    func exportMetadata(for asset: FilmAsset, exposureIndex: Int? = nil) -> ExportMetadata {
        let roll = location(of: asset.id).map { rolls[$0.roll] }
        var record = asset.record
        record?.trackPlace = nil
        return ExportMetadata(
            title: asset.title?.isEmpty == false ? asset.title! : asset.filenameStem,
            rating: asset.rating,
            colorLabel: asset.colorLabel,
            filmStock: roll?.filmStock,
            rollName: roll?.name,
            filmCamera: roll?.filmCamera,
            filmLens: roll?.filmLens,
            ratedISO: roll?.ratedISO,
            rollNotes: roll?.rollNotes,
            photoKeywords: asset.keywords,
            photoTitle: asset.title,
            caption: asset.caption,
            frameNumber: frameNumber(of: asset),
            record: record,
            exposureIndex: asset.record?.exposedAt?.count == 10 ? exposureIndex : nil,
            digitizedAt: asset.record?.exposedAt == nil ? nil : ExportMetadata.scanTime(asset.capturedAt)
        )
    }
}

package extension LibraryStore {
    var exportQueueSummary: String {
        let failed = failedExportCount
        return failed == 0
            ? L10n.text("共 %@ 项", exportJobs.count)
            : L10n.text("共 %@ 项，%@ 项失败", exportJobs.count, failed)
    }

    func isExportSnapshot(_ job: ExportJob) -> Bool {
        libraryLockMessage != nil && !job.status.isFinished && activeExportJob?.id != job.id
    }

    func exportStatusTitle(_ job: ExportJob) -> String {
        if isExportSnapshot(job) { return job.status == .running ? L10n.text("只读快照 · 导出中") : L10n.text("只读快照 · 排队中") }
        if job.cancellationRequested { return L10n.text("正在取消") }
        return switch job.status {
        case .queued: L10n.text("等待中")
        case .running: L10n.text("正在导出")
        case .completed: job.skipped == true ? L10n.catalogueTitle("windows.queue.skipped", fallback: "已跳过，文件已存在") : L10n.text("已完成")
        case .failed: L10n.text("失败")
        case .cancelled: L10n.text("已取消")
        }
    }

    var canClearFinishedExports: Bool { finishedExportCount > 0 && exportQueueWriteProtection == nil }
    var canManagePendingExports: Bool { pendingExportCount > 0 && exportQueueWriteProtection == nil }

    func canCancelExport(_ job: ExportJob) -> Bool {
        !job.status.isFinished && !job.cancellationRequested && exportQueueWriteProtection == nil
    }

    func canRetryExport(_ job: ExportJob) -> Bool {
        job.canRetry && exportQueueWriteProtection == nil
    }
}
