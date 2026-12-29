import Foundation
import JNLCore

// MARK: - Files that are already there

package extension LibraryStore {
    static let sameNameDefaultsKey = "JNLExportSameName"

    /// Every file the export panel would write, photo by photo.
    internal func exportRequests(
        recipe: ExportRecipe, folder: URL, date: Date, photos: [FilmAsset]? = nil, sequences: [UUID: Int]? = nil
    ) -> [(asset: FilmAsset, recipe: ExportRecipe, request: ExportRequest)] {
        let recipe = recipe.normalized
        // The settings of the panel first, then every plan that goes along.
        let plans = sequences == nil ? exportPlans.active : []
        let names = usesRollFolders ? rollFolderNames(in: folder) : [:]
        var numbers = [URL: Int]()
        return (photos ?? exportDraftAssets).flatMap { asset in
            let name = names.isEmpty ? nil : location(of: asset.id).flatMap { names[rolls[$0.roll].id] }
            let root = name.map { folder.appendingPathComponent($0, isDirectory: true) } ?? folder
            numbers[root, default: 0] += 1
            let outputs = [(recipe: recipe, folder: root)]
                + plans.map { (recipe: $0.recipe.normalized, folder: exportFolder(for: $0, in: root)) }
            let finishedSize = exportedPixelSize(asset)
            return outputs.enumerated().filter { !$0.element.recipe.isNegativeMaster || asset.canExportMaster }.map { index, output in
                let (settings, folder) = output
                let size = settings.isLinearDNG ? negativePixelSize(asset) : finishedSize
                let recipe = settings.forOutput(asset.adjustments, isConverted: asset.isConverted, hasColorLook: colorLook(for: asset) != nil)
                return (asset, recipe, ExportRequest(
                    photo: asset.id, folder: folder,
                    baseName: exportBaseName(for: asset, sequence: sequences?[asset.id] ?? numbers[root] ?? 1, date: date, recipe: recipe) + recipe.filenameSuffix,
                    pathExtension: recipe.fileExtension,
                    estimatedBytes: size.map { recipe.estimatedBytes(width: $0.width, height: $0.height) },
                    grayscale: settings.grayscale == true ? recipe.grayscale == true : nil,
                    mainOutput: index == 0, pictureSize: size
                ))
            }
        }
    }

    private func negativePixelSize(_ asset: FilmAsset) -> (width: Double, height: Double)? {
        var bare = asset
        bare.adjustments = asset.adjustments.forLinearNegative
        return exportedPixelSize(bare)
    }

    /// The whole developed photo. nil as long as the scan was not read.
    internal func exportedPixelSize(_ asset: FilmAsset) -> (width: Double, height: Double)? {
        asset.originalFileInfo.map {
            let size = StudioGeometry.detailPixelSize(
                metadata: ImageMetadata(pixelWidth: $0.width, pixelHeight: $0.height).oriented(for: asset), asset: asset
            )
            let whole = filmEdgeCanvas(around: asset, picture: size)
            return (Double(whole.width), Double(whole.height))
        }
    }

    internal func exportTargets(_ policy: SameNamePolicy) -> ExportTargets {
        guard policy != .rename else {
            return ExportTargets(claimed: exportJobs.map(\.destinationURL))
        }
        return ExportTargets(
            policy: policy, originals: originalFiles, exports: knownExports,
            claimed: exportJobs.filter { !$0.status.isFinished }.map(\.destinationURL)
        )
    }

    private var originalFiles: [URL] {
        // Also those in the trash, and those a waiting job still reads.
        Array(Set(rolls.flatMap(\.assets).map(\.url) + exportJobs.flatMap {
            $0.sequence?.sources.map(\.asset.url) ?? [$0.asset.url]
        }))
    }

    internal var knownExports: [(url: URL, photo: UUID)] {
        rolls.flatMap(\.assets).compactMap { asset in asset.lastExport.map { ($0.url, asset.id) } }
            + exportJobs.filter { $0.status == .completed && $0.skipped != true }.map { ($0.destinationURL, $0.asset.id) }
    }

    /// Counts what the panel would do, shortly after its last change.
    func checkExport(recipe: ExportRecipe? = nil, folder: URL? = nil) {
        exportCheckTask?.cancel()
        exportProjection = nil
        guard isShowingExportSetup, let folder = folder ?? exportDestinationFolder else {
            exportPreflight = nil
            return
        }
        // Older bridge clients can preview a folder without changing the
        // saved location. A new recipe must keep checking the same directory.
        let destination: ExportDestination
        if let checked = checkedExportDestination, checked.folder.path == folder.path {
            destination = checked
        } else if let current = exportDestination, current.folder.path == folder.path {
            destination = current
            isProposedExportFolder = false
        } else {
            destination = ExportDestination(folder: folder, directory: try? ExportDirectory(folder))
            isProposedExportFolder = true
            exportPreflight = nil
        }
        checkedExportDestination = destination
        let recipe = recipe ?? exportRecipe
        if exportProofRecipe != nil, exportProofRecipe != recipe.normalized { cancelExportProof() }
        exportCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, isShowingExportSetup else { return }
            let requests = exportRequests(recipe: recipe, folder: folder, date: .now).map(\.request)
            let targets = exportTargets(exportSameName), freeSpace = exportFreeSpace
            let check = Task.detached(priority: .userInitiated) { () throws -> (ExportDestination, ExportPreflight, ExportProjection?) in
                let verified = try destination.checked()
                var targets = targets
                let free = freeSpace(folder)
                try verified.directory?.check(folder)
                var projection = requests.first.flatMap { first in
                    recipe.normalized.format == .jpeg ? ExportProjection(
                        recipe: recipe.normalized, sampleID: first.photo, sampleGray: first.grayscale == true
                    ) : nil
                }
                let result = targets.preflight(requests, freeBytes: free) { projection?.include($0) }
                try verified.directory?.check(folder)
                return (verified, result, projection)
            }
            let answer = await withTaskCancellationHandler { await check.result } onCancel: { check.cancel() }
            guard !Task.isCancelled, isShowingExportSetup, checkedExportDestination == destination else { return }
            let verified: ExportDestination
            var result: ExportPreflight
            do { (verified, result, exportProjection) = try answer.get() }
            catch {
                exportPreflight = nil
                exportSetupReason = ExportDestination.problem(error)
                return
            }
            if verified != destination, exportDestination == destination { exportDestination = verified }
            checkedExportDestination = verified
            isProposedExportFolder = false
            clearExportFolderProblem()
            let skipped = skippedMasterCount(for: recipe)
            result.skippedMasters = skipped > 0 ? skipped : nil
            let printing = recipe.isNegativeMaster ? exportDraftAssets.filter(\.canExportMaster) : exportDraftAssets
            result.print = recipe.normalized.printCheck(printing.compactMap { recipe.isLinearDNG ? negativePixelSize($0) : exportedPixelSize($0) })
            if usesRollFolders, let sample = requests.dropFirst(exportPlans.active.count).first {
                let relative = sample.folder.pathComponents.dropFirst(folder.pathComponents.count)
                result.folderExample = (Array(relative) + [sample.baseName + "." + sample.pathExtension]).joined(separator: "/")
            }
            exportPreflight = result
        }
    }

    internal func endExportCheck() {
        exportCheckTask?.cancel()
        exportCheckTask = nil
        exportProjection = nil
        checkedExportDestination = nil
        isProposedExportFolder = false
        exportPreflight = nil
    }

    // MARK: While the queue runs

    internal enum ReplacementAnswer {
        case nothingThere, allowed(OriginalIdentity), denied
    }

    /// Other jobs may have written the file since this one was queued.
    private func replacementTargets(for job: ExportJob) -> ExportTargets {
        ExportTargets(
            policy: .replace, originals: originalFiles, exports: knownExports,
            claimed: exportJobs.filter { other in
                other.id != job.id && (!other.status.isFinished
                    || other.status == .completed && other.skipped != true && (other.finishedAt ?? .distantPast) > job.createdAt)
            }.map(\.destinationURL)
        )
    }

    /// Looks at every original of the library, away from the main actor.
    internal func replacementAnswer(
        for job: ExportJob, identities: [URL: OriginalIdentity?]
    ) async -> (answer: ReplacementAnswer, identities: [URL: OriginalIdentity?]) {
        let targets = replacementTargets(for: job), url = job.destinationURL
        return await Task.detached(priority: .userInitiated) {
            var targets = targets, identities = identities
            guard ExportTargets.existing(at: url) != .nothing else { return (.nothingThere, identities) }
            guard let identity = try? OriginalIdentity(url), targets.mayReplace(url, identities: &identities),
                  (try? OriginalIdentity(url)) == identity else { return (.denied, identities) }
            return (.allowed(identity), identities)
        }.value
    }

    /// The last look, in the same turn as the replacement: a file that was
    /// imported while its photo rendered is an original now.
    internal func mayStillReplace(_ job: ExportJob) -> Bool {
        var targets = replacementTargets(for: job)
        return targets.mayReplace(job.destinationURL)
    }
}
