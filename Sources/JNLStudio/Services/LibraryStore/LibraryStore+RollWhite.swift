import Foundation
import JNLCore

/// Frames without anything white take their white point from the roll. See
/// `RollWhiteReference`.
package extension LibraryStore {
    /// The changes that bring the frames of a roll in line: a white to take
    /// over, or nil to go back to the frame's own. A white sampled by hand is
    /// never touched, and only photos that are already developed count.
    internal func rollWhites(of roll: FilmRoll, for ids: Set<UUID>? = nil) -> [UUID: DensityReference?] {
        let revision = roll.flatFieldProfile?.effectiveRenderRevision
        // The layers of a film without colour do not differ.
        let groups = measuredFrames(of: roll).filter { $0.first?.asset.isBlackAndWhite != true }.map { frames in
            frames.map { (asset: $0.asset, profile: densityProfile(of: $0.asset, DensityCalibration(filmBase: $0.asset.adjustments.densityCalibration?.filmBase), $0.analysis)) }
        }
        var changes: [UUID: DensityReference?] = [:]
        for frames in groups {
            // Virtual copies show the same negative and count once.
            var seen = Set<UUID>()
            let reference = RollWhiteReference(frames.filter { seen.insert($0.asset.familyID).inserted }.map(\.profile))
            for (asset, profile) in frames where ids?.contains(asset.id) ?? true {
                let current = asset.adjustments.densityCalibration?.maximumDensity
                guard current == nil || current?.isRollWhite == true, let reference else { continue }
                guard let white = reference.maximumDensity(for: profile) else {
                    if current != nil { changes[asset.id] = .some(nil) }
                    continue
                }
                var next = DensityReference(linearRGB: white, sourceAssetID: asset.id, sourceFlatFieldRevision: revision)
                next.isRollWhite = true
                if let current, Self.isSame(current, next) { continue }
                changes[asset.id] = next
            }
        }
        return changes
    }

    /// The developed frames whose film was measured, by camera: a different
    /// one sees the dyes differently.
    internal func measuredFrames(of roll: FilmRoll) -> [[(asset: FilmAsset, analysis: FilmAnalysis)]] {
        let revision = roll.flatFieldProfile?.effectiveRenderRevision
        struct Setup: Hashable { let camera: String?, isBlackAndWhite: Bool }
        var groups: [Setup: [(asset: FilmAsset, analysis: FilmAnalysis)]] = [:]
        for asset in roll.assets where asset.trashedAt == nil && asset.isConverted && asset.isSlide != true
            && asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            guard let analysis = asset.filmAnalysis, let statistics = analysis.densityStatistics,
                  statistics.filmBaseSource != nil, analysis.sourceFlatFieldRevision == revision else { continue }
            groups[Setup(camera: statistics.scanSession?.camera, isBlackAndWhite: asset.isBlackAndWhite == true), default: []].append((asset, analysis))
        }
        return Array(groups.values)
    }

    internal func densityProfile(of asset: FilmAsset, _ calibration: DensityCalibration?, _ analysis: FilmAnalysis) -> DensityDevelopmentProfile {
        DensityDevelopmentProfile(analysis: analysis, calibration: calibration, sourceFlatFieldRevision: analysis.sourceFlatFieldRevision,
                                  rollReference: rollDensityReference(for: asset))
    }

    private static func isSame(_ a: DensityReference, _ b: DensityReference) -> Bool {
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(a, b) * 0.002 }
        return a.sourceFlatFieldRevision == b.sourceFlatFieldRevision && near(a.linearRGB.red, b.linearRGB.red)
            && near(a.linearRGB.green, b.linearRGB.green) && near(a.linearRGB.blue, b.linearRGB.blue)
    }

    /// Part of the step that developed the photos. Returns how many took the
    /// white of their roll.
    internal func takeRollWhites(for ids: Set<UUID>) -> Int {
        var taken = 0
        for roll in rolls where roll.assets.contains(where: { ids.contains($0.id) }) {
            let changes = rollWhites(of: roll, for: ids).filter { !isHeld($0.key) }
            apply(changes)
            taken += changes.values.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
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
        guard whites + balanced > 0, let selectedAssetID, measured.contains(selectedAssetID) else { return }
        schedulePreviewRender()
        guard whites > 0 else { return }
        statusNotice = StudioMessage("studio.rollWhite", "画面里没有白色，白点取自同卷的其他画格")
    }

    private func apply(_ changes: [UUID: DensityReference?]) {
        for (id, white) in changes {
            mutateAsset(id) { asset in
                var calibration = asset.adjustments.densityCalibration ?? DensityCalibration()
                calibration.maximumDensity = white
                asset.adjustments.densityCalibration = calibration.isEmpty ? nil : calibration
                asset.isEdited = true
            }
        }
    }

    func canTakeRollWhites(ofRoll id: UUID? = nil) -> Bool {
        guard !isBatchRunning, let roll = id.map({ id in rolls.first { $0.id == id } }) ?? rollInView else { return false }
        return roll.assets.contains { $0.trashedAt == nil && $0.isConverted && $0.filmKind == .negative }
    }

    /// For photos developed earlier: they keep their look until asked.
    func takeRollWhites(ofRoll id: UUID? = nil) {
        guard canTakeRollWhites(ofRoll: id),
              let roll = id.map({ id in rolls.first { $0.id == id } }) ?? rollInView else { return }
        let all = rollWhites(of: roll), changes = all.filter { !isHeld($0.key) }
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
