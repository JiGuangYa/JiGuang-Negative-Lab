import Foundation
import JNLCore

/// What a frame takes over from its roll. nil is what it measures itself.
struct RollAnchors: Equatable {
    var filmBase: DensityReference?
    var maximumDensity: DensityReference?

    /// Only a white, for a frame without one.
    var isWhite: Bool { filmBase == nil && maximumDensity != nil }
}

/// Frames without anything white take their white point from the roll. See
/// `RollWhiteReference`. A roll that shares its range lends that as well.
package extension LibraryStore {
    /// The one place that decides what the frames of a roll take over: the
    /// range the roll shares, or else its white where they have none. Only
    /// frames that change are named. What was sampled by hand is never
    /// touched, and only photos that are already developed count.
    /// `resets` also takes back what the roll no longer lends.
    internal func rollAnchors(of roll: FilmRoll, for ids: Set<UUID>? = nil, resets: Bool = false) -> [UUID: RollAnchors] {
        Self.rollAnchors(of: roll, for: ids, resets: resets, shared: sharesRange(roll) ? roll.sharedRange : nil,
                         reference: rollDensityReference(for:))
    }

    internal static func rollAnchors(
        of roll: FilmRoll, for ids: Set<UUID>? = nil, resets: Bool = false, shared: SharedDensityRange? = nil,
        reference rollBase: (FilmAsset) -> RollDensityReference?
    ) -> [UUID: RollAnchors] {
        let revision = roll.flatFieldProfile?.effectiveRenderRevision
        func reference(_ value: RGBValue, _ asset: FilmAsset) -> DensityReference {
            var reference = DensityReference(linearRGB: value, sourceAssetID: asset.id, sourceFlatFieldRevision: revision)
            reference.isRollWhite = true
            return reference
        }
        var changes: [UUID: RollAnchors] = [:]
        for group in measuredFrames(in: roll) {
            let frames = group.map { frame in
                let base = frame.asset.adjustments.densityCalibration?.withoutRollWhite.filmBase
                return (asset: frame.asset, analysis: frame.analysis,
                        profile: densityProfile(frame.analysis, DensityCalibration(filmBase: base), rollBase(frame.asset)))
            }
            // The layers of a film without colour do not differ. Virtual
            // copies show the same negative and count once.
            var seen = Set<UUID>()
            let white = frames.first?.asset.isBlackAndWhite == true ? nil
                : roll.borrowedWhite.map(RollWhiteReference.init) ?? RollWhiteReference(frames.filter { seen.insert($0.asset.familyID).inserted }.map(\.profile))
            for (asset, analysis, profile) in frames where ids?.contains(asset.id) ?? true {
                let calibration = asset.adjustments.densityCalibration
                let current = RollAnchors(filmBase: calibration?.filmBase.flatMap { $0.isRollWhite == true ? $0 : nil },
                                          maximumDensity: calibration?.maximumDensity.flatMap { $0.isRollWhite == true ? $0 : nil })
                let own = calibration?.withoutRollWhite
                var next = RollAnchors()
                if let shared, own?.hasAnyManualReference != true, own?.hasColorChartCalibration != true, shared.leftOut?.contains(asset.id) != true,
                   let stats = analysis.densityStatistics,
                   let anchors = shared.anchors(for: stats, isBlackAndWhite: asset.isBlackAndWhite == true, white: roll.borrowedWhite?.ratio),
                   canTakeSharedBase(anchors.base, stats, revision, from: rollBase(asset)) {
                    next = RollAnchors(filmBase: reference(anchors.base, asset), maximumDensity: reference(anchors.maximum, asset))
                } else if !resets, current.filmBase != nil, shared == nil {
                    // Moved here with the range of another roll.
                    continue
                } else if own?.maximumDensity != nil {
                    // A sample is a sample.
                } else if let white {
                    next.maximumDensity = white.maximumDensity(for: profile, always: roll.borrowedWhite != nil).map { reference($0, asset) }
                } else if !resets, current.filmBase == nil {
                    continue
                }
                if Self.isSame(current.filmBase, next.filmBase), Self.isSame(current.maximumDensity, next.maximumDensity) { continue }
                changes[asset.id] = next
            }
        }
        return changes
    }

    /// A stored range can outlive the borders that established it. Check
    /// a new crop against the roll as it is now, even for pre-update ranges.
    private static func canTakeSharedBase(
        _ base: RGBValue, _ stats: DensityStatistics, _ revision: UUID?, from reference: RollDensityReference?
    ) -> Bool {
        guard stats.rollBaseRevision == DensityStatistics.currentRollBaseRevision,
              stats.filmBaseSource == .frameHighlight else { return true }
        guard let reference,
              let verified = reference.base(for: stats, flatFieldRevision: revision, use: .sharedRange) else { return false }
        // For an exact match, keep the existing normalized median and
        // rounding. Across exposures the same fit must supply both anchors.
        return reference.exposureVerified == nil || verified == base
    }

    /// The developed frames whose film was measured, by camera: a different
    /// one sees the dyes differently.
    internal func measuredFrames(of roll: FilmRoll) -> [[(asset: FilmAsset, analysis: FilmAnalysis)]] {
        Self.measuredFrames(in: roll)
    }

    internal static func measuredFrames(in roll: FilmRoll) -> [[(asset: FilmAsset, analysis: FilmAnalysis)]] {
        let revision = roll.flatFieldProfile?.effectiveRenderRevision
        // Pre-update analyses compared whites and casts by camera only.
        // Introducing a decoder boundary there would change a legacy roll
        // when its next frame is developed.
        let current = roll.assets.contains {
            $0.trashedAt == nil && $0.isConverted && $0.isSlide != true
                && $0.filmAnalysis?.densityStatistics?.rollBaseRevision == DensityStatistics.currentRollBaseRevision
        }
        struct Setup: Hashable {
            let camera: String?
            let isBlackAndWhite: Bool
            let revision: RawDecodeRevision?
            let aperture: Double?
        }
        var groups: [Setup: [(asset: FilmAsset, analysis: FilmAnalysis)]] = [:]
        for asset in roll.assets where asset.trashedAt == nil && asset.isConverted && asset.isSlide != true
            && asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            guard let analysis = asset.filmAnalysis, let statistics = analysis.densityStatistics,
                  statistics.filmBaseSource != nil, analysis.sourceFlatFieldRevision == revision else { continue }
            let key = Setup(camera: statistics.scanSession?.camera, isBlackAndWhite: asset.isBlackAndWhite == true,
                            revision: current ? analysis.effectiveRawDecodeRevision : nil,
                            aperture: current ? statistics.scanSession?.apertureFNumber : nil)
            groups[key, default: []].append((asset, analysis))
        }
        return Array(groups.values)
    }

    internal func densityProfile(of asset: FilmAsset, _ calibration: DensityCalibration?, _ analysis: FilmAnalysis) -> DensityDevelopmentProfile {
        Self.densityProfile(analysis, calibration, rollDensityReference(for: asset))
    }

    internal static func densityProfile(
        _ analysis: FilmAnalysis, _ calibration: DensityCalibration?, _ reference: RollDensityReference?
    ) -> DensityDevelopmentProfile {
        DensityDevelopmentProfile(analysis: analysis, calibration: calibration, sourceFlatFieldRevision: analysis.sourceFlatFieldRevision,
                                  rollReference: reference)
    }

    private static func isSame(_ a: DensityReference?, _ b: DensityReference?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(a, b) * 0.002 }
        return a.sourceFlatFieldRevision == b.sourceFlatFieldRevision && near(a.linearRGB.red, b.linearRGB.red)
            && near(a.linearRGB.green, b.linearRGB.green) && near(a.linearRGB.blue, b.linearRGB.blue)
    }

    /// Part of the step that developed the photos. Returns how many took the
    /// white of their roll.
    internal func takeRollWhites(for ids: Set<UUID>) -> Int {
        var taken = 0
        for roll in rolls where roll.assets.contains(where: { ids.contains($0.id) }) {
            let changes = rollAnchors(of: roll, for: ids).filter { !isHeld($0.key) }
            apply(changes)
            // Where the whole roll borrows its white, that is no news.
            if roll.borrowedWhite == nil { taken += changes.values.count(where: \.isWhite) }
        }
        return taken
    }

    /// Photos developed one at a time are compared with their roll as soon as
    /// they have been measured.
    internal func takeAwaitedRollWhites() {
        guard !photosAwaitingRollWhite.isEmpty else { return }
        let measured = photosAwaitingRollWhite.filter { asset(withID: $0)?.filmAnalysis?.densityStatistics != nil }
        photosAwaitingRollWhite.formIntersection(rolls.flatMap(\.assets).map(\.id))
        photosAwaitingRollWhite.subtract(measured)
        let whites = takeRollWhites(for: measured), balanced = balanceAutomatically(measured)
        let isLent = selectedAsset?.adjustments.densityCalibration?.maximumDensity?.isRollWhite == true
        guard whites + balanced > 0 || isLent, let selectedAssetID, measured.contains(selectedAssetID) else { return }
        schedulePreviewRender()
        guard whites > 0 else { return }
        statusNotice = StudioMessage("studio.rollWhite", "画面里没有白色，白点取自同卷的其他画格")
    }

    internal func apply(_ changes: [UUID: RollAnchors]) {
        for (id, anchors) in changes {
            mutateAsset(id) { Self.take(anchors, &$0) }
        }
    }

    internal static func take(_ anchors: RollAnchors, _ asset: inout FilmAsset) {
        var calibration = asset.adjustments.densityCalibration?.withoutRollWhite ?? DensityCalibration()
        if calibration.filmBase == nil { calibration.filmBase = anchors.filmBase }
        if calibration.maximumDensity == nil { calibration.maximumDensity = anchors.maximumDensity }
        // Room above a shared range would count twice.
        if calibration.filmBase?.isRollWhite == true, calibration.isHeadroomAutomatic == true { calibration.setHeadroom(nil) }
        asset.adjustments.densityCalibration = calibration.isEmpty ? nil : calibration
        asset.isEdited = true
    }

    func canTakeRollWhites(ofRoll id: UUID? = nil) -> Bool {
        guard !isBatchRunning, let roll = id.map({ id in rolls.first { $0.id == id } }) ?? rollInView else { return false }
        return roll.assets.contains { $0.trashedAt == nil && $0.isConverted && $0.filmKind == .negative }
    }

    /// For photos developed earlier: they keep their look until asked.
    func takeRollWhites(ofRoll id: UUID? = nil) {
        guard canTakeRollWhites(ofRoll: id),
              let roll = id.map({ id in rolls.first { $0.id == id } }) ?? rollInView else { return }
        let all = rollAnchors(of: roll), changes = all.filter { !isHeld($0.key) }
        let left = leftLocked(all.keys.filter { changes[$0] == nil })
        guard !changes.isEmpty else {
            if !all.isEmpty { _ = refuseLocked(all.keys.compactMap(asset(withID:))); return }
            answer(StudioMessage("studio.whitesEven", "不用校正：每张都有可靠的白色，或同卷可比较的画格不足 3 张"))
            return
        }
        finishSpatialEditing(silent: true)
        guard registerUndo("按整卷校正白点") else { return }
        apply(changes)
        saveLibrary()
        if let selectedAssetID, changes.keys.contains(selectedAssetID) { schedulePreviewRender() }
        refreshCachedThumbnails()
        setNeedsConsistency()
        answer(StudioMessage("studio.whitesTaken", "已按整卷校正 %@ 张的白点", changes.count)
            + skippedBlackAndWhite(of: roll.assets.filter { $0.trashedAt == nil && $0.isConverted }))
    }
}
