import Foundation
import JNLCore

package extension LibraryStore {
    func loadScanRigs() {
        let url = storage.scanRigs
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let value = try JSONDecoder().decode(ScanRigCatalog.self, from: Data(contentsOf: url))
            guard value.isReadable else { throw CocoaError(.fileReadCorruptFile) }
            scanRigs = value
        } catch {
            reportUnreadableSideFile(url, StudioMessage("rig.read", "翻拍台设置读取失败：") + .failure(error))
        }
    }

    var canManageRigs: Bool { !isLibraryWriteProtected && protectedSideFiles[storage.scanRigs] == nil }

    func openScanRigs(_ id: UUID?) {
        scanRigPanel = ScanRigPanel(rollID: id ?? rollInView?.id)
    }

    func closeScanRigs() {
        rigTask?.cancel()
        scanRigPanel = nil
    }

    /// A flat field and the RAW policy are roll-wide, so a roll containing
    /// slides or cut frames cannot be opted in even partly.
    var rigTarget: FilmRoll? {
        guard let roll = activeRoll(scanRigPanel?.rollID), roll.isSlide != true,
              roll.assets.contains(where: { $0.trashedAt == nil }),
              !roll.assets.contains(where: { $0.isSlide == true || $0.isVirtualFrame }) else { return nil }
        return roll
    }

    var canSaveRig: Bool {
        canManageRigs && rigTarget?.id == selectedAssetRoll?.id && rigTarget != nil
            && selectedAsset?.trashedAt == nil && selectedAsset != nil && scanRigs.items.count < ScanRigCatalog.limit
    }

    private func commitRigs(_ next: ScanRigCatalog) {
        guard canManageRigs, scanRigPanel?.progress == nil, saveSideFile(next, as: .rigs) else { return }
        scanRigs = next
    }

    func saveScanRig(name: String, presetID: UUID?) {
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !title.isEmpty, canSaveRig, let roll = rigTarget, let photo = selectedAsset else { return }
        let preset = presetID.flatMap(developmentPreset(withID:))
        guard presetID == nil || preset != nil else { return }
        var next = scanRigs
        next.items.append(ScanRig(name: title, roll: roll, photo: photo, preset: preset))
        commitRigs(next)
    }

    func chooseScanRig(_ id: UUID?) {
        guard id == nil || scanRigs.items.contains(where: { $0.id == id }) else { return }
        var next = scanRigs
        next.defaultID = id
        commitRigs(next)
    }

    func deleteScanRig(_ id: UUID) {
        var next = scanRigs
        next.items.removeAll { $0.id == id }
        if next.defaultID == id { next.defaultID = nil }
        commitRigs(next)
    }

    internal func preparedRig(_ rig: ScanRig) -> ScanRig {
        var ready = rig
        if ready.preset?.adjustments.removeUnavailableColorLook(in: customColorLooks) == true {
            alert = StudioMessage("rig.noLook", "找不到预设中的 LUT，已跳过 LUT。")
        }
        return ready
    }

    internal func rigNotice(_ rig: ScanRig, skipped: Bool) -> StudioMessage {
        var message = StudioMessage("rig.used", " · 翻拍台“%@”", rig.name)
        if skipped { message += StudioMessage("rig.skipped", "。平场不匹配或原片无法读取，已跳过平场。请检查相机、镜头、光圈和画面比例。") }
        return message
    }

    /// Bound cancellation latency to one decode. The same engine check as
    /// a manual flat-field import includes the capture signature and decoder.
    internal func checkedProfile(_ rig: ScanRig, photos: [FilmAsset],
                                 progress: (Int, String) -> Void) async -> FlatFieldProfile? {
        guard let profile = rig.profile, profile.isEnabled, profile.isValid else { return nil }
        do {
            var seen = Set<FlatFieldSource>()
            for (i, photo) in photos.enumerated() {
                try Task.checkCancellation()
                let source = FlatFieldSource(photo)
                guard seen.insert(source).inserted else { continue }
                progress(i, photo.filename)
                try await pipeline.validateFlatFieldProfile(profile, for: [source], materializationDimension: 96)
            }
            return profile
        } catch { return nil }
    }

    var canApplyRig: Bool {
        canManageRigs && rigTarget != nil && !isBatchRunning && !isImportingFlatField
            && rigTask == nil && !isImporting && tether == nil
    }

    /// The flat field and the RAW direction reach every photo of the roll.
    private func refuseLocked(_ rig: ScanRig, on roll: FilmRoll, profile: FlatFieldProfile?) -> Bool {
        let corrects = profile.map { $0.isEnabled && $0.isValid && $0 != roll.flatFieldProfile } == true
        let refused = refuseLocked(roll.assets.filter {
            corrects || $0.defaultOrientation(for: roll.resolvedRAWOrientationPolicy) != $0.defaultOrientation(for: rig.policy)
        })
        // The notice can lead to them.
        if refused { scanRigPanel = nil }
        return refused
    }

    @discardableResult
    func applyScanRig(_ id: UUID) -> Task<Void, Never>? {
        guard canApplyRig, let roll = rigTarget, let item = scanRigs.items.first(where: { $0.id == id }) else { return nil }
        let rig = preparedRig(item)
        guard !refuseLocked(rig, on: roll, profile: rig.profile) else { return nil }
        scanRigPanel?.progress = ImportProgress(total: roll.assets.count)
        let task = Task { [weak self] in
            guard let self else { return }
            defer { rigTask = nil; scanRigPanel?.progress = nil }
            let profile = await checkedProfile(rig, photos: roll.assets) { i, name in
                scanRigPanel?.progress = ImportProgress(completed: i, total: roll.assets.count, filename: name)
            }
            guard !Task.isCancelled else { return }
            guard let index = rolls.firstIndex(where: { $0.id == roll.id && $0.removedAt == nil }),
                  !isBatchRunning, !isImportingFlatField, roll.flatFieldProfile == rolls[index].flatFieldProfile,
                  roll.assets.map(FlatFieldSource.init) == rolls[index].assets.map(FlatFieldSource.init),
                  rigTarget?.id == roll.id else {
                alert = StudioMessage("studio.changed", "导入期间胶卷或平场已更改，请重新导入。")
                return
            }
            guard !refuseLocked(rig, on: rolls[index], profile: profile) else { return }
            // Versions of a photo turn together.
            let photos = rolls[index].assets.filter { $0.trashedAt == nil }.map(\.id)
            let ids = Set(changeable(photos, framing: true, orSay: true)), left = leftAlone(of: photos, framing: true)
            guard registerUndo(L10n.catalogueTitle("rig.apply", fallback: "应用到本卷"), changing: Array(ids), framing: true) else {
                scanRigPanel = nil
                return
            }
            invalidateDensityReferenceSampling()
            invalidateWhiteBalanceSampling()
            finishSpatialEditing(silent: true)
            var changed = rolls[index]
            changed.setRAWOrientationPolicy(rig.policy)
            if let profile { changed.flatFieldProfile = profile }
            for i in changed.assets.indices where ids.contains(changed.assets[i].id) { rig.apply(to: &changed.assets[i]) }
            rolls[index] = changed
            syncActiveDevelopmentPreset()
            saveLibrary()
            scanRigPanel = nil
            rigTask = nil
            let note = rigNotice(rig, skipped: rig.profile != nil && profile == nil)
            Task { [weak self] in
                await self?.refreshFlatFieldRendering(for: roll.id)
                self?.statusNotice = .literal(roll.name) + note + left
            }
        }
        rigTask = task
        return task
    }
}
