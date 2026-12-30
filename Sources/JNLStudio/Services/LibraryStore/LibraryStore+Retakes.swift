import Foundation
import JNLCore

package struct RetakeShot: Codable, Identifiable, Sendable {
    package let id: UUID
    package let focus: Int
}

package struct RetakeGroup: Codable, Identifiable, Sendable {
    package let id: UUID
    /// Sharpest first. This is a suggestion, never a selection.
    package let shots: [RetakeShot]
}

package struct RetakeSession: Codable, Sendable {
    package let rollID: UUID
    package let name: String
    package var progress: ImportProgress?
    package var skipped = 0
    package var groups: [RetakeGroup] = []
    package var reviewed = 0
    package var canEdit: Bool
}

/// Work on the cooperative pool, keeping only one scan and compact samples.
/// Every member must match every other: similar neighbours cannot form a
/// chain. The focus estimates use the overlap with the group's first scan.
private actor RetakeIndex {
    private struct Candidate {
        let id: UUID
        let sample: RetakeFinder.Sample
        var focus = 0.0
    }
    private var clusters = [[Candidate]]()

    func add(_ scan: ScanMap, id: UUID, frame: NormalizedRect?) -> Bool {
        guard let sample = RetakeFinder.Sample(scan, frame: frame ?? .wholeFrame) else { return false }
        var candidate = Candidate(id: id, sample: sample)
        for i in clusters.indices {
            guard !Task.isCancelled else { return false }
            guard let match = RetakeFinder.match(clusters[i][0].sample, sample),
                  clusters[i].dropFirst().allSatisfy({ !Task.isCancelled && RetakeFinder.match($0.sample, sample) != nil }) else { continue }
            clusters[i][0].focus = match.first
            candidate.focus = match.second
            clusters[i].append(candidate)
            return true
        }
        clusters.append([candidate])
        return true
    }

    func groups() -> [RetakeGroup] {
        clusters.filter { $0.count > 1 }.map { cluster in
            let shots = cluster.sorted { $0.focus > $1.focus }.map { RetakeShot(id: $0.id, focus: Int($0.focus.rounded())) }
            return RetakeGroup(id: cluster[0].id, shots: shots)
        }
    }
}

private extension FilmAsset {
    var retakeOriginal: Bool {
        trashedAt == nil && !isVirtualCopy && !isVirtualFrame && sourceAssetID == nil && isSlide != true
    }
}

