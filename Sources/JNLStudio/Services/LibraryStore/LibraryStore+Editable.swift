import Foundation
import JNLCore

// MARK: - Which photos may change now

package extension LibraryStore {
    /// The photo in view, for steps that change only that one.
    var photoInView: [UUID] { selectedAssetID.map { [$0] } ?? [] }

    /// The running batch has this photo before it. Versions of a photo share
    /// its framing, so they wait together.
    func isWaiting(_ id: UUID) -> Bool {
        guard isBatchRunning, !batchState.waiting.isEmpty else { return false }
        if batchState.waiting.contains(id) { return true }
        return asset(withID: id).map { copyFamily(of: $0).contains { batchState.waiting.contains($0.id) } } == true
    }

    var isPhotoWaiting: Bool { selectedAssetID.map(isWaiting) == true }

    /// Nothing of the selection can change yet.
    var isSelectionWaiting: Bool {
        guard isBatchRunning else { return false }
        let ids = effectiveSelectionIDs
        return !ids.isEmpty && ids.allSatisfy(isWaiting)
    }

    internal var waitingRefusal: StudioMessage { StudioMessage("studio.photoWaiting", "还在排队，稍后就好") }

    /// The photos of these that may change. Every command that changes
    /// pictures asks here first and tells `registerUndo` which ones it takes.
    /// With `orSay` it explains why none is left.
    func changeable(_ ids: some Sequence<UUID>, orSay: Bool = false) -> [UUID] {
        let all = Array(ids), free = all.filter { !isWaiting($0) }
        if orSay, free.isEmpty, !all.isEmpty { statusNotice = waitingRefusal }
        return free
    }

    /// What a command on several photos adds about those it left alone.
    internal func leftAlone(of ids: some Sequence<UUID>) -> StudioMessage {
        let waiting = ids.count(where: isWaiting)
        return waiting == 0 ? .empty : StudioMessage("studio.leftWaiting", "，%@ 张还在排队，没有改动", waiting)
    }

    internal func refuseWaiting() -> Bool {
        guard isPhotoWaiting else { return false }
        statusNotice = waitingRefusal
        return true
    }

    /// The colours of a roll settle when its last photo is developed.
    internal func exportWaits(for photos: [FilmAsset]) -> Bool {
        guard isBatchRunning else { return false }
        let ids = Set(photos.map(\.id))
        return rolls.contains { roll in
            batchRolls.contains(roll.id) && roll.assets.contains { ids.contains($0.id) }
        }
    }

    internal func canReexportChanged(_ source: StudioCommand.Source) -> Bool {
        let photos = changedSinceExport(source)
        return !photos.isEmpty && !exportWaits(for: photos)
    }
}

// MARK: - Edits while a batch runs

/// What a batch wrote to one photo. Undo restores whole snapshots, so an edit
/// made meanwhile is taken back together with everything the batch did since;
/// that part is written again.
struct BatchChange: Sendable {
    let before: FilmAsset
    let after: FilmAsset

    func apply(to asset: inout FilmAsset) {
        func take<Value: Equatable>(_ path: WritableKeyPath<FilmAsset, Value>) {
            if before[keyPath: path] != after[keyPath: path] { asset[keyPath: path] = after[keyPath: path] }
        }
        take(\.isConverted)
        take(\.isEdited)
        take(\.filmAnalysis)
        take(\.adjustments.negativeConversionMethod)
        take(\.adjustments.densityCalibration)
        take(\.adjustments.neutralWhiteBalance)
    }
}

/// The changes of each batch in the undo history, in order.
struct BatchLog: Sendable {
    /// Where in which batch a snapshot was taken.
    struct Mark: Equatable, Sendable {
        let batch: UUID
        let count: Int
    }

    private(set) var changes: [UUID: [BatchChange]] = [:]
    /// The running batch, or the last one.
    private(set) var current: UUID?

    var mark: Mark? { current.map { Mark(batch: $0, count: changes[$0]?.count ?? 0) } }

    mutating func begin() {
        let id = UUID()
        current = id
        changes[id] = []
    }

    mutating func add(_ change: BatchChange) {
        guard let current else { return }
        changes[current, default: []].append(change)
    }

    /// The rolls as they were at `mark`, with what the batch did after it.
    func replaying(on rolls: [FilmRoll], since mark: Mark?) -> [FilmRoll] {
        guard let mark, let later = changes[mark.batch]?.dropFirst(mark.count), !later.isEmpty else { return rolls }
        var rolls = rolls
        let byPhoto = Dictionary(grouping: later) { $0.after.id }
        for roll in rolls.indices {
            for index in rolls[roll].assets.indices {
                for change in byPhoto[rolls[roll].assets[index].id] ?? [] { change.apply(to: &rolls[roll].assets[index]) }
            }
        }
        return rolls
    }
}

extension LibraryStore {
    /// Runs a part of the batch and remembers what it wrote.
    func recordingBatch(_ ids: some Sequence<UUID>, _ work: () -> Void) {
        var seen = Set<UUID>()
        let before = ids.compactMap(asset(withID:)).flatMap(copyFamily).filter { seen.insert($0.id).inserted }
        work()
        for photo in before {
            if let after = asset(withID: photo.id), after != photo { batchLog.add(BatchChange(before: photo, after: after)) }
        }
    }
}
