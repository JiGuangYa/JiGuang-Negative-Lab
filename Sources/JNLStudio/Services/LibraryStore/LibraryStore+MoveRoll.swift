import Foundation
import JNLCore

package enum MoveWarningKind: String, Codable, Sendable {
    case flatField, filmBase, orientation
}

/// Photos that will look different once they belong to another roll.
package struct MoveWarning: Codable, Equatable, Identifiable {
    package let kind: MoveWarningKind
    package let count: Int
    package var id: MoveWarningKind { kind }
}

/// Photos on their way to another roll. Nothing changes before `applyMove`.
package struct MoveDraft: Codable, Equatable {
    /// Every photo of the roll from one on, not a selection.
    package let isSplit: Bool
    package let count: Int
    package let first: String
    package let last: String
    /// Virtual copies and frames of the same strip that come along.
    package let companions: Int
    /// The rolls to choose from.
    package let targets: [UUID]
    /// Nil makes a new roll.
    package var rollID: UUID?
    package var name: String
    package var warnings: [MoveWarning] = []
    package var isMoving = false
}

// MARK: - Photos of one import that belong to different films

package extension LibraryStore {
    var canMovePhotos: Bool {
        selectedSection != .trash && !isBatchRunning && !isLibraryWriteProtected && !effectiveSelectionIDs.isEmpty
    }

    /// Whether something of the roll stays when it is split at this photo.
    func canSplitRoll(at id: UUID?) -> Bool {
        guard selectedSection != .trash, !isBatchRunning, !isLibraryWriteProtected,
              let id, let place = location(of: id) else { return false }
        let roll = rolls[place.roll]
        guard let first = firstPhotos[roll.id] ?? firstPhoto(of: roll) else { return false }
        firstPhotos[roll.id] = first
        return first != Self.familyKey(of: roll.assets[place.asset])
    }

    /// The family that opens the roll in the order of the grid.
    private func firstPhoto(of roll: FilmRoll) -> UUID? {
        let photos = roll.assets.filter { $0.trashedAt == nil }
        let first = sortOrder == .filenameAscending ? photos.min(by: filenameSortsBefore) : sorted(photos).first
        return first.map(Self.familyKey)
    }

    /// Virtual copies share their frame, and the frames of a strip share its
    /// scan: such a family stays in one roll.
    private static func familyKey(of asset: FilmAsset) -> UUID {
        (asset.isVirtualFrame ? asset.sourceAssetID : nil) ?? asset.familyID
    }

    func beginMove() {
        guard canMovePhotos else { return }
        beginMove(selectedAssets)
    }

    internal func beginMove(_ chosen: [FilmAsset]) {
        let keys = Set(chosen.map(Self.familyKey))
        beginMove(chosen, all: Set(allAssets.filter { keys.contains(Self.familyKey(of: $0)) }.map(\.id)), isSplit: false)
    }

    /// This photo and everything after it, in the order of the grid. A filter
    /// does not leave photos behind.
    func beginSplit(at id: UUID?) {
        guard canSplitRoll(at: id), let id, let place = location(of: id) else { return }
        let roll = rolls[place.roll]
        let photos = sorted(roll.assets)
        let start = Self.familyKey(of: roll.assets[place.asset])
        var keys = Set<UUID>(), staying = Set<UUID>()
        for photo in photos where photo.trashedAt == nil {
            let key = Self.familyKey(of: photo)
            if key == start || !keys.isEmpty { if !staying.contains(key) { keys.insert(key) } }
            else { staying.insert(key) }
        }
        // What lies in the trash follows its neighbours.
        var passed = false
        for photo in photos {
            let key = Self.familyKey(of: photo)
            if keys.contains(key) { passed = true }
            else if passed, !staying.contains(key) { keys.insert(key) }
        }
        let moving = photos.filter { keys.contains(Self.familyKey(of: $0)) }
        beginMove(moving.filter { $0.trashedAt == nil }, all: Set(moving.map(\.id)), isSplit: true)
    }

    private func beginMove(_ chosen: [FilmAsset], all ids: Set<UUID>, isSplit: Bool) {
        guard let first = chosen.first, let last = chosen.last else { return }
        let sources = rolls.filter { roll in roll.assets.contains { ids.contains($0.id) } }
        // The roll that holds all of them already is no target.
        let targets = activeRolls.map(\.id).filter { sources.count > 1 || $0 != sources.first?.id }
        moveIDs = ids
        var draft = MoveDraft(
            isSplit: isSplit, count: chosen.count, first: first.filename, last: last.filename,
            companions: ids.count - chosen.count, targets: targets, name: newRollName(after: sources.first?.name ?? "")
        )
        if !isSplit, let lastMoveTarget, targets.contains(lastMoveTarget) { draft.rollID = lastMoveTarget }
        moveDraft = draft
        let warnings = moveWarnings()
        moveDraft?.warnings = warnings
    }

    private func newRollName(after name: String) -> String {
        let names = Set(rolls.map(\.name))
        // “Kyoto 2” is followed by “Kyoto 3”.
        let parts = name.split(separator: " ")
        let numbered = parts.count > 1 ? parts.last.flatMap { Int($0) }.flatMap { (2...98).contains($0) ? $0 : nil } : nil
        let stem = numbered == nil ? name : parts.dropLast().joined(separator: " ")
        var number = (numbered ?? 1) + 1
        while names.contains("\(stem) \(number)") { number += 1 }
        return "\(stem) \(number)"
    }

    func updateMove(to rollID: UUID?, name: String? = nil) {
        guard var draft = moveDraft, !draft.isMoving, rollID.map(draft.targets.contains) ?? true else { return }
        draft.rollID = rollID
        if let name { draft.name = String(name.prefix(200)) }
        moveDraft = draft
        let warnings = moveWarnings()
        moveDraft?.warnings = warnings
    }

    func closeMove() {
        guard moveDraft?.isMoving != true else { return }
        moveDraft = nil
        moveIDs = []
    }

    /// The library after the move. The files stay where they are.
    private func moved(_ draft: MoveDraft) -> (rolls: [FilmRoll], target: UUID)? {
        var result = rolls
        let sources = result.indices.filter { index in result[index].assets.contains { moveIDs.contains($0.id) } }
        guard let first = sources.first else { return nil }
        let target: UUID
        if let id = draft.rollID {
            guard activeRoll(id) != nil else { return nil }
            target = id
        } else {
            // What all the photos had in common still holds for them.
            func common<T: Equatable>(_ value: KeyPath<FilmRoll, T>) -> T? {
                let known = result[first][keyPath: value]
                for index in sources where result[index][keyPath: value] != known { return nil }
                return known
            }
            let photos = sources.flatMap { result[$0].assets.filter { moveIDs.contains($0.id) } }
            let folders = Set(photos.map { $0.url.deletingLastPathComponent().standardizedFileURL })
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            // Every sleeve has a number of its own.
            var processing = common(\.processing) ?? nil
            processing?.sleeve = nil
            var roll = FilmRoll(
                name: name.isEmpty ? newRollName(after: result[first].name) : name,
                sourceFolder: folders.count == 1 ? photos.first?.url.deletingLastPathComponent() : common(\.sourceFolder) ?? nil,
                filmStock: common(\.filmStock) ?? "", filmCamera: common(\.filmCamera) ?? nil,
                filmLens: common(\.filmLens) ?? nil, ratedISO: common(\.ratedISO) ?? nil,
                processing: processing?.isEmpty == false ? processing : nil,
                rawOrientationPolicy: common(\.resolvedRAWOrientationPolicy) ?? lastRAWPolicy,
                flatFieldProfile: common(\.flatFieldProfile) ?? nil
            )
            roll.isSlide = common(\.isSlide) ?? nil
            roll.isBlackAndWhite = common(\.isBlackAndWhite) ?? nil
            target = roll.id
            result.insert(roll, at: sources.last! + 1)
        }
        guard let goal = result.firstIndex(where: { $0.id == target }) else { return nil }
        let policy = result[goal].resolvedRAWOrientationPolicy
        var arrivals: [FilmAsset] = []
        for index in result.indices where index != goal {
            let previous = result[index].resolvedRAWOrientationPolicy
            guard result[index].assets.contains(where: { moveIDs.contains($0.id) }) else { continue }
            for var asset in result[index].assets where moveIDs.contains(asset.id) {
                asset.changeRAWOrientation(from: previous, to: policy)
                arrivals.append(asset)
            }
            result[index].assets.removeAll { moveIDs.contains($0.id) }
        }
        guard !arrivals.isEmpty else { return nil }
        result[goal].assets += arrivals
        return (result, target)
    }

    /// The flat field, the film base and the orientation belong to the roll,
    /// so another roll can change the look, also of the photos that stay.
    private func moveWarnings() -> [MoveWarning] {
        guard let draft = moveDraft, let after = moved(draft) else { return [] }
        let previous = Dictionary(rolls.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let owners = Dictionary(rolls.flatMap { roll in roll.assets.map { ($0.id, roll.id) } }, uniquingKeysWith: { first, _ in first })
        let touched = Set(owners.filter { moveIDs.contains($0.key) }.values).union([after.target])
        let before = previous.filter { touched.contains($0.key) }.mapValues(RollBases.init)
        var flatField = 0, filmBase = 0, orientation = 0
        for roll in after.rolls where touched.contains(roll.id) {
            let bases = RollBases(roll)
            for asset in roll.assets where asset.trashedAt == nil {
                guard let owner = owners[asset.id], let old = before[owner] else { continue }
                if owner != roll.id, asset.defaultOrientation(for: old.roll.resolvedRAWOrientationPolicy)
                    != asset.defaultOrientation(for: roll.resolvedRAWOrientationPolicy) { orientation += 1 }
                guard asset.isDeveloped else { continue }
                if old.revision != bases.revision { flatField += 1 }
                else if asset.isSlide != true, old.rendered(for: asset) != bases.rendered(for: asset) { filmBase += 1 }
            }
        }
        return [(MoveWarningKind.flatField, flatField), (.filmBase, filmBase), (.orientation, orientation)]
            .compactMap { $1 > 0 ? MoveWarning(kind: $0, count: $1) : nil }
    }

    /// The photos that look different with the flat field or the direction of
    /// their new roll.
    private func turned(by move: (rolls: [FilmRoll], target: UUID)) -> [FilmAsset] {
        guard let goal = move.rolls.first(where: { $0.id == move.target }) else { return [] }
        return rolls.filter { $0.id != goal.id }.flatMap { roll in
            let changesField = roll.flatFieldProfile?.effectiveRenderRevision != goal.flatFieldProfile?.effectiveRenderRevision
            return roll.assets.filter { asset in
                moveIDs.contains(asset.id) && (changesField || asset.defaultOrientation(for: roll.resolvedRAWOrientationPolicy)
                    != asset.defaultOrientation(for: goal.resolvedRAWOrientationPolicy))
            }
        }
    }

    /// One undoable step. Returns once the grid shows the result.
    func applyMove() async {
        guard let draft = moveDraft, !draft.isMoving, canChangeRolls("移动照片") else { return }
        if let id = draft.rollID, let target = rolls.first(where: { $0.id == id }),
           let profile = target.flatFieldProfile, profile.isEnabled {
            moveDraft?.isMoving = true
            let arriving = allAssets.filter { !$0.isRetouched && moveIDs.contains($0.id) && location(of: $0.id).map { rolls[$0.roll].id } != id }
            do {
                try await pipeline.validateFlatFieldProfile(profile, for: Set(arriving.map(FlatFieldSource.init)), materializationDimension: 96)
            } catch {
                moveDraft?.isMoving = false
                alert = .failure(error)
                return
            }
            moveDraft?.isMoving = false
            guard rolls.first(where: { $0.id == id })?.flatFieldProfile == profile, canChangeRolls("移动照片") else {
                alert = StudioMessage("studio.moveChanged", "核对期间胶卷已更改，请重试。")
                return
            }
        }
        guard let result = moved(draft), libraryWriter.canWrite() else { return }
        guard !refuseLocked(turned(by: result)) else {
            alert = statusNotice
            return
        }
        let next = neighbour(ofRemoved: moveIDs)
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        let name = result.rolls.first { $0.id == result.target }?.name ?? ""
        guard registerUndo(draft.isSplit
            ? .init("studio.splitRoll", fallback: "拆分胶卷", subject: name)
            : .init("studio.moveToRoll", fallback: "移到另一卷", subject: name)) else { return }
        rolls = result.rolls
        lastMoveTarget = result.target
        moveDraft = nil
        moveIDs = []
        saveLibrary()
        var notice = StudioMessage("studio.moved", "已将 %@ 张移到“%@”", draft.count, name)
        if draft.companions > 0 { notice += StudioMessage("studio.movedAlong", "，一起移动相关照片 %@ 张", draft.companions) }
        let visible = filteredAssets
        if visible.isEmpty {
            // The roll in view gave away its last photo: follow them.
            clearLibraryFilter()
            await selectRoll(result.target)
            answer(notice)
        } else if let selectedAssetID, visible.contains(where: { $0.id == selectedAssetID }) {
            selectedAssetIDs.formIntersection(visible.map(\.id))
            answer(notice)
            invalidatePreviewRendering()
            await loadThumbnails()
            await renderSelectedPreview()
            repeatAnswer(notice)
        } else {
            refreshCollectionSelection(completionMessage: notice, selecting: next)
        }
    }

    private func canChangeRolls(_ action: String) -> Bool {
        !refuseDuringBatch(action) && !isLibraryWriteProtected
    }
}

/// The film base references of a roll that is not part of the library yet.
private final class RollBases {
    let roll: FilmRoll
    let revision: UUID?
    private struct Key: Hashable {
        var kind: FilmKind?
        var session: DensityScanSession?
        var rawDecodeRevision: RawDecodeRevision
    }
    private var references: [Key: RollDensityReference?] = [:]

    init(_ roll: FilmRoll) {
        self.roll = roll
        revision = roll.flatFieldProfile?.effectiveRenderRevision
    }

    @MainActor
    func rendered(for asset: FilmAsset) -> RollDensityReference? {
        let session = asset.filmAnalysis?.densityStatistics?.scanSession
        let rawDecodeRevision = asset.filmAnalysis?.effectiveRawDecodeRevision ?? .extendedHighlights
        let key = Key(kind: asset.rollBaseKind, session: session, rawDecodeRevision: rawDecodeRevision)
        let reference = references[key] ?? LibraryStore.makeRollDensityReference(
            in: roll, revision: revision, session: session, rawDecodeRevision: rawDecodeRevision, kind: asset.rollBaseKind
        )
        references[key] = .some(reference)
        return LibraryStore.renderedReference(reference, for: asset)
    }
}