package extension LibraryStore {
    func canFindRetakes(_ id: UUID?) -> Bool {
        guard let roll = activeRoll(id ?? rollInView?.id), id != nil || selectedSection != .trash else { return false }
        return roll.assets.lazy.filter { $0.retakeOriginal }.prefix(2).count >= 2
    }

    @discardableResult
    func findRetakes(_ id: UUID? = nil) -> Task<Void, Never>? {
        guard canFindRetakes(id), let roll = activeRoll(id ?? rollInView?.id) else { return nil }
        closeRetakes()
        let photos = roll.assets.filter { $0.retakeOriginal }
        retakeSources = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.url) })
        retakes = RetakeSession(rollID: roll.id, name: roll.name, progress: .init(total: photos.count),
                                 canEdit: !isLibraryWriteProtected)
        let task = Task { [weak self] in
            guard let self else { return }
            let index = RetakeIndex()
            for (i, photo) in photos.enumerated() {
                guard !Task.isCancelled else { return }
                retakes?.progress = .init(completed: i, total: photos.count, filename: photo.filename)
                guard !isSourceMissing(photo),
                      let scan = try? await exportPipeline.scanMap(
                          for: photo, flatFieldProfile: roll.flatFieldProfile, longEdge: ScanMap.longEdge
                      ) else {
                    if !Task.isCancelled { retakes?.skipped += 1 }
                    continue
                }
                guard !Task.isCancelled else { return }
                var analysis = photo.filmAnalysis
                if analysis == nil {
                    analysis = try? await exportPipeline.densityAnalysis(
                        for: photo, flatFieldProfile: roll.flatFieldProfile, maxDimension: 240)
                }
                let area = ScanFraming(photo.adjustments, analysis: analysis,
                                       aspect: Double(scan.width) / Double(scan.height)).levelArea
                guard !Task.isCancelled else { return }
                let added = await index.add(scan, id: photo.id, frame: area)
                if !added && !Task.isCancelled { retakes?.skipped += 1 }
            }
            let groups = await index.groups()
            guard !Task.isCancelled else { return }
            retakes?.groups = groups
            retakes?.progress = nil
            retakeTask = nil
        }
        retakeTask = task
        return task
    }

    func closeRetakes() {
        retakeTask?.cancel()
        retakeTask = nil
        retakes = nil
        surveyedRetakes = nil
        retakeSources.removeAll()
    }

    func dismissRetakeGroup(_ id: UUID) {
        guard retakes?.groups.contains(where: { $0.id == id }) == true else { return }
        retakes?.groups.removeAll { $0.id == id }
        retakes?.reviewed += 1
    }

    private func retakePhotos(_ groupID: UUID) -> [FilmAsset]? {
        guard let session = retakes, let roll = activeRoll(session.rollID),
              let group = session.groups.first(where: { $0.id == groupID }) else { return nil }
        let ids = Set(group.shots.map(\.id))
        let photos = roll.assets.filter { ids.contains($0.id) && $0.retakeOriginal && retakeSources[$0.id] == $0.url }
        guard photos.count == ids.count else { return nil }
        return photos
    }

    func surveyRetakes(_ id: UUID) {
        guard let photos = retakePhotos(id), (2...9).contains(photos.count), let first = photos.first else { return }
        selectedRollID = retakes?.rollID
        selectedSection = .roll
        let ids = Set(photos.map(\.id))
        if !ids.isSubset(of: Set(filteredAssets.map(\.id))) {
            searchText = ""
            libraryFilter = libraryFilter.revealing(photos)
        }
        selectAssetWithoutWaiting(first.id)
        selectedAssetIDs = ids
        guard canSurvey else { return }
        surveyedRetakes = retakes
        retakes = nil
        openLightbox(survey: true)
    }

    internal func resumeRetakes() {
        guard let session = surveyedRetakes else { return }
        surveyedRetakes = nil
        guard activeRoll(session.rollID) != nil else { closeRetakes(); return }
        retakes = session
        for group in session.groups where retakePhotos(group.id) == nil { dismissRetakeGroup(group.id) }
    }

    /// Only a choice in this group can move photos. A new selection,
    /// relink, undo, or change of roll must never redirect the action.
    func keepRetake(group id: UUID, keep: UUID, adjustmentsFrom sourceID: UUID? = nil) {
        guard retakes?.canEdit == true, !isLibraryWriteProtected,
              let photos = retakePhotos(id), photos.contains(where: { $0.id == keep }) else { return }
        let source = photos.first { $0.id == sourceID && $0.id != keep }
        guard sourceID == nil || source != nil else { return }
        let title = L10n.catalogueTitle("retake.trash", fallback: "其余移到回收站")
        // A locked photo is finished: it keeps its look and its place.
        if source != nil, let reason = hold(on: keep) { return statusNotice = reason }
        let others = photos.map(\.id).filter { $0 != keep }
        let trashed = changeable(others, orSay: true), left = leftAlone(of: others)
        guard !trashed.isEmpty, registerUndo(.init("retake.trash", fallback: title), changing: trashed + (source == nil ? [] : [keep])) else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        finishSpatialEditing(silent: true)
        if let source {
            mutateAsset(keep) { photo in
                var values = source.adjustments
                values.pausedSections = nil
                photo.takeLook(photo.adjustments.pasting(values, groups: .standard))
                photo.filmAnalysis?.densityStatistics = nil
                if source.isConverted { photo.markDeveloped() }
                photo.isEdited = true
            }
        }
        let now = Date.now
        for photo in trashed {
            mutateAsset(photo) { $0.trashedAt = now }
            thumbnails.removeValue(forKey: photo)
        }
        dismissRetakeGroup(id)
        saveLibrary()
        refreshCollectionSelection(completionMessage: StudioMessage("studio.trashed", "已将 %@ 张移到回收站", trashed.count) + left,
                                   selecting: keep)
        syncActiveDevelopmentPreset()
    }
}
