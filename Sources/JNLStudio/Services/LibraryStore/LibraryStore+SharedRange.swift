import Foundation
import JNLCore

/// What a frame has to do with the range its roll shares.
package enum SharedRangeRole: String, Codable, Sendable {
    /// `alone` was taken out by hand, `different` was scanned in another way.
    case shared, alone, different
}

/// What the panel says about the range of its roll.
package struct SharedRangeSummary: Equatable, Sendable {
    package let isOn: Bool
    package let shared: Int
    package let alone: Int
}

/// The film base and density range of a whole roll. See `SharedDensityRange`.
package extension LibraryStore {
    private func sharingRoll(_ id: UUID?) -> FilmRoll? { id.map { activeRoll($0) } ?? rollInView }

    /// Numbers of another flat field no longer hold.
    func sharesRange(_ roll: FilmRoll) -> Bool {
        roll.sharedRange != nil && roll.sharedRange?.flatFieldRevision == roll.flatFieldProfile?.effectiveRenderRevision
    }

    func sharesRange(ofRoll id: UUID?) -> Bool { sharingRoll(id).map(sharesRange) == true }

    func sharedRangeRefusal(ofRoll id: UUID?) -> StudioMessage? {
        guard let roll = sharingRoll(id), id != nil || selectedSection != .trash else { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if isBatchRunning { return StudioMessage("studio.waitForBatch", "批量去色罩完成后再试") }
        if sharesRange(roll) { return nil }
        var families = Set<UUID>()
        for frame in measuredFrames(of: roll).joined() where frame.analysis.densityStatistics?.filmBaseSource == .filmBorder {
            families.insert(frame.asset.familyID)
        }
        return families.count >= SharedDensityRange.minimumFrames ? nil : needsBorders
    }

    private var needsBorders: StudioMessage {
        StudioMessage("studio.sharedRangeFew", "本卷至少要有 3 张已去色罩、看得见片边、翻拍条件相同的画格")
    }

    /// Every developed negative once, as its scan is.
    internal func rangeScans(of roll: FilmRoll) -> [RollScan] {
        var seen = Set<UUID>()
        return measuredFrames(of: roll).joined().filter { seen.insert($0.asset.familyID).inserted }.enumerated().map { index, frame in
            RollScan(id: frame.asset.id, number: index + 1, statistics: frame.analysis.densityStatistics,
                     isBlackAndWhite: frame.asset.isBlackAndWhite == true)
        }
    }

    func toggleSharedRange(ofRoll id: UUID? = nil) {
        guard let roll = sharingRoll(id) else { return }
        if let refusal = sharedRangeRefusal(ofRoll: id) { return statusNotice = refusal }
        if sharesRange(roll) { return setSharedRange(nil, of: roll) }
        guard var range = SharedDensityRange(rangeScans(of: roll), flatFieldRevision: roll.flatFieldProfile?.effectiveRenderRevision) else {
            return answer(needsBorders)
        }
        range.leftOut = roll.sharedRange?.leftOut
        setSharedRange(range, of: roll)
    }

    private func setSharedRange(_ range: SharedDensityRange?, of roll: FilmRoll) {
        guard let index = rolls.firstIndex(where: { $0.id == roll.id }) else { return }
        var after = roll
        after.sharedRange = range
        let all = rollAnchors(of: after, resets: true), changes = all.filter { !isHeld($0.key) }
        finishSpatialEditing(silent: true)
        guard registerUndo(range == nil ? "恢复各自计算片基与密度范围" : "整卷共用片基与密度范围", changing: Array(changes.keys)) else { return }
        rolls[index].sharedRange = range
        takeAnchors(changes)
        finishAnchors(changes)
        let left = leftLocked(all.keys.filter { changes[$0] == nil })
        let summary = sharedRangeSummary(of: rolls[index])
        answer((range == nil ? StudioMessage("studio.sharedRangeOff", "每张重新各自计算片基与密度范围")
            : summary.alone == 0 ? StudioMessage("studio.sharedRangeOn", "%@ 张共用片基与密度范围", summary.shared)
            : StudioMessage("studio.sharedRangeSome", "%@ 张共用片基与密度范围，%@ 张单独计算", summary.shared, summary.alone)) + left)
    }

    /// New anchors, and what developing chose on the old ones once more.
    internal func takeAnchors(_ changes: [UUID: RollAnchors]) {
        let automatic = Set(changes.keys.filter { asset(withID: $0).map(Self.balancesItself) == true })
        apply(changes)
        balanceAgain(automatic)
    }

    /// Whether developing chose its balance or headroom, or left headroom to
    /// the shared range.
    internal static func balancesItself(_ asset: FilmAsset) -> Bool {
        let adjustments = asset.adjustments
        return adjustments.neutralWhiteBalance?.isAutomatic == true || adjustments.densityCalibration?.isHeadroomAutomatic == true
            || adjustments.densityCalibration?.filmBase?.isRollWhite == true
    }

    internal func finishAnchors(_ changes: [UUID: RollAnchors]) {
        isShowingOriginal = false
        saveLibrary()
        if let selectedAssetID, changes.keys.contains(selectedAssetID) { schedulePreviewRender() }
        refreshCachedThumbnails()
        setNeedsConsistency()
    }

    func sharedRangeSummary(of roll: FilmRoll) -> SharedRangeSummary {
        let frames = roll.assets.filter { $0.trashedAt == nil && $0.isConverted && $0.isSlide != true }
        let shared = frames.count { $0.adjustments.densityCalibration?.filmBase?.isRollWhite == true }
        return SharedRangeSummary(isOn: sharesRange(roll), shared: shared, alone: frames.count - shared)
    }

    // MARK: One frame

    /// nil where the roll shares nothing, and for frames with a sample or a
    /// chart of their own.
    func sharedRangeRole(of asset: FilmAsset) -> SharedRangeRole? {
        guard asset.isConverted, asset.isSlide != true, let calibrationRoll = roll(containing: asset.id) else { return nil }
        let calibration = asset.adjustments.densityCalibration
        if calibration?.filmBase?.isRollWhite == true { return .shared }
        guard sharesRange(calibrationRoll), calibration?.withoutRollWhite.hasAnyManualReference != true,
              calibration?.hasColorChartCalibration != true, asset.adjustments.resolvedNegativeConversionMethod == .densityV1 else { return nil }
        if calibrationRoll.sharedRange?.leftOut?.contains(asset.id) == true { return .alone }
        return asset.filmAnalysis?.densityStatistics == nil ? nil : .different
    }

    private func roll(containing id: UUID) -> FilmRoll? { location(of: id).map { rolls[$0.roll] } }

    private func ownRangePhotos(leaving: Bool) -> [FilmAsset] {
        selectedSection == .trash ? [] : selectedAssets.filter { sharedRangeRole(of: $0) == (leaving ? .shared : .alone) }
    }

    /// Whether the command takes the selected photos out or back in.
    var leavesSharedRange: Bool { !ownRangePhotos(leaving: true).isEmpty }

    internal var ownRangeRefusal: StudioMessage? {
        if selectedAsset == nil { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if let hold = selectionHold() { return hold }
        let photos = ownRangePhotos(leaving: leavesSharedRange)
        guard photos.isEmpty else { return nil }
        return StudioMessage("studio.sharedRangeNone", "这张照片没有共用整卷的片基与密度范围")
    }

    /// Takes the selected photos out of the shared range, or back in.
    func toggleOwnRange() {
        if let ownRangeRefusal { return statusNotice = ownRangeRefusal }
        let leaves = leavesSharedRange
        let all = ownRangePhotos(leaving: leaves).map(\.id), ids = Set(changeable(all, orSay: true))
        guard !ids.isEmpty else { return }
        finishSpatialEditing(silent: true)
        var after = rolls, changes: [UUID: RollAnchors] = [:]
        for index in after.indices where after[index].assets.contains(where: { ids.contains($0.id) }) {
            if var range = after[index].sharedRange {
                var leftOut = Set(range.leftOut ?? []).intersection(after[index].assets.map(\.id))
                if leaves { leftOut.formUnion(ids.intersection(after[index].assets.map(\.id))) } else { leftOut.subtract(ids) }
                range.leftOut = leftOut.isEmpty ? nil : after[index].assets.map(\.id).filter(leftOut.contains)
                after[index].sharedRange = range
            }
            changes.merge(rollAnchors(of: after[index], for: ids, resets: true)) { $1 }
        }
        guard registerUndo(leaves ? "单独计算片基与密度范围" : "与整卷共用片基与密度范围", changing: Array(ids)) else { return }
        for index in rolls.indices where rolls[index].sharedRange != after[index].sharedRange { rolls[index].sharedRange = after[index].sharedRange }
        takeAnchors(changes)
        finishAnchors(changes)
        answer((leaves ? StudioMessage("studio.sharedRangeLeft", "%@ 张单独计算片基与密度范围", ids.count)
            : StudioMessage("studio.sharedRangeJoined", "%@ 张与整卷共用片基与密度范围", ids.count)) + leftAlone(of: all))
    }
}
