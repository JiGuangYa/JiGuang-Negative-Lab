import Foundation
import JNLCore

/// The token binds labels, crop metadata and the binary pixel response to
/// one attempt. The same recipe can occur twice while a codec is unwinding.
package struct ExportProofState: Codable, Equatable, Sendable {
    package let token: UUID
    package var info: ExportProofInfo?
    package var failure: ExportProofFailure?
}

/// Native encoders can finish a synchronous call after cancellation. Allow
/// one worker to unwind and one replacement to wait, even on a stalled disk.
/// A superseded slider value never holds up the replacement behind it.
@MainActor
final class ExportProofLane {
    private var occupied = false
    private var pending: CheckedContinuation<Bool, Never>?

    func enter() async -> Bool {
        guard occupied else { occupied = true; return true }
        return await withCheckedContinuation { waiter in
            discardPending()
            pending = waiter
        }
    }

    func discardPending() {
        pending?.resume(returning: false)
        pending = nil
    }

    func leave() {
        guard let pending else { occupied = false; return }
        self.pending = nil
        pending.resume(returning: true)
    }
}

package extension LibraryStore {
    var exportProofBlock: ExportProofFailure? {
        guard isShowingExportSetup, let id = exportDraftAssets.first?.id else { return .changed }
        if isLibraryWriteProtected || exportQueueProtectionNotice != nil { return .locked }
        if isBatchRunning || isImporting || isImportingFlatField || isAnalyzingFilmStrip || pendingExportCount > 0
            || contactSheetTask != nil || photoPrintTask != nil || webAlbumTask != nil || platform.isShortOfMemory {
            return .busy
        }
        guard let asset = asset(withID: id), asset.trashedAt == nil, asset.isDeveloped else { return .changed }
        _ = sourceAvailabilityRevision
        if sourceAvailability[asset.url] == false { return .offline }
        return nil
    }

    var exportProofEstimate: ExportProofEstimate? {
        guard let info = exportProof?.info, let projection = exportProjection, let check = exportPreflight,
              exportProofRecipe == projection.recipe, exportProofBlock == nil else { return nil }
        return projection.estimate(info, preflight: check)
    }

    func cancelExportProof(token: UUID? = nil) {
        guard token == nil || token == exportProof?.token else { return }
        exportProofTask?.cancel()
        proofLane.discardPending()
        exportProof = nil
        exportProofRecipe = nil
        exportProofSample = nil
        exportProofImage = nil
    }

    internal func interruptExportProof(_ reason: ExportProofFailure) {
        guard let token = exportProof?.token else { return }
        cancelExportProof()
        exportProof = .init(token: token, failure: reason)
    }

    /// A change notification for the disk can arrive after the JPEG was
    /// displayed. Recheck only this original, without holding its JPEG.
    @discardableResult
    internal func verifyExportProofSource() -> Task<Void, Never>? {
        guard let token = exportProof?.token, let sample = exportProofSample else { return nil }
        let asset = sample.input.asset, expected = sample.source
        return Task { [weak self] in
            let live = await Task.detached { PreviewSourceIdentity(asset) }.value
            guard let self, exportProof?.token == token, live != expected else { return }
            interruptExportProof(live == nil ? .offline : .changed)
        }
    }

    func requestExportProof(token: UUID, recipe: ExportRecipe, x: Double, y: Double) {
        exportProofTask?.cancel()
        exportProofImage = nil
        let draft = recipe.normalized
        guard draft.format == .jpeg, (0...1).contains(x), (0...1).contains(y),
              let id = exportDraftAssets.first?.id, exportProofBlock == nil else {
            cancelExportProof()
            return
        }
        if exportProofRecipe != draft { exportProofSample = nil }
        exportProofRecipe = draft
        exportProof = ExportProofState(token: token)
        let expected = previewAnalysisSource.flatMap { $0.id == id ? $0 : nil } ?? renderSources[id]
        exportProofTask = Task { [weak self] in
            guard let self, !Task.isCancelled, await proofLane.enter() else { return }
            defer {
                proofLane.leave()
                if !Task.isCancelled { exportProofTask = nil }
            }
            do {
                try await Task.sleep(for: exportProofSample == nil ? proofDelay : .milliseconds(35))
                try Task.checkCancellation()
                let input = try proofInput(for: id, recipe: draft)
                let engine = exportPipeline
                let sample: ExportProofSample
                if let cached = exportProofSample, cached.input == input {
                    sample = cached
                } else {
                    exportProofSample = nil
                    sample = try await withPagesPaused {
                        try await ExportProofSample.encode(input, engine: engine, expected: expected)
                    }
                }
                let (info, image) = try await sample.detail(engine, x: x, y: y)
                try Task.checkCancellation()
                guard try proofInput(for: id, recipe: draft) == input, exportProof?.token == token else {
                    throw ExportProofFailure.changed
                }
                exportProofSample = sample
                exportProofImage = image
                exportProof = .init(token: token, info: info)
            } catch {
                guard !Task.isCancelled, exportProof?.token == token else { return }
                exportProofSample = nil
                exportProof = .init(token: token, failure: error as? ExportProofFailure ?? .failed)
            }
        }
    }

    private func proofInput(for id: UUID, recipe: ExportRecipe) throws -> ExportProofInput {
        if let block = exportProofBlock { throw block }
        guard exportDraftAssets.first?.id == id, let asset = asset(withID: id) else { throw ExportProofFailure.changed }
        let reference = exportRollDensityReference(for: asset, recipe: recipe)
        // A queued borderless negative can gain a new film base after the
        // queue measures siblings. A proof must neither analyse the entire
        // roll nor silently omit a correction that could affect the file.
        if reference == nil, asset.isConverted, asset.adjustments.resolvedNegativeConversionMethod == .densityV1,
           asset.filmAnalysis?.densityStatistics?.hasOwnFilmBorder != true, let place = location(of: id) {
            let roll = rolls[place.roll], revision = roll.flatFieldProfile?.effectiveRenderRevision
            if roll.assets.contains(where: { photo in
                photo.trashedAt == nil && photo.isConverted && photo.adjustments.resolvedNegativeConversionMethod == .densityV1
                    && (photo.filmAnalysis?.densityStatistics == nil || photo.filmAnalysis?.sourceFlatFieldRevision != revision)
                    && sourceAvailability[photo.url] != false
            }) { throw ExportProofFailure.analysis }
        }
        let index = filmOrderForExport([asset])[asset.familyID]
        let metadata = signedMetadata(exportMetadata(for: asset, exposureIndex: index), date: .now)
        return ExportProofInput(asset: asset, look: colorLook(for: asset), flat: flatFieldProfile(for: asset),
                                reference: reference, edge: filmEdge(around: asset), recipe: recipe, metadata: metadata)
    }
}
