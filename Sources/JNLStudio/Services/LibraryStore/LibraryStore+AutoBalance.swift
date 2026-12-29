import Foundation
import JNLCore

/// What developing chooses for each photo besides the film base and white: a
/// white balance against the cast of the roll and headroom for scenes without
/// dark tones. Both are ordinary settings afterwards.
package enum AutomaticBalance {
    package static let colourKey = "JNLAutomaticWhiteBalance", toneKey = "JNLAutomaticHeadroom"
}

package extension LibraryStore {
    var balancesColour: Bool {
        get { platform.defaults.object(forKey: AutomaticBalance.colourKey) as? Bool ?? true }
        set { platform.defaults.set(newValue, forKey: AutomaticBalance.colourKey) }
    }

    var keepsQuietScenes: Bool {
        get { platform.defaults.object(forKey: AutomaticBalance.toneKey) as? Bool ?? true }
        set { platform.defaults.set(newValue, forKey: AutomaticBalance.toneKey) }
    }

    /// Part of the step that developed the photos. What was sampled or set by
    /// hand stays, and so do photos whose colour a chart already settles.
    @discardableResult
    internal func balanceAutomatically(_ ids: Set<UUID>) -> Int {
        guard balancesColour || keepsQuietScenes else { return 0 }
        let changes = balances(for: ids, colour: balancesColour, tone: keepsQuietScenes)
        apply(changes)
        return changes.count
    }

    /// The base or white of these photos changed. What was chosen by itself
    /// is chosen again, the rest stays.
    internal func balanceAgain(_ ids: Set<UUID>) {
        let coloured = ids.filter { asset(withID: $0)?.adjustments.neutralWhiteBalance?.isAutomatic == true }
        apply(balances(for: ids, colour: false, tone: keepsQuietScenes))
        apply(balances(for: coloured, colour: true, tone: false))
    }

    /// The same for a roll as it would be, for a look before anything changes.
    internal func balancedAgain(_ roll: FilmRoll, _ ids: Set<UUID>) -> FilmRoll {
        var roll = roll
        let coloured = Set(roll.assets.filter { ids.contains($0.id) && $0.adjustments.neutralWhiteBalance?.isAutomatic == true }.map(\.id))
        for (ids, colour) in [(ids, false), (coloured, true)] {
            let changes = balances(for: ids, colour: colour, tone: !colour && keepsQuietScenes, in: [roll])
            for index in roll.assets.indices { if let change = changes[roll.assets[index].id] { Self.take(change, &roll.assets[index]) } }
        }
        return roll
    }

    private typealias Balance = (balance: NeutralWhiteBalance?, headroom: Double?)

    private func balances(for ids: Set<UUID>, colour: Bool, tone: Bool, replacing: Bool = false, in source: [FilmRoll]? = nil) -> [UUID: Balance] {
        Self.balances(for: ids, colour: colour, tone: tone, replacing: replacing, in: source ?? rolls,
                      reference: rollDensityReference(for:))
    }

    private static func balances(
        for ids: Set<UUID>, colour: Bool, tone: Bool, replacing: Bool = false, in rolls: [FilmRoll],
        reference: (FilmAsset) -> RollDensityReference?
    ) -> [UUID: Balance] {
        var changes: [UUID: Balance] = [:]
        for roll in rolls where roll.assets.contains(where: { ids.contains($0.id) }) {
            for frames in measuredFrames(in: roll) {
                var seen = Set<UUID>(), leans: [RollCast.Lean] = []
                let measured = frames.map { asset, analysis in
                    var calibration = asset.adjustments.densityCalibration
                    calibration?.setHeadroom(nil)
                    let profile = densityProfile(analysis, calibration, reference(asset))
                    let lean = analysis.densityStatistics.flatMap { RollCast.Lean($0, profile) }
                    // Virtual copies show the same negative and count once.
                    if let lean, seen.insert(asset.familyID).inserted { leans.append(lean) }
                    return (asset: asset, analysis: analysis, profile: profile, lean: lean)
                }
                // Black-and-white film has no cast to correct.
                let colour = colour && frames.first?.asset.isBlackAndWhite != true
                let cast = RollCast(leans)
                for frame in measured where ids.contains(frame.asset.id) {
                    let adjustments = frame.asset.adjustments
                    guard adjustments.densityCalibration?.hasColorChartCalibration != true,
                          let statistics = frame.analysis.densityStatistics else { continue }
                    var headroom = adjustments.densityCalibration?.whiteHeadroom
                    if adjustments.densityCalibration?.filmBase?.isRollWhite == true {
                        // The shared range already leaves room for quiet scenes.
                        if adjustments.densityCalibration?.isHeadroomAutomatic == true { headroom = nil }
                    } else if tone, headroom == nil || adjustments.densityCalibration?.isHeadroomAutomatic == true {
                        headroom = SceneHeadroom.value(statistics, frame.profile)
                    }
                    var balance = adjustments.neutralWhiteBalance
                    if colour, replacing || balance == nil || balance?.isAutomatic == true {
                        let automatic = frame.lean.flatMap { lean in
                            cast?.whiteBalance(for: lean, headroom: headroom ?? 1, grade: adjustments.gamma,
                                               flatFieldRevision: frame.analysis.sourceFlatFieldRevision)
                        }
                        // A grey picked by hand is only given up for something.
                        if automatic != nil || balance?.isAutomatic == true { balance = automatic }
                    }
                    if balance != adjustments.neutralWhiteBalance || headroom != adjustments.densityCalibration?.whiteHeadroom {
                        changes[frame.asset.id] = (balance, headroom)
                    }
                }
            }
        }
        return changes
    }

    /// The same last two passes as a fresh batch with the default switches,
    /// without starting a store, a writer or an undo history.
    internal static func finishDevelopment(
        _ roll: inout FilmRoll, reference: (FilmAsset) -> RollDensityReference?
    ) {
        let anchors = rollAnchors(of: roll, reference: reference)
        for index in roll.assets.indices {
            if let change = anchors[roll.assets[index].id] { take(change, &roll.assets[index]) }
        }
        let changes = balances(for: Set(roll.assets.map(\.id)), colour: true, tone: true, in: [roll], reference: reference)
        for index in roll.assets.indices {
            if let change = changes[roll.assets[index].id] { take(change, &roll.assets[index]) }
        }
    }

    private func apply(_ changes: [UUID: Balance]) {
        for (id, change) in changes where !isHeld(id) {
            mutateAsset(id) { Self.take(change, &$0) }
        }
    }

    private static func take(_ change: Balance, _ asset: inout FilmAsset) {
        asset.adjustments.neutralWhiteBalance = change.balance
        if change.headroom != asset.adjustments.densityCalibration?.whiteHeadroom {
            var calibration = asset.adjustments.densityCalibration ?? DensityCalibration()
            calibration.setHeadroom(change.headroom, isAutomatic: true)
            asset.adjustments.densityCalibration = calibration.isEmpty ? nil : calibration
        }
        asset.isEdited = true
    }

    /// A negative developed by its density whose colour no chart settles.
    func isBalanceable(_ asset: FilmAsset) -> Bool {
        asset.isConverted && asset.isSlide != true && asset.trashedAt == nil
            && asset.adjustments.resolvedNegativeConversionMethod == .densityV1
            && asset.adjustments.densityCalibration?.hasColorChartCalibration != true
    }

    var balanceablePhotos: [FilmAsset] {
        selectedAssets.filter { isBalanceable($0) && !isHeld($0.id) }
    }

    internal var balanceRefusal: StudioMessage? {
        if selectedAsset == nil { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if let hold = selectionHold() { return hold }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        guard balanceablePhotos.isEmpty else { return nil }
        if selectedAsset?.isSlide == true { return StudioMessage("studio.notForSlides", "反转片不去色罩，这一步只用于负片") }
        if selectedAsset?.isConverted == false { return StudioMessage("studio.convertFirst", "先为这张底片去色罩") }
        return StudioMessage("studio.balanceUnavailable", "用旧版方法显影或已按色卡校准的照片不适用")
    }

    /// Why the colour of the selection cannot be balanced.
    internal var colourRefusal: StudioMessage? {
        balanceRefusal ?? (balanceablePhotos.contains { $0.isBlackAndWhite != true } ? nil
            : StudioMessage("studio.balanceBlackAndWhite", "黑白负片没有偏色要校正"))
    }

    /// What a command on colours adds about the photos that have none.
    internal func skippedBlackAndWhite(of photos: [FilmAsset]) -> StudioMessage {
        let count = photos.count { $0.filmKind == .blackAndWhite }
        return count == 0 ? .empty : StudioMessage("studio.skippedBlackAndWhite", "，跳过 %@ 张黑白负片", count)
    }

    /// Asked for by hand, so it also replaces a grey sampled earlier.
    func balanceSelection() {
        let all = balanceablePhotos, photos = all.filter { $0.isBlackAndWhite != true }
        guard !photos.isEmpty else { return }
        // Analyses before 0.32 lack the tones this compares.
        guard photos.contains(where: { $0.filmAnalysis?.densityStatistics?.middleLinear != nil }) else {
            return answer(StudioMessage("studio.balanceMeasure", "这些照片由旧版本分析，先选中整卷重新分析画幅与片基"))
        }
        let ids = Set(photos.map(\.id))
        let left = leftAlone(of: effectiveSelectionIDs)
        let changes = balances(for: ids, colour: true, tone: false, replacing: true)
        guard !changes.isEmpty else {
            let isSet = photos.contains { $0.adjustments.neutralWhiteBalance?.isAutomatic == true }
            return answer(isSet ? StudioMessage("studio.balanceSame", "已经是自动白平衡")
                : StudioMessage("studio.balanceNone", "没有找到整卷共有的偏色，或同卷可比较的画面太少"))
        }
        finishSpatialEditing(silent: true)
        guard registerUndo("自动白平衡", changing: Array(changes.keys)) else { return }
        apply(changes)
        refreshEditedSelection(message: StudioMessage("studio.balanced", "已自动校正 %@ 张的偏色", changes.count) + skippedBlackAndWhite(of: all), left: left)
    }

    func setWhiteHeadroom(_ value: Double) {
        guard let asset = selectedAsset, isBalanceable(asset), value.isFinite else { return }
        var calibration = asset.adjustments.densityCalibration ?? DensityCalibration()
        calibration.setHeadroom((value * 100).rounded() / 100)
        updateAdjustment(\.densityCalibration, calibration.isEmpty ? nil : calibration, actionName: "白点余量")
    }

    /// Frames with a shorter density range than the roll keep their distance
    /// from white. Each selected photo gets its own value.
    func takeRollHeadroom() {
        let ids = Set(balanceablePhotos.map(\.id))
        var values: [UUID: Double] = [:], isComparable = false
        for roll in activeRolls where roll.assets.contains(where: { ids.contains($0.id) }) {
            for frames in measuredFrames(of: roll) {
                var seen = Set<UUID>(), ranges: [Double] = []
                let measured = frames.map { asset, analysis in
                    var calibration = asset.adjustments.densityCalibration
                    calibration?.setHeadroom(nil)
                    let own = densityProfile(of: asset, calibration, analysis).densityRange
                    let range = (own.red + own.green + own.blue) / 3
                    if seen.insert(asset.familyID).inserted { ranges.append(range) }
                    return (id: asset.id, range: range)
                }
                guard let reference = SceneHeadroom.rollRange(ranges) else { continue }
                for frame in measured where ids.contains(frame.id) {
                    isComparable = true
                    values[frame.id] = SceneHeadroom.value(range: frame.range, rollRange: reference)
                }
            }
        }
        guard isComparable else {
            return answer(StudioMessage("studio.headroomFew", "同一台相机翻拍、已去色罩的画格不足 3 张，无法按本卷设定"))
        }
        let changes = values.filter { id, value in
            let calibration = asset(withID: id)?.adjustments.densityCalibration
            return abs((calibration?.whiteHeadroom ?? 1) - value) > 0.001
        }
        guard !changes.isEmpty else {
            return answer(StudioMessage("studio.headroomEven", "密度范围不比本卷短，白点余量不用改"))
        }
        finishSpatialEditing(silent: true)
        guard registerUndo("按本卷设白点余量", changing: Array(changes.keys)) else { return }
        for (id, value) in changes {
            mutateAsset(id) { asset in
                var calibration = asset.adjustments.densityCalibration ?? DensityCalibration()
                calibration.setHeadroom(value)
                asset.adjustments.densityCalibration = calibration.isEmpty ? nil : calibration
                asset.isEdited = true
            }
        }
        refreshEditedSelection(message: StudioMessage("studio.headroomTaken", "已按本卷设定 %@ 张的白点余量", changes.count), left: leftAlone(of: effectiveSelectionIDs))
    }
}
