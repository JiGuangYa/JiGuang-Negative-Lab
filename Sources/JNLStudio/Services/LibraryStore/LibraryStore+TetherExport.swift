import Foundation
import JNLCore

package enum TetherExportProblem: String, Codable, Sendable {
    case convert, folder, overlap, space, queue

    package var title: String {
        let fallback = switch self {
        case .convert: "请先打开自动去色罩"
        case .folder: "请选择可写入的导出文件夹"
        case .overlap: "监视和导出文件夹不能相同或互相包含"
        case .space: "导出磁盘空间不足"
        case .queue: "导出队列不可用，请检查队列"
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
    var tetherExportPlan: ExportPlan? {
        exportPlans.plans.first { $0.id == tetherSettings.exportPlanID }
    }

    var tetherExportProblem: TetherExportProblem? {
        if !tetherSettings.converts { return .convert }
        if tetherDraft?.problem == .exportFolder { return .overlap }
        if let problem = tetherDestinationProblem { return problem }
        if let pause = exportPause { return pause.reason == .space ? .space : .folder }
        if isExportQueuePausedForSave || !canWriteExportQueue { return .queue }
        return nil
    }

    var tetherAutoExports: Bool {
        tetherSettings.autoExport == true && tether?.exports.stopped == nil && tetherExportProblem == nil
    }

    func setTetherAutoExport(_ enabled: Bool) {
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
    private static func overlaps(_ watch: URL, _ destination: URL) -> Bool {
        func components(_ url: URL) -> [String] {
            var folder = url.standardizedFileURL
            var suffix: [String] = []
            while !FileManager.default.fileExists(atPath: folder.path) {
                let parent = folder.deletingLastPathComponent()
                guard parent.path != folder.path else { break }
                suffix.append(folder.lastPathComponent)
                folder = parent
            }
            let root = folder.resolvingSymlinksInPath().standardizedFileURL
            return (root.pathComponents + suffix.reversed()).map { $0.precomposedStringWithCanonicalMapping.lowercased() }
        }
        let a = components(watch), b = components(destination)
        return a.starts(with: b) || b.starts(with: a)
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
        guard let watch = tether?.folder ?? tetherDraft?.folder, Self.overlaps(watch, folder) else { return true }
        alert = StudioMessage("tether.exportProblem.overlap", "监视和导出文件夹不能相同或互相包含")
        return false
    }

    internal func tetherDestinationChanged() {
        guard tether != nil || tetherDraft != nil else { return }
        if let watch = tetherDraft?.folder {
            if conflictsWithExports(watch) { tetherDraft?.problem = .exportFolder }
            else if tetherDraft?.problem == .exportFolder { setTetherFolder(watch) }
        }
        refreshTetherDestination()
    }

    /// Check on folder changes and watch ticks, never on every view redraw.
    internal func refreshTetherDestination() {
        let problem: TetherExportProblem?
        if let folder = exportDestinationFolder {
            if let watch = tether?.folder ?? tetherDraft?.folder, Self.overlaps(watch, folder) { problem = .overlap }
            else if !ExportPause.isDirectory(folder) || !FileManager.default.isWritableFile(atPath: folder.path) { problem = .folder }
            else if exportFreeSpace(folder) == 0 { problem = .space }
            else { problem = nil }
        } else { problem = .folder }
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
    internal func exportMeasuredArrival(_ id: UUID) {
        guard tether?.exports.awaitingAnalysis.contains(id) == true, let asset = asset(withID: id),
              asset.isDeveloped, asset.isSlide == true || asset.filmAnalysis?.version == FilmAnalysis.currentVersion else { return }
        tether?.exports.awaitingAnalysis.remove(id)
        guard tetherAutoExports else { return }
        enqueueTetherExports([asset])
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
            var recipe = exportRecipe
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
        let scope = exportScope(of: photos)
        tether?.exports.failures.formUnion(scope.skipped.ids)
        guard !scope.ready.isEmpty else { return }
        let recipe = (tetherExportPlan?.recipe ?? exportRecipe).normalized
        enqueueExports(scope.ready, recipe: recipe, folder: folder, tetherSequences: session.exports.sequences)
    }
}
