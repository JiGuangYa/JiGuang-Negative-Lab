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

    internal var waitingRefusal: StudioMessage { StudioMessage("studio.photoWaiting", "还在排队，稍后就好") }

    /// The one place that decides whether a photo may change how it looks:
    /// nil when it may, or why not. The versions of a photo share its crop,
    /// frame, direction, dust repairs and kind of film, so for `framing` one
    /// locked version holds them all.
    func hold(on id: UUID, framing: Bool = false) -> StudioMessage? {
        if isWaiting(id) { return waitingRefusal }
        guard let asset = asset(withID: id) else { return nil }
        if asset.isLocked == true { return StudioMessage("studio.photoLocked", "已锁定显影，先解锁再改") }
        guard framing, copyFamily(of: asset).contains(where: { $0.isLocked == true }) else { return nil }
        return StudioMessage("studio.versionLocked", "这张照片的另一个版本已锁定，共用的画幅、裁剪和除尘不能改")
    }

    func isHeld(_ id: UUID, framing: Bool = false) -> Bool { hold(on: id, framing: framing) != nil }

    func isPhotoHeld(framing: Bool = false) -> Bool { photoHold(framing: framing) != nil }

    internal func photoHold(framing: Bool = false) -> StudioMessage? {
        selectedAssetID.flatMap { hold(on: $0, framing: framing) }
    }

    /// Nothing of the selection can change.
    func isSelectionHeld(framing: Bool = false) -> Bool { selectionHold(framing: framing) != nil }

    internal func selectionHold(framing: Bool = false) -> StudioMessage? {
        // Asked for every menu: the photo in view settles it almost always.
        guard let first = photoHold(framing: framing) else { return nil }
        return effectiveSelectionIDs.allSatisfy { isHeld($0, framing: framing) } ? first : nil
    }

    /// The photos of these that may change. Every command that changes
    /// pictures asks here first and tells `registerUndo` which ones it takes.
    /// With `orSay` it explains why none is left.
    func changeable(_ ids: some Sequence<UUID>, framing: Bool = false, orSay: Bool = false) -> [UUID] {
        let all = Array(ids), free = all.filter { !isHeld($0, framing: framing) }
        if orSay, free.isEmpty, let first = all.first { statusNotice = hold(on: first, framing: framing) ?? waitingRefusal }
        return free
    }

    /// What a command on several photos adds about those it left alone.
    internal func leftAlone(of ids: some Sequence<UUID>, framing: Bool = false) -> StudioMessage {
        let held = ids.filter { isHeld($0, framing: framing) }, waiting = held.count(where: isWaiting)
        return (waiting == 0 ? .empty : StudioMessage("studio.leftWaiting", "，%@ 张还在排队，没有改动", waiting))
            + leftLocked(held.filter { !isWaiting($0) })
    }

    /// The notice can lead to them.
    internal func leftLocked(_ ids: [UUID]) -> StudioMessage {
        guard !ids.isEmpty else { return .empty }
        skippedLocked = ids
        return StudioMessage("studio.leftLocked", "，跳过 %@ 张锁定的照片", ids.count)
    }

    internal func refuseHeld(framing: Bool = false) -> Bool {
        guard let reason = photoHold(framing: framing) else { return false }
        statusNotice = reason
        return true
    }

    /// Some steps reach every photo of a roll when it is drawn, so they
    /// cannot leave a locked one out.
    internal func refuseLocked(_ photos: some Sequence<FilmAsset>) -> Bool {
        let locked = photos.filter { $0.isLocked == true && $0.trashedAt == nil }.map(\.id)
        guard !locked.isEmpty else { return false }
        skippedLocked = locked
        statusNotice = StudioMessage("studio.rollLocked", "这一步会改变 %@ 张锁定的照片，先解锁再改", locked.count)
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

// MARK: - Locking finished photos

package extension LibraryStore {
    private func lockable(_ ids: some Sequence<UUID>) -> [FilmAsset] {
        ids.compactMap(asset(withID:)).filter { $0.isDeveloped && $0.trashedAt == nil && !isWaiting($0.id) }
    }

    /// Every photo that can be locked is, so the command unlocks.
    func isLocked(_ ids: some Sequence<UUID>) -> Bool {
        let photos = lockable(ids)
        return !photos.isEmpty && photos.allSatisfy { $0.isLocked == true }
    }

    var isSelectionLocked: Bool { selectedSection != .trash && isLocked(effectiveSelectionIDs) }

    var lockRefusal: StudioMessage? {
        if selectedAsset == nil { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        if !lockable(effectiveSelectionIDs).isEmpty { return nil }
        return isPhotoWaiting ? waitingRefusal : StudioMessage("studio.convertFirst", "先为这张底片去色罩")
    }

    func toggleLock() {
        if let lockRefusal { return statusNotice = lockRefusal }
        setLocked(!isSelectionLocked, effectiveSelectionIDs)
    }

    func setLocked(_ locked: Bool, _ ids: some Collection<UUID>) {
        let photos = lockable(ids).filter { ($0.isLocked == true) != locked }.map(\.id)
        guard !photos.isEmpty else { return }
        if locked, let selectedAssetID, photos.contains(selectedAssetID) {
            finishSpatialEditing(silent: true)
            isEditingFilmAperture = false
        }
        guard registerUndo(locked ? "锁定显影" : "解锁显影", changing: photos, picture: false) else { return }
        for id in photos { mutateAsset(id) { $0.isLocked = locked ? true : nil } }
        saveLibrary()
        let undeveloped = locked ? ids.count { asset(withID: $0)?.isDeveloped == false } : 0
        let message = switch (locked, ids.count) {
        case (true, 1): StudioMessage("studio.lockedOne", "已锁定显影，解锁前不会再改动")
        case (true, _): StudioMessage("studio.lockedCount", "已锁定 %@ 张的显影", photos.count)
        case (false, 1): StudioMessage("studio.unlockedOne", "已解锁，可以继续调整")
        case (false, _): StudioMessage("studio.unlockedCount", "已解锁 %@ 张", photos.count)
        }
        statusNotice = message + (undeveloped == 0 ? .empty
            : StudioMessage("studio.lockUndeveloped", "，%@ 张还没有去色罩，没有锁定", undeveloped))
    }

    /// Shows the photos that the last command left out.
    internal func selectSkippedLocked() {
        let ids = Set(skippedLocked), visible = filteredAssets.filter { ids.contains($0.id) }
        guard let first = visible.first(where: { $0.id == selectedAssetID }) ?? visible.first else { return }
        selectAssetWithoutWaiting(first.id)
        selectedAssetIDs = Set(visible.map(\.id))
        if visible.count > 1 { statusNotice = StudioMessage("studio.select", "已选择 %@ 张", visible.count) }
    }

    internal var canSelectSkippedLocked: Bool {
        let ids = Set(skippedLocked)
        return !ids.isEmpty && filteredAssets.contains { ids.contains($0.id) && $0.isLocked == true }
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
        take(\.adjustments.healSpots)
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
