import Foundation
import JNLCore

package extension FilmAsset {
    /// Slides and undeveloped scans keep the choice for later.
    var wantsRollEdge: Bool { isConverted && isSlide != true && adjustments.resolvedFilmEdgeChoice == .roll }

    /// What a photo is recognised by as the source of an edge. The folder is
    /// left out: it may move, and a roll package takes this along.
    var filmEdgeFingerprint: String {
        originalFileInfo.map { "\($0.width)x\($0.height):\($0.byteCount ?? 0)" } ?? ""
    }
}

/// The film edge of one frame around the photos of its roll that were scanned
/// without theirs. See `FilmEdgeMount`.
package extension LibraryStore {
    /// The edge this photo is finished with. nil if it wants none or its roll has none.
    func filmEdge(around asset: FilmAsset) -> FilmEdgeSourceSnapshot? {
        guard asset.wantsRollEdge, let location = location(of: asset.id) else { return nil }
        return rolls[location.roll].filmEdgeSource
    }

    internal func filmEdge(for job: ExportJob) -> FilmEdgeSourceSnapshot? {
        if let frozen = job.filmEdge { return frozen.source }
        return filmEdge(around: job.asset)
    }

    /// The size of the finished photo with the film around it.
    func filmEdgeCanvas(around asset: FilmAsset, picture: CGSize) -> CGSize {
        guard let mount = filmEdgeMount(around: asset, picture: picture) else { return picture }
        return CGSize(width: Double(mount.canvas.width), height: Double(mount.canvas.height))
    }

    private func filmEdgeMount(around asset: FilmAsset, picture: CGSize) -> FilmEdgeMount? {
        FilmEdgeMount(
            filmEdge(around: asset), for: asset.adjustments, isNegative: true,
            picture: .init(width: Int(picture.width.rounded()), height: Int(picture.height.rounded()))
        )
    }

    /// The film drawn around the picture in the workspace. The picture and
    /// everything that is measured on it stay as they are without it. Tools
    /// that change its outline have the space to themselves.
    var stageFilmEdge: FilmEdgeMount? {
        guard let asset = selectedAsset, asset.wantsRollEdge, !isShowingOriginal, !isSpatialEditing, !isEditingFilmAperture, comparison == nil,
              let picture = previewPage(for: asset) ?? (previewAssetID == asset.id && !renderedPreviewGeometry.isOriginal ? previewImage : nil)
        else { return nil }
        // Running through a roll shows the thumbnails, which have their edge.
        if let shown = stagePicture, shown !== picture { return nil }
        return filmEdgeMount(around: asset, picture: CGSize(width: Double(picture.width), height: Double(picture.height)))
    }

    // MARK: Choice

    var filmEdgeBlock: FilmEdgeDetector.SourceFailure? {
        if isLibraryWriteProtected { return .readOnly }
        if selectedSection == .trash { return .noCandidate }
        if isBatchRunning { return .busy }
        return nil
    }

    /// For all selected photos while they are developed together. Locked photos keep theirs.
    func setFilmEdgeChoice(_ choice: FilmEdgeChoice) {
        guard filmEdgeBlock == nil, let selectedAssetID else { return }
        let others = linkDevelopment ? changeable(effectiveSelectionIDs) : []
        let ids = Set(others).union([selectedAssetID]).filter { id in
            asset(withID: id).map { $0.isSlide != true && $0.adjustments.resolvedFilmEdgeChoice != choice } == true
        }
        guard !ids.isEmpty, registerUndo(.init(.filmEdgeChoice), coalescing: "film-edge|\(selectedAssetID)", changing: photoInView) else { return }
        isShowingOriginal = false
        for id in ids {
            mutateAsset(id) {
                $0.adjustments.setFilmEdgeChoice(choice)
                $0.isEdited = true
            }
        }
        if ids.contains(where: { $0 != selectedAssetID }) { scheduleSelectionThumbnails() }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    // MARK: Source

    /// Whether the frame is still there as it was read. The edge itself stays
    /// usable without it.
    var filmEdgeSourceAvailable: Bool {
        guard let roll = selectedAssetRoll, let source = roll.filmEdgeSource,
              let asset = roll.assets.first(where: { $0.id == source.assetID }) else { return false }
        return !isSourceMissing(asset) && asset.filmEdgeFingerprint == source.fingerprint
    }

    /// Single-frame negatives with the most film
    /// around the picture first, then in the order of the roll.
    var filmEdgeCandidates: [FilmAsset] {
        guard let roll = selectedAssetRoll else { return [] }
        /// In steps, so that frames alike stay in their order.
        func film(_ asset: FilmAsset) -> Int {
            (asset.filmAnalysis?.effectiveAperture).map { Int(((1 - $0.width * $0.height) * 10).rounded()) } ?? 0
        }
        let frames = roll.assets.filter { $0.trashedAt == nil && $0.isConverted && $0.isSlide != true && $0.sourceCrop == nil }
        return frames.enumerated().map { (index: $0.offset, film: film($0.element), asset: $0.element) }
            .sorted { ($1.film, $0.index) < ($0.film, $1.index) }.map(\.asset)
    }

    func removeFilmEdgeSource() {
        guard filmEdgeBlock == nil, let roll = selectedAssetRoll else { return }
        cancelFilmEdgeMeasurement()
        filmEdgeMeasurement = .init()
        setFilmEdgeSource(nil, ofRoll: roll.id)
    }

    /// Photos that show the edge are drawn again; no other photo changes.
    @discardableResult
    internal func setFilmEdgeSource(_ source: FilmEdgeSourceSnapshot?, ofRoll id: UUID) -> Bool {
        guard !isLibraryWriteProtected, let index = rolls.firstIndex(where: { $0.id == id }) else { return false }
        if let source, !source.isValid || !source.isWithinStorageBudget || !rolls[index].assets.contains(where: { $0.id == source.assetID }) { return false }
        guard rolls[index].filmEdgeSource != source else { return true }
        guard registerUndo(.init(.filmEdge)) else { return false }
        rolls[index].filmEdgeSource = source
        for asset in rolls[index].assets where asset.wantsRollEdge { refreshThumbnailIfNeeded(asset.id) }
        saveLibrary()
        return true
    }

    /// A read can also start in the photo menu while the Frame inspector
    /// is closed. Surface the same refusal in the workspace notice.
    private func reportFilmEdgeMeasurement(_ status: FilmEdgeMeasurementStatus) {
        filmEdgeMeasurement = status
        guard status.phase == .refused else { return }
        if let reason = status.reason {
            let key = "filmEdge.reason.\(reason)"
            repeatAnswer(.init(native: L10n.catalogueTitle(key, fallback: reason), key: key))
        } else if let warning = status.warning {
            repeatAnswer(.literal(warning))
        }
    }

    /// Reads the edge of a frame in full resolution, for its own roll.
    func measureFilmEdgeSource(_ id: UUID, format: FilmEdgeFormat = .perforated35) {
        filmEdgeMeasurementTask?.cancel()
        filmEdgeMeasurementTask = nil
        filmEdgeMeasurementID = nil
        func refuse(_ reason: FilmEdgeDetector.SourceFailure) { reportFilmEdgeMeasurement(.init(phase: .refused, reason: reason.rawValue)) }
        if let reason = filmEdgeBlock { return refuse(reason) }
        guard let asset = asset(withID: id), let location = location(of: id),
              let roll = selectedAssetRoll?.id, rolls[location.roll].id == roll else { return refuse(.outsideRoll) }
        let old = rolls[location.roll].filmEdgeSource
        guard asset.isSlide != true else { return refuse(.slide) }
        guard asset.isConverted, asset.trashedAt == nil, asset.sourceCrop == nil else { return refuse(.noCandidate) }
        guard let analysis = asset.filmAnalysis, format == .perforated35 || analysis.hasDetectedAperture
        else { return refuse(.noBelievableAperture) }
        guard !isSourceMissing(asset), let identity = PreviewSourceIdentity(asset) else { return refuse(.offline) }
        // The scan is read as it lies. The frame of a straightened photo was
        // found on the upright scan and stands askew on this one.
        let aperture = analysis.frame(on: nil), frame = analysis.effectiveAperture
        let level = analysis.manualAperture == nil ? analysis.apertureLevel : analysis.manualApertureLevel
        let engine = detailPipeline
        let request = UUID()
        filmEdgeMeasurementID = request
        filmEdgeMeasurement = .init(phase: .measuring)
        filmEdgeMeasurementTask = Task { [weak self] in
            let result: FilmEdgeMeasurementStatus
            do {
                let measured = try await engine.measureFilmEdgeSource(for: asset, aperture: aperture, format: format) { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, filmEdgeMeasurementID == request, value > filmEdgeMeasurement.progress else { return }
                        filmEdgeMeasurement = .init(phase: .measuring, progress: value)
                    }
                }
                guard !Task.isCancelled, let self, filmEdgeMeasurementID == request else { return }
                var edge = measured.snapshot
                if let level, !measured.reliable {
                    let canvas = ScanCanvas(level)
                    edge.corners = [(frame.x, frame.y), (frame.maxX, frame.y), (frame.maxX, frame.maxY), (frame.x, frame.maxY)]
                        .map { canvas.scanPoint(for: NormalizedPoint(x: $0.0, y: $0.1)) }
                }
                // Navigation is allowed. Changing the scan or its aperture
                // during the decode must never overwrite another decision.
                guard !isLibraryWriteProtected else { throw FilmEdgeDetector.SourceFailure.readOnly }
                guard !isBatchRunning else { throw FilmEdgeDetector.SourceFailure.busy }
                guard let owner = self.location(of: id), rolls[owner.roll].id == roll, edge.assetID == id,
                      let current = self.asset(withID: id), current.trashedAt == nil else { throw FilmEdgeDetector.SourceFailure.outsideRoll }
                guard current.isConverted, current.isSlide != true, current.filmEdgeFingerprint == asset.filmEdgeFingerprint,
                      PreviewSourceIdentity(current) == identity, current.filmAnalysis?.frame(on: nil) == aperture,
                      current.filmAnalysis?.effectiveAperture == frame, rolls[owner.roll].filmEdgeSource == old,
                      edge.format == format else { throw FilmEdgeDetector.SourceFailure.sourceChanged }
                guard setFilmEdgeSource(edge, ofRoll: roll) else { throw FilmEdgeDetector.SourceFailure.noBelievableAperture }
                result = .init(phase: .ready, progress: 1)
            } catch let reason as FilmEdgeDetector.SourceFailure {
                result = .init(phase: .refused, reason: reason.rawValue)
            } catch is CancellationError {
                result = .init(phase: .cancelled)
            } catch {
                result = .init(phase: .refused, warning: error.localizedDescription)
            }
            guard !Task.isCancelled, let self, filmEdgeMeasurementID == request else { return }
            reportFilmEdgeMeasurement(result)
            filmEdgeMeasurementID = nil
            filmEdgeMeasurementTask = nil
        }
    }

    func cancelFilmEdgeMeasurement() {
        filmEdgeMeasurementTask?.cancel()
        filmEdgeMeasurementID = nil
        filmEdgeMeasurementTask = nil
        filmEdgeMeasurement = .init(phase: .cancelled)
    }
}
