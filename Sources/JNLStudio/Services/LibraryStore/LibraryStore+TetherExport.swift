import Foundation
import JNLCore

package enum TetherExportProblem: String, Codable, Sendable {
    case convert, folder, overlap, space, queue, plan

    package var title: String {
        let fallback = switch self {
        case .convert: "请先打开自动去色罩"
        case .folder: "请选择可写入的导出文件夹"
        case .overlap: "监视和导出文件夹不能相同或互相包含"
        case .space: "导出磁盘空间不足"
        case .queue: "导出队列不可用，请检查队列"
        case .plan: "原来的方案已删除，请重新选择导出方案"
        }
        return L10n.catalogueTitle("tether.exportProblem." + rawValue, fallback: fallback)
    }
}

/// Session bookkeeping lives outside the library and undo history. Finished
/// jobs may disappear from the queue while the camera keeps shooting.
package struct TetherExports: Equatable, Sendable {
    fileprivate var sequences: [UUID: Int] = [:]
    fileprivate var awaitingAnalysis = Set<UUID>()
    fileprivate var pairs = Set<String>()
    fileprivate var records: [UUID: ExportRecord] = [:]
    fileprivate var failures = Set<UUID>()
    package fileprivate(set) var stopped: TetherExportProblem?

    package var exported: Int { records.count }
    package var failed: Int { failures.count }
    package var hasActivity: Bool { !sequences.isEmpty || stopped != nil }
}

