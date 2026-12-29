import Foundation
import JNLCore

// MARK: - Flat-field correction

package extension LibraryStore {
    var activeFlatFieldProfile: FlatFieldProfile? {
        guard let selectedAsset else { return nil }
        return flatFieldProfile(for: selectedAsset)
    }

    var activeFlatFieldRevision: UUID? {
        activeFlatFieldProfile?.effectiveRenderRevision
    }

    func importFlatFieldWithPanel(reference: URL? = nil) {
        guard !refuseDuringBatch("导入平场") else { return }
        guard !isImportingFlatField, let asset = selectedAsset,
              let rollIndex = rollIndex(containing: asset.id) else {
            alert = StudioMessage("studio.chooseRoll", "请先选择一个胶卷中的照片")
            return
        }
        guard !refuseLocked(rolls[rollIndex].assets) else { return }
        guard let referenceURL = reference ?? platform.choose(.flatField).first else { return }
        guard isSupported(referenceURL) else {
            alert = StudioMessage("studio.flatType", "平场图必须是 JNL 支持的 RAW、TIFF、PNG、HEIC 或 JPEG 图像")
            return
        }

        let targetRollID = rolls[rollIndex].id
        let sources = Set(rolls[rollIndex].assets.filter { !$0.isEvenAlready }.map(FlatFieldSource.init))
        isImportingFlatField = true
        statusNotice = StudioMessage("studio.flatAnalysis", "正在分析线性平场…")
        Task { [weak self] in
            guard let self else { return }
            defer { isImportingFlatField = false }
            do {
                let profile = try await pipeline.makeFlatFieldProfile(from: referenceURL)
                var sourcesToValidate = sources
                var didCommit = false
                for attempt in 0..<2 {
                    // This call forces decoder + flat kernel evaluation for
                    // every original. Nothing is persisted before it succeeds.
                    try await pipeline.validateFlatFieldProfile(
                        profile,
                        for: sourcesToValidate, materializationDimension: 96
                    )
                    guard let currentIndex = rolls.firstIndex(where: { $0.id == targetRollID }) else {
                        throw ImagePipelineError.flatFieldSourceSetChanged
                    }
                    let currentSources = Set(rolls[currentIndex].assets.filter { !$0.isEvenAlready }.map(FlatFieldSource.init))
                    if currentSources != sourcesToValidate {
                        guard attempt == 0 else {
                            throw ImagePipelineError.flatFieldSourceSetChanged
                        }
                        sourcesToValidate = currentSources
                        continue
                    }
                    invalidateDensityReferenceSampling()
                    invalidateWhiteBalanceSampling()
                    guard !refuseLocked(rolls[currentIndex].assets), registerUndo(.init(.flat)) else { return }
                    rolls[currentIndex].flatFieldProfile = profile
                    reportedFlatFieldThumbnailErrors.removeValue(forKey: targetRollID)
                    saveLibrary()
                    if !hasOpenPanel { showLightCheck(profile, onlyFaults: true) }
                    didCommit = true
                    break
                }
                guard didCommit,
                      let currentIndex = rolls.firstIndex(where: { $0.id == targetRollID }) else {
                    throw ImagePipelineError.flatFieldSourceSetChanged
                }
                let rollName = rolls[currentIndex].name
                await refreshFlatFieldRendering(for: targetRollID)
                statusNotice = StudioMessage("studio.healthy", "已为“%@”启用平场校正", rollName)
            } catch {
                if error is CancellationError { return }
                alert = .failure(error)
                statusNotice = StudioMessage("studio.flatFailed", "平场校正未应用")
            }
        }
    }

    func setFlatFieldEnabled(_ enabled: Bool) {
        guard let asset = selectedAsset,
              let index = rollIndex(containing: asset.id),
              rolls[index].flatFieldProfile != nil, !refuseLocked(rolls[index].assets) else { return }
        let rollID = rolls[index].id
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        guard registerUndo(enabled ? .init(.enableFlat) : .init(.disableFlat)) else { return }
        rolls[index].flatFieldProfile?.setEnabled(enabled)
        reportedFlatFieldThumbnailErrors.removeValue(forKey: rollID)
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await refreshFlatFieldRendering(for: rollID)
            statusNotice = enabled ? StudioMessage("studio.enabledFlat", "已启用本卷平场校正") : StudioMessage("studio.pausedFlat", "已暂停本卷平场校正")
            // Samples a paused, since-upgraded map could not re-measure.
            if enabled { await remeasureSamplesAfterFlatFieldRowFix() }
        }
    }

    func removeFlatFieldWithConfirmation() {
        guard let asset = selectedAsset,
              let index = rollIndex(containing: asset.id),
              let profile = rolls[index].flatFieldProfile, !refuseLocked(rolls[index].assets) else { return }
        platform.prompt(.init(
            kind: .removeFlatField,
            title: StudioMessage("studio.removeFlat", "移除本卷平场校正？"),
            message: StudioMessage("studio.removeFlatText", "将移除由“%@”生成的校正网格，不会删除任何原片或参考图。", profile.sourceFilename),
            accept: StudioMessage("studio.flat", "移除平场"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil, let index = rollIndex(containing: asset.id),
                  rolls[index].flatFieldProfile == profile, !refuseLocked(rolls[index].assets) else { return }
            let rollID = rolls[index].id
            invalidateDensityReferenceSampling()
            invalidateWhiteBalanceSampling()
            guard registerUndo(.init(.clearFlat)) else { return }
            rolls[index].flatFieldProfile = nil
            reportedFlatFieldThumbnailErrors.removeValue(forKey: rollID)
            saveLibrary()
            Task { [weak self] in
                guard let self else { return }
                await refreshFlatFieldRendering(for: rollID)
                statusNotice = StudioMessage("studio.removedFlat", "已移除本卷平场校正")
            }
        }
    }

    private func rollIndex(containing assetID: UUID) -> Int? {
        rolls.firstIndex { roll in
            roll.assets.contains { $0.id == assetID }
        }
    }

    func reportFlatFieldThumbnailError(_ error: Error, for asset: FilmAsset) {
        guard let pipelineError = error as? ImagePipelineError else { return }
        switch pipelineError {
        case .incompatibleFlatFieldReference,
             .invalidFlatFieldProfile,
             .flatFieldRendererUnavailable,
             .flatFieldRenderFailed:
            break
        default:
            return
        }
        guard let index = rollIndex(containing: asset.id),
              let profile = rolls[index].flatFieldProfile,
              profile.isEnabled else { return }
        let roll = rolls[index]
        guard reportedFlatFieldThumbnailErrors[roll.id] != profile.renderRevision else { return }
        statusNotice = StudioMessage("studio.flatThumbnail", "“%@”的平场缩略图生成失败", roll.name)
        // A later load retries a missing or stale thumbnail, so leave
        // unrelated alerts alone.
        guard showingError == nil else { return }
        reportedFlatFieldThumbnailErrors[roll.id] = profile.renderRevision
        alert = StudioMessage("studio.flatError", "“%@”平场校正失败：", roll.name) + .failure(error)
    }

    internal func refreshFlatFieldRendering(for rollID: UUID) async {
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        guard let roll = rolls.first(where: { $0.id == rollID }) else { return }
        let ids = Set(roll.assets.map(\.id))
        if let selectedAssetID, ids.contains(selectedAssetID) {
            filmAnalysis = nil
        }
        await loadThumbnails(beforePreview: selectedAssetID.map(ids.contains) == true)
        if let selectedAssetID, ids.contains(selectedAssetID) {
            await renderSelectedPreview(forceAnalysis: true)
        }
    }
}

// MARK: - Flat-field maps turned upright

/// What re-measuring after a flat-field map was turned upright achieved.
package struct FlatFieldRowFixSummary: Equatable {
    package var remeasuredPhotoCount = 0
    package var photosNeedingNewSamples = 0
}

package extension LibraryStore {
    private enum DensityReferenceKind: CaseIterable {
        case filmBase
        case maximumDensity
    }

    /// The selected photo has a Dmin/Dmax or white-balance sample measured
    /// through its roll's flat-field map before that map was turned upright,
    /// which could not be re-measured. Renders ignore it.
    var flatFieldRowFixNeedsResampling: Bool {
        guard let asset = selectedAsset, let revision = activeFlatFieldRevision else { return false }
        return Self.hasSample(keyedTo: FlatFieldProfile.renderRevision(beforeRowFixOf: revision), in: asset)
    }

    /// Dmin/Dmax and white-balance samples measured through a flat-field map
    /// that loading turned upright (`FlatFieldProfile.upgradedFromMirroredRows`)
    /// are keyed to the map's old revision, so renders ignore them. A sample
    /// that remembers where it was taken is measured again through the
    /// upright map, keeping its point (and the white balance its strength);
    /// Dmin/Dmax copies synced from that frame follow it. Anything else keeps
    /// its old value and the inspector asks for a new sample. Cheap when
    /// there is nothing to do, so it runs on every launch.
    @discardableResult
    func remeasureSamplesAfterFlatFieldRowFix() async -> FlatFieldRowFixSummary {
        var summary = FlatFieldRowFixSummary()
        var changedIDs = Set<UUID>()
        for (index, rollID) in rolls.map(\.id).enumerated() {
            guard let roll = rolls.first(where: { $0.id == rollID }),
                  let profile = roll.flatFieldProfile,
                  let revision = profile.effectiveRenderRevision else { continue }
            let oldRevision = FlatFieldProfile.renderRevision(beforeRowFixOf: revision)
            let assetIDs = roll.assets.filter { Self.hasSample(keyedTo: oldRevision, in: $0) }.map(\.id)
            guard !assetIDs.isEmpty else { continue }

            onStartupProgress?(.init(phase: .migration, current: index + 1, total: rolls.count))
            // Dmin/Dmax taken on the frame itself.
            var remeasured: [String: (old: DensityReference, new: DensityReference)] = [:]
            for assetID in assetIDs {
                for kind in DensityReferenceKind.allCases {
                    guard let asset = asset(withID: assetID), !isSourceMissing(asset),
                          let reference = Self.densityReference(kind, of: asset),
                          reference.sourceFlatFieldRevision == oldRevision,
                          let point = reference.point,
                          reference.sourceAssetID.map({ $0 == assetID }) ?? true,
                          let measured = try? await exportPipeline.sampleDensityReference(
                            for: asset,
                            at: point,
                            flatFieldProfile: profile, sampleRadius: 0.012, maxDimension: 2_400
                          ),
                          measured.sourceFlatFieldRevision == revision,
                          self.asset(withID: assetID)?.url == asset.url
                    else { continue }
                    let updated = DensityReference(
                        linearRGB: measured.linearRGB,
                        point: point,
                        sourceAssetID: assetID,
                        sourceFlatFieldRevision: revision,
                        sampledAt: reference.sampledAt
                    )
                    guard replaceDensityReference(kind, of: assetID, ifStill: reference, with: updated) else { continue }
                    remeasured["\(assetID)|\(kind)"] = (reference, updated)
                    changedIDs.insert(assetID)
                }
            }
            // Copies synced to the roll (no point) follow their source frame.
            for assetID in assetIDs {
                for kind in DensityReferenceKind.allCases {
                    guard let asset = asset(withID: assetID),
                          let reference = Self.densityReference(kind, of: asset),
                          reference.sourceFlatFieldRevision == oldRevision,
                          reference.point == nil,
                          let source = reference.sourceAssetID,
                          let entry = remeasured["\(source)|\(kind)"],
                          entry.old.linearRGB == reference.linearRGB,
                          replaceDensityReference(kind, of: assetID, ifStill: reference, with: entry.new.withoutSpatialMarker())
                    else { continue }
                    changedIDs.insert(assetID)
                }
            }
            // White balance is read from the developed picture, so after Dmin/Dmax.
            for assetID in assetIDs {
                guard let asset = asset(withID: assetID), asset.isDeveloped, !isSourceMissing(asset),
                      let balance = asset.adjustments.neutralWhiteBalance, balance.isAutomatic != true,
                      balance.sourceFlatFieldRevision == oldRevision,
                      var measured = try? await exportPipeline.sampleNeutralWhiteBalance(
                        for: asset,
                        at: balance.point,
                        flatFieldProfile: profile,
                        rollDensityReference: renderedRollDensityReference(for: asset),
                        sampleRadius: balance.sampleRadius, maxDimension: 1_800
                      ),
                      measured.sourceFlatFieldRevision == revision,
                      self.asset(withID: assetID)?.url == asset.url,
                      self.asset(withID: assetID)?.adjustments.neutralWhiteBalance == balance
                else { continue }
                measured.strength = balance.strength
                mutateAsset(assetID, keepsLook: true) { $0.adjustments.neutralWhiteBalance = measured }
                changedIDs.insert(assetID)
            }
            summary.photosNeedingNewSamples += (rolls.first { $0.id == rollID }?.assets ?? [])
                .filter { Self.hasSample(keyedTo: oldRevision, in: $0) }
                .count
        }
        summary.remeasuredPhotoCount = changedIDs.count
        guard !changedIDs.isEmpty else { return summary }
        saveLibrary()
        if let selectedAssetID, changedIDs.contains(selectedAssetID) { schedulePreviewRender() }
        return summary
    }

    /// Shown once, when loading turned a flat-field map upright.
    func announceFlatFieldRowFix(_ summary: FlatFieldRowFixSummary) {
        var message = StudioMessage("studio.migration", "旧版本生成的平场图上下颠倒，已自动更正。使用这些平场的照片渲染会有变化（更正后才是正确的校正）。")
        if summary.remeasuredPhotoCount > 0 {
            message += StudioMessage("studio.remeasured", "已按更正后的平场重新测量 %@ 张照片的 Dmin/Dmax 或区域白平衡取样。", summary.remeasuredPhotoCount)
        }
        if summary.photosNeedingNewSamples > 0 {
            message += StudioMessage("studio.resample", "另有 %@ 张照片的取样无法自动重测（没有取样位置或原片离线），渲染暂不使用它们，请在检查器中重新取样。", summary.photosNeedingNewSamples)
        }
        alert = message
    }

    /// Before a queued job renders: samples in its snapshot that were keyed
    /// to its flat-field map's old revision take the library's re-measured
    /// value when it is the same sample. Returns whether any stale sample is
    /// left (it is ignored by the render; the job then warns).
    func adoptRemeasuredSamples(forJobAt index: Int) -> Bool {
        guard let revision = exportJobs[index].flatFieldProfile?.effectiveRenderRevision else { return false }
        let oldRevision = FlatFieldProfile.renderRevision(beforeRowFixOf: revision)
        var snapshot = exportJobs[index].asset
        guard Self.hasSample(keyedTo: oldRevision, in: snapshot) else { return false }
        let library = asset(withID: snapshot.id)
        for kind in DensityReferenceKind.allCases {
            guard let reference = Self.densityReference(kind, of: snapshot),
                  reference.sourceFlatFieldRevision == oldRevision,
                  let current = library.flatMap({ Self.densityReference(kind, of: $0) }),
                  current.sourceFlatFieldRevision == revision,
                  current.point == reference.point,
                  current.sourceAssetID == reference.sourceAssetID
            else { continue }
            snapshot.adjustments.densityCalibration = Self.setting(kind, to: current, in: snapshot.adjustments.densityCalibration)
        }
        if let balance = snapshot.adjustments.neutralWhiteBalance,
           balance.sourceFlatFieldRevision == oldRevision,
           let current = library?.adjustments.neutralWhiteBalance,
           current.sourceFlatFieldRevision == revision,
           current.point == balance.point {
            snapshot.adjustments.neutralWhiteBalance = current
        }
        exportJobs[index].asset = snapshot
        return Self.hasSample(keyedTo: oldRevision, in: snapshot)
    }

    private static func hasSample(keyedTo revision: UUID, in asset: FilmAsset) -> Bool {
        let calibration = asset.adjustments.densityCalibration
        return calibration?.filmBase?.sourceFlatFieldRevision == revision
            || calibration?.maximumDensity?.sourceFlatFieldRevision == revision
            || asset.adjustments.neutralWhiteBalance?.sourceFlatFieldRevision == revision
    }

    private static func densityReference(_ kind: DensityReferenceKind, of asset: FilmAsset) -> DensityReference? {
        switch kind {
        case .filmBase: asset.adjustments.densityCalibration?.filmBase
        case .maximumDensity: asset.adjustments.densityCalibration?.maximumDensity
        }
    }

    private static func setting(
        _ kind: DensityReferenceKind,
        to reference: DensityReference,
        in calibration: DensityCalibration?
    ) -> DensityCalibration {
        var updated = calibration ?? DensityCalibration()
        switch kind {
        case .filmBase: updated.filmBase = reference
        case .maximumDensity: updated.maximumDensity = reference
        }
        return updated
    }

    /// Writes only if the user did not change that sample meanwhile.
    private func replaceDensityReference(
        _ kind: DensityReferenceKind,
        of assetID: UUID,
        ifStill expected: DensityReference,
        with replacement: DensityReference
    ) -> Bool {
        guard let asset = asset(withID: assetID), Self.densityReference(kind, of: asset) == expected else { return false }
        mutateAsset(assetID, keepsLook: true) { stored in
            stored.adjustments.densityCalibration = Self.setting(kind, to: replacement, in: stored.adjustments.densityCalibration)
        }
        return true
    }
}
