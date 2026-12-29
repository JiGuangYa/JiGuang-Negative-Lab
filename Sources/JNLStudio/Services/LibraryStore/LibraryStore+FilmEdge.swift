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

    /// For all selected photos while they are developed together. Locked photos keep theirs.
    func setFilmEdgeChoice(_ choice: FilmEdgeChoice) {
        guard selectedSection != .trash, let selectedAssetID else { return }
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

    /// Frames that may show whole sprocket holes: those with the most film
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
        guard let roll = selectedAssetRoll else { return }
        filmEdgeMeasurement = .init()
        setFilmEdgeSource(nil, ofRoll: roll.id)
    }

    /// Photos that show the edge are drawn again; no other photo changes.
    @discardableResult
    internal func setFilmEdgeSource(_ source: FilmEdgeSourceSnapshot?, ofRoll id: UUID) -> Bool {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { return false }
        if let source, !source.isValid || !source.isWithinStorageBudget || !rolls[index].assets.contains(where: { $0.id == source.assetID }) { return false }
        guard rolls[index].filmEdgeSource != source else { return true }
        guard registerUndo(.init(.filmEdge)) else { return false }
        rolls[index].filmEdgeSource = source
        for asset in rolls[index].assets where asset.wantsRollEdge { refreshThumbnailIfNeeded(asset.id) }
        saveLibrary()
        return true
    }

    /// Reads the edge of a frame in full resolution, for its own roll.
    func measureFilmEdgeSource(_ id: UUID) {
        filmEdgeMeasurementTask?.cancel()
        guard let asset = asset(withID: id), let location = location(of: id) else { return }
        let roll = rolls[location.roll].id
        func refuse(_ reason: FilmEdgeDetector.SourceFailure) { filmEdgeMeasurement = .init(phase: .refused, reason: reason.rawValue) }
        guard asset.isSlide != true else { return refuse(.slide) }
        guard let analysis = asset.filmAnalysis else { return refuse(.noBelievableAperture) }
        // The scan is read as it lies. The frame of a straightened photo was
        // found on the upright scan and stands askew on this one.
        let aperture = analysis.frame(on: nil), frame = analysis.effectiveAperture
        let level = analysis.manualAperture == nil ? analysis.apertureLevel : analysis.manualApertureLevel
        let engine = detailPipeline
        filmEdgeMeasurement = .init(phase: .measuring)
        filmEdgeMeasurementTask = Task { [weak self] in
            let result: FilmEdgeMeasurementStatus
            do {
                let measured = try await engine.measureFilmEdgeSource(for: asset, aperture: aperture, minimumLongEdge: 3_000)
                guard !Task.isCancelled, let self else { return }
                var edge = measured.snapshot
                if let level, !measured.reliable {
                    let canvas = ScanCanvas(level)
                    edge.corners = [(frame.x, frame.y), (frame.maxX, frame.y), (frame.maxX, frame.maxY), (frame.x, frame.maxY)]
                        .map { canvas.scanPoint(for: NormalizedPoint(x: $0.0, y: $0.1)) }
                }
                // The scan may have been turned into another photo meanwhile.
                guard self.asset(withID: id)?.url == asset.url, setFilmEdgeSource(edge, ofRoll: roll) else {
                    throw FilmEdgeDetector.SourceFailure.outsideRoll
                }
                result = .init(phase: .ready, progress: 1)
            } catch let reason as FilmEdgeDetector.SourceFailure {
                result = .init(phase: .refused, reason: reason.rawValue)
            } catch {
                if error is CancellationError { return }
                result = .init(phase: .refused, warning: error.localizedDescription)
            }
            guard !Task.isCancelled, let self else { return }
            filmEdgeMeasurement = result
            filmEdgeMeasurementTask = nil
        }
    }

    func cancelFilmEdgeMeasurement() {
        filmEdgeMeasurementTask?.cancel()
        filmEdgeMeasurementTask = nil
        filmEdgeMeasurement = .init(phase: .cancelled)
    }
}