package extension LibraryStore {
    private var tetherExportPlan: ExportPlan? {
        exportPlans.plans.first { $0.id == tetherSettings.exportPlanID }
    }

    internal func checkTetherPlan() {
        guard tetherSettings.exportPlanID != nil, tetherExportPlan == nil else { return }
        if tetherSettings.autoExport == true { stopTetherExport(.plan) }
        tetherSettings.exportPlanID = nil
    }

    private var tetherRecipe: ExportRecipe {
        if let plan = tetherExportPlan { return plan.recipe }
        guard let format = tetherSettings.exportFormat else { return exportRecipe }
        return exportRecipe.adoptingEncoding(of: format == .jpeg ? .standardJPEG : .archivalTIFF)
    }

    var tetherExportProblem: TetherExportProblem? {
        if !tetherSettings.converts { return .convert }
        if tetherDraft?.problem == .exportFolder { return .overlap }
        if let problem = tetherDestinationProblem { return problem }
        if let pause = exportPause { return pause.reason == .space ? .space : .folder }
        if isExportQueuePausedForSave || exportQueueProtectionNotice != nil { return .queue }
        return nil
    }

    var tetherAutoExports: Bool {
        tetherSettings.autoExport == true && tether?.exports.stopped == nil && tetherExportProblem == nil
    }

    func setTetherAutoExport(_ enabled: Bool) {
        // The switch is an explicit restart after a disconnected destination
        // returned. Polling alone never authorizes a different directory.
        if enabled, tether?.exports.stopped == .folder, tetherDestinationProblem == nil,
           let folder = exportDestinationFolder, let directory = try? ExportDirectory(folder) {
            exportDestination = ExportDestination(folder: folder, directory: directory)
        }
        refreshTetherDestination()
        guard !enabled || tetherExportProblem == nil else {
            tetherSettings.autoExport = nil
            return
        }
        tether?.exports.stopped = nil
        tetherSettings.autoExport = enabled ? true : nil
    }

    /// Compare components, including through a link to an existing parent of
    /// a not-yet-created roll or plan directory. "In" must not match "Inbox".
    private nonisolated static func overlaps(_ watch: URL, _ destination: URL) -> Bool {
        func resolved(_ url: URL) -> [String] {
            var folder = url.standardizedFileURL
            var suffix: [String] = []
            while !FileManager.default.fileExists(atPath: folder.path) {
                let parent = folder.deletingLastPathComponent()
                guard parent.path != folder.path else { break }
                suffix.append(folder.lastPathComponent)
                folder = parent
            }
            return FolderWatch.resolvedDirectory(folder) + suffix.reversed()
        }
        func nested(_ first: [String], _ second: [String]) -> Bool {
            zip(first, second).allSatisfy { $0.lowercased() == $1.lowercased() }
        }
        // A link inside the watched tree is unsafe even when it points
        // out today. A link outside may lead right back in.
        return nested(watch.standardizedFileURL.pathComponents, destination.standardizedFileURL.pathComponents)
            || nested(resolved(watch), resolved(destination))
    }

    internal func conflictsWithExports(_ watch: URL) -> Bool {
        if let folder = exportDestinationFolder, Self.overlaps(watch, folder) { return true }
        return exportJobs.contains { job in
            !job.status.isFinished && (Self.overlaps(watch, job.rootFolder)
                || Self.overlaps(watch, job.destinationURL.deletingLastPathComponent()))
        }
    }

    /// All ways to pick or move an export, including manual exports and retries.
    func acceptExportFolder(_ folder: URL) -> Bool {
        guard let conflict = exportFolderConflict(folder) else { return true }
        alert = conflict
        return false
    }

    internal func exportFolderConflict(_ folder: URL) -> StudioMessage? {
        guard let watch = tether?.folder ?? tetherDraft?.folder, Self.overlaps(watch, folder) else { return nil }
        return StudioMessage("tether.exportProblem.overlap", "监视和导出文件夹不能相同或互相包含")
    }

    /// A draft cannot interrupt jobs that were already queued. Starting a
    /// session checks those jobs, and we check for retargeted links while it runs.
    internal func checkTetherDestination(of job: ExportJob) throws {
        guard let watch = tether?.folder else { return }
        let directory = job.destinationURL.deletingLastPathComponent()
        if Self.overlaps(watch, directory) || (directory != job.rootFolder && Self.overlaps(watch, job.rootFolder)) {
            if tetherSettings.autoExport == true { stopTetherExport(.overlap) }
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    internal func tetherDestinationChanged() {
        guard tether != nil || tetherDraft != nil else { return }
        if let watch = tetherDraft?.folder {
            if conflictsWithExports(watch) { tetherDraft?.problem = .exportFolder }
            else if tetherDraft?.problem == .exportFolder { setTetherFolder(watch) }
        }
        refreshTetherDestination()
    }

    private nonisolated static func destinationProblem(
        _ destination: ExportDestination?, watch: URL?, freeSpace: @Sendable (URL) -> Int?
    ) -> TetherExportProblem? {
        guard let destination else { return .folder }
        let folder = destination.folder
        if let watch, overlaps(watch, folder) { return .overlap }
        guard (try? destination.checked().directory) != nil, FileManager.default.isWritableFile(atPath: folder.path) else { return .folder }
        return freeSpace(folder) == 0 ? .space : nil
    }

    /// Recheck on selection and immediately before adding a job.
    internal func refreshTetherDestination() {
        if let current = exportDestination, current.directory == nil,
           let verified = try? current.checked(), verified.directory != nil {
            // The selection's observer refreshes the problem with this binding.
            exportDestination = verified
            return
        }
        updateTetherDestination(Self.destinationProblem(
            exportDestination, watch: tether?.folder ?? tetherDraft?.folder, freeSpace: exportFreeSpace
        ))
    }

    /// Keep the switch usable when a disk comes back. Poll off the main
    /// actor and discard an answer for an old session or folder.
    internal func pollTetherDestination(_ id: UUID) async {
        guard let selected = exportDestination, let watch = tether?.folder else { return }
        let destination = tether?.exports.stopped == .folder ? ExportDestination(folder: selected.folder) : selected
        let freeSpace = exportFreeSpace
        let problem = await Task.detached(priority: .utility) {
            Self.destinationProblem(destination, watch: watch, freeSpace: freeSpace)
        }.value
        guard !Task.isCancelled, tether?.id == id, exportDestination == selected else { return }
        updateTetherDestination(problem)
    }

    private func updateTetherDestination(_ problem: TetherExportProblem?) {
        if tetherDestinationProblem != problem { tetherDestinationProblem = problem }
        if tether != nil, tetherSettings.autoExport == true, let reason = tetherExportProblem, reason != .convert {
            stopTetherExport(reason)
        }
    }

    internal func stopTetherExport(_ problem: TetherExportProblem) {
        tether?.exports.stopped = problem
        tether?.exports.awaitingAnalysis.removeAll()
        tetherSettings.autoExport = nil
    }

    internal func registerTetherExports(_ arrivals: ArraySlice<FilmAsset>, after count: Int) {
        guard tetherAutoExports else { return }
        for (offset, asset) in arrivals.enumerated() where asset.isDeveloped {
            // FolderWatch normally chooses the RAW. A companion can also arrive
            // minutes later, after its other half has left the watched folder.
            let file = WatchedFile(url: asset.url, size: 0, modified: .distantPast)
            if file.isCompanion || StudioGeometry.isRAW(asset.url) {
                guard tether?.exports.pairs.insert(file.stem).inserted == true else { continue }
            }
            tether?.exports.sequences[asset.id] = count + offset + 1
            tether?.exports.awaitingAnalysis.insert(asset.id)
        }
    }

    /// Called by both preview and thumbnail commits, after roll white and
    /// automatic balance have settled. A later render cannot claim it again.
    /// Without `isFinal` a frame whose Dmax still has to be measured against
    /// the base of its roll waits for that second pass. Exported earlier, the
    /// same picture would be reported as out of date a moment later.
    internal func exportMeasuredArrival(_ id: UUID, isFinal: Bool = false) {
        guard tether?.exports.awaitingAnalysis.contains(id) == true, let asset = asset(withID: id),
              asset.isDeveloped, asset.isSlide == true || asset.filmAnalysis?.version == FilmAnalysis.currentVersion,
              isFinal || !awaitsRollMaximum(asset) else { return }
        tether?.exports.awaitingAnalysis.remove(id)
        guard tetherAutoExports else { return }
        enqueueTetherExports([asset])
    }

    private func awaitsRollMaximum(_ asset: FilmAsset) -> Bool {
        guard let statistics = asset.filmAnalysis?.densityStatistics, statistics.filmBaseSource == .frameHighlight,
              let base = renderedRollDensityReference(for: asset) else { return false }
        return statistics.maximumDensityBaseLinear != base.filmBaseLinear
    }

    /// The second pass of a photo can be dropped when the selection moves on.
    internal func exportWaitingArrivals() {
        guard let exports = tether?.exports else { return }
        for id in exports.awaitingAnalysis.sorted(by: { exports.sequences[$0] ?? 0 < exports.sequences[$1] ?? 0 }) {
            exportMeasuredArrival(id, isFinal: true)
        }
    }

    internal func finishTetherExport(_ job: ExportJob) {
        guard let session = tether, job.tetherSessionID == session.id else { return }
        if job.status == .failed {
            tether?.exports.failures.insert(job.asset.id)
        } else {
            tether?.exports.failures.remove(job.asset.id)
            var record = ExportRecord(job, date: job.finishedAt ?? .now)
            record.filmEdge = filmEdge(around: job.asset)?.identity
            tether?.exports.records[job.asset.id] = record
        }
    }

    var staleTetherExports: [FilmAsset] {
        guard let session = tether, !session.exports.records.isEmpty else { return [] }
        let busy = Set(exportJobs.filter { $0.tetherSessionID == session.id && !$0.status.isFinished }.map(\.asset.id))
        return session.exports.records.compactMap { id, record -> FilmAsset? in
            guard !busy.contains(id), let photo = asset(withID: id), photo.trashedAt == nil, photo.isDeveloped else { return nil }
            // A manual export in between can point at a different file.
            var probe = photo
            probe.lastExport = record
            // A flat master in the export panel has no say in the plan used here.
            var recipe = exportRecipe
            recipe.picture = nil
            recipe.grayscale = record.grayscale
            return exportState(of: probe, using: recipe) == .changed ? photo : nil
        }.sorted { (session.exports.sequences[$0.id] ?? 0) < (session.exports.sequences[$1.id] ?? 0) }
    }

    func reexportTetherChanges() {
        let photos = staleTetherExports
        if !photos.isEmpty { enqueueTetherExports(photos) }
    }

    private func enqueueTetherExports(_ photos: [FilmAsset]) {
        refreshTetherDestination()
        guard let session = tether, let folder = exportDestinationFolder, tetherExportProblem == nil else { return }
        guard canWriteExportQueue else { stopTetherExport(.queue); return }
        let scope = exportScope(of: photos)
        tether?.exports.failures.formUnion(scope.skipped.ids)
        guard !scope.ready.isEmpty else { return }
        let recipe = tetherRecipe.normalized
        // A slide has no master. The bar counts it instead of passing over it.
        let withoutMaster = recipe.isFlatMaster ? scope.ready.filter { !$0.canExportMaster } : []
        tether?.exports.failures.formUnion(withoutMaster.map(\.id))
        enqueueExports(
            scope.ready, recipe: recipe, folder: folder, masterSkips: withoutMaster.count, tetherSequences: session.exports.sequences
        )
    }
}
