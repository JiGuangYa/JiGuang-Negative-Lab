import Foundation
import JNLCore

// MARK: - What has been exported, and what changed since

/// Everything an answer of `exportState(of:)` was worked out from.
struct ExportStateInput: Equatable {
    let record: ExportRecord
    let adjustments: FilmAdjustments
    let analysis: FilmAnalysis?
    let info: OriginalFileInfo?
    let sourceCrop: NormalizedRect?
    let orientation: RAWSourceOrientation?
    let isDeveloped: Bool
    let isSlide: Bool?
    let hasColorLook: Bool
    let grayscale: Bool?
    let flatField: UUID?
    let rollBase: RGBValue?
    let filmEdgeSourceFingerprint: String?
}

package extension LibraryStore {
    /// Compares the photo as it is now with its last exported file. Undoing
    /// back to what was exported makes the file current again.
    func exportState(of asset: FilmAsset) -> ExportState {
        guard let record = asset.lastExport else { return .never }
        let look = colorLook(for: asset) != nil
        let input = ExportStateInput(
            record: record, adjustments: asset.adjustments, analysis: asset.filmAnalysis, info: asset.originalFileInfo,
            sourceCrop: asset.sourceCrop, orientation: asset.rawSourceOrientation, isDeveloped: asset.isDeveloped, isSlide: asset.isSlide,
            hasColorLook: look,
            grayscale: exportRecipe.forOutput(asset.adjustments, isConverted: asset.isConverted, hasColorLook: look).grayscale,
            flatField: thumbnailFlatFieldRevision(for: asset),
            rollBase: renderedRollDensityReference(for: asset)?.filmBaseLinear,
            filmEdgeSourceFingerprint: asset.adjustments.resolvedFilmEdgeChoice == .roll
                ? filmEdgeSource(for: asset)?.fingerprint : nil
        )
        if let known = exportStates[asset.id], known.input == input { return known.state }
        var now = ExportRecord(
            of: asset, hasColorLook: input.hasColorLook, flatField: input.flatField,
            rollBase: input.rollBase, filmEdgeSourceFingerprint: input.filmEdgeSourceFingerprint
        )
        now.grayscale = input.grayscale
        let state: ExportState = record.shows(now) ? .current : .changed
        exportStates[asset.id] = (input, state)
        return state
    }

    /// The photos "export again" would take: those of a roll, of the
    /// selection, or else everything on screen.
    func changedSinceExport(_ source: StudioCommand.Source = .menu) -> [FilmAsset] {
        let photos: [FilmAsset]
        switch source {
        case .roll(let id): photos = rolls.first { $0.id == id }?.assets.filter { $0.trashedAt == nil } ?? []
        case .photo(let id): photos = selectedAssetIDs.contains(id) ? selectedAssets : asset(withID: id).map { [$0] } ?? []
        default: photos = selectedSection == .trash ? [] : hasMultipleSelection ? selectedAssets : filteredAssets
        }
        return photos.filter { exportState(of: $0) == .changed }
    }

    func reexportChanged(_ source: StudioCommand.Source = .menu) {
        let photos = changedSinceExport(source)
        guard !photos.isEmpty else {
            statusNotice = StudioMessage("studio.nothingChanged", "没有导出后改过的照片")
            return
        }
        beginExport(photos)
    }

    /// Shows the last exported file, or its folder when the file is gone.
    func revealLastExport(of id: UUID) {
        if let record = asset(withID: id)?.lastExport { revealExport(record.url) }
    }

    /// Only a finished file counts. Failed, cancelled and skipped jobs leave
    /// the record of the file before.
    func recordExport(_ job: ExportJob, date: Date = .now) {
        guard let asset = asset(withID: job.asset.id) else { return }
        var record = ExportRecord(job, date: date)
        record.filmEdgeSourceFingerprint = job.asset.adjustments.resolvedFilmEdgeChoice == .roll
            ? filmEdgeSource(for: job.asset)?.fingerprint : nil
        // A retried job may be older than a file that is still up to date.
        if exportState(of: asset) == .current, let last = asset.lastExport, !last.shows(record) { return }
        mutateAsset(asset.id) { $0.lastExport = record }
        saveLibrary()
    }

    /// Files that were finished while the library could not be saved any
    /// more, and those from before JNL kept a record.
    internal func recordExportsFromQueue() {
        guard !isLibraryWriteProtected else { return }
        for job in exportJobs where job.status == .completed && job.skipped != true {
            guard let asset = asset(withID: job.asset.id), let date = job.finishedAt,
                  asset.lastExport.map({ $0.date < date }) ?? true else { continue }
            recordExport(job, date: date)
        }
    }

    /// An undo takes back edits, not the files that were written meanwhile.
    internal func keepingExports(_ restored: [FilmRoll]) -> [FilmRoll] {
        let records = Dictionary(
            rolls.lazy.flatMap(\.assets).compactMap { asset in asset.lastExport.map { (asset.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        guard !records.isEmpty else { return restored }
        var result = restored
        for r in result.indices {
            for i in result[r].assets.indices {
                if let record = records[result[r].assets[i].id], result[r].assets[i].lastExport != record {
                    result[r].assets[i].lastExport = record
                }
            }
        }
        return result
    }
}
