import Foundation
import JNLCore

package enum FadePhase: String, Codable, Sendable {
    /// `even`: the layers did not fade unequally. `unclear`: too little grey
    /// from dark to light.
    case measuring, ready, even, unclear
}

/// The open tool against faded dyes. Never saved: it writes ordinary curves.
package struct FadeSession: Equatable, Sendable {
    package fileprivate(set) var phase = FadePhase.measuring
    package fileprivate(set) var strength = 1.0
    /// Set while and after several photos are measured together.
    package fileprivate(set) var group: Group?

    package struct Group: Equatable, Sendable {
        package fileprivate(set) var seen = 0
        package let total: Int
        /// Names of photos that showed too little grey.
        package fileprivate(set) var unclear: [String] = []
        package fileprivate(set) var isDone = false
    }

    let assetID: UUID
    /// The curves before the tool.
    let original: ToneCurve
    fileprivate var restoration: FadeRestoration?
    /// The step for undo that the tool made. Later moves belong to it.
    fileprivate var step: Int?

    package var isBusy: Bool { phase == .measuring || group?.isDone == false }
    package var isNearlyLost: Bool { restoration?.isNearlyLost == true }
}

/// A photo that could be read, with or without a result.
private struct FadeMeasurement: Sendable { let restoration: FadeRestoration? }

package extension LibraryStore {
    private static let fadeSampleLimit = 24
    private static let fadeEdge: CGFloat = 720

    var fadeRefusal: StudioMessage? {
        guard let asset = selectedAsset else { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if let hold = photoHold() { return hold }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        if isSourceMissing(asset) { return StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") }
        if !asset.isDeveloped { return StudioMessage("studio.convertFirst", "先为这张底片去色罩") }
        if asset.adjustments.activeMonochrome != nil { return StudioMessage("studio.fadeMono", "黑白照片没有染料，不需要还原褪色") }
        if asset.adjustments.pausedSections?.contains(.curve) == true { return StudioMessage("studio.fadePaused", "色调曲线已暂停，先恢复再还原褪色") }
        return nil
    }

    func beginFade() {
        if let refusal = fadeRefusal { return statusNotice = refusal }
        guard let asset = selectedAsset else { return }
        if spatialEditingMode == .fade { return finishSpatialEditing() }
        guard Self.bendsChannels(asset) else { return openFade() }
        platform.prompt(.init(
            kind: .replaceChannelCurves,
            title: StudioMessage("studio.greyReplace", "替换红、绿、蓝曲线？"),
            message: StudioMessage("studio.fadeReplaceText", "这张照片已有单独的通道曲线，还原褪色会重新设定它们。RGB 曲线不变。"),
            accept: StudioMessage("studio.greyReplaceAccept", "替换")
        )) { [weak self] input in
            guard let self, input != nil, selectedAssetID == asset.id, fadeRefusal == nil else { return }
            openFade()
        }
    }

    private static func bendsChannels(_ asset: FilmAsset) -> Bool {
        guard let curve = asset.adjustments.toneCurve else { return false }
        return ![curve.red, curve.green, curve.blue].allSatisfy(ToneCurve.isLine)
    }

    private func openFade() {
        guard let asset = selectedAsset else { return }
        finishSpatialEditing(silent: true)
        endDensitometer()
        curveTool = nil
        isShowingOriginal = false
        isEditingFilmAperture = false
        refreshPreviewIfGeometryStale()
        fade = FadeSession(assetID: asset.id, original: asset.adjustments.toneCurve ?? ToneCurve())
        spatialEditingMode = .fade
        fadeTask = Task { [weak self] in
            guard let self else { return }
            let measured = await measureFade(of: asset)
            guard !Task.isCancelled, fade?.assetID == asset.id else { return }
            guard let measured else {
                statusNotice = StudioMessage("studio.fadeFailed", "无法读取这张照片，未能还原褪色")
                return finishSpatialEditing(silent: true)
            }
            take(measured.restoration)
        }
    }

    /// Called when the tool closes, however that happens.
    internal func closeFade() {
        fadeTask?.cancel()
        fadeTask = nil
        fade = nil
    }

    /// The picture the curves receive. nil when it cannot be read.
    private func measureFade(of asset: FilmAsset) async -> FadeMeasurement? {
        var asset = asset
        asset.adjustments.toneCurve = nil
        let engine = pipeline
        guard let frame = try? await engine.preview(
            for: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
            rollDensityReference: renderedRollDensityReference(for: asset), maxDimension: Self.fadeEdge, forceAnalysis: false
        ), frame.missingStep == nil, !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> FadeMeasurement? in
            guard let raster = try? engine.raster(frame.image) else { return nil }
            return FadeMeasurement(restoration: FadeRestoration(raster))
        }.value
    }

    private func take(_ restoration: FadeRestoration?) {
        fade?.restoration = restoration.flatMap { $0.isEven ? nil : $0 }
        fade?.phase = restoration.map { $0.isEven ? .even : .ready } ?? .unclear
        showFade()
    }

    private func showFade() {
        guard let session = fade else { return }
        if let restoration = session.restoration {
            setFadeCurves(restoration.applied(to: toneCurve, strength: session.strength))
        } else if session.step != nil {
            setFadeCurves(session.original)
        }
    }

    func setFadeStrength(_ strength: Double) {
        guard fade?.restoration != nil, strength.isFinite else { return }
        fade?.strength = min(1, max(0, strength))
        showFade()
    }

    /// Everything the tool does to the photo is one step for undo.
    private func setFadeCurves(_ channels: ToneCurve) {
        guard let session = fade else { return }
        var curve = channels
        curve.master = toneCurve.master
        guard curve != toneCurve else { return }
        if session.step == nil || session.step != editPosition {
            guard registerUndo("还原褪色", changing: [session.assetID]) else { return }
            fade?.step = editPosition
        }
        isShowingOriginal = false
        mutateAsset(session.assetID) { asset in
            asset.adjustments.toneCurve = curve.isNeutral ? nil : curve
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    // MARK: Several photos

    /// Developed colour photos of the selection, or else of the roll, once
    /// per negative for measuring.
    var fadeGroup: [FilmAsset] {
        guard let session = fade else { return [] }
        let photos = selectedAssets.count > 1 ? selectedAssets : rollInView?.assets ?? []
        guard photos.contains(where: { $0.id == session.assetID }) else { return [] }
        let usable = photos.filter { $0.trashedAt == nil && $0.isDeveloped && $0.adjustments.activeMonochrome == nil }
        return usable.count > 1 ? usable : []
    }

    /// Dyes fade alike along a roll: the median of its photos serves all.
    func estimateFadeOfGroup() {
        guard let session = fade, !session.isBusy else { return }
        var seen = Set<UUID>()
        let scans = fadeGroup.filter { seen.insert($0.familyID).inserted && !isSourceMissing($0) }
        guard scans.count > 1 else { return }
        let limit = Self.fadeSampleLimit
        let sample = scans.count <= limit ? scans : (0..<limit).map { scans[$0 * (scans.count - 1) / (limit - 1)] }
        fade?.group = .init(total: sample.count)
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            guard let self else { return }
            var found: [FadeRestoration] = []
            for photo in sample {
                let measured = await measureFade(of: photo)
                guard !Task.isCancelled, fade?.assetID == session.assetID else { return }
                if let restoration = measured?.restoration { found.append(restoration) } else { fade?.group?.unclear.append(photo.filename) }
                fade?.group?.seen += 1
            }
            fade?.group?.isDone = true
            // One photo says too little about the others.
            take(found.count > 1 ? FadeRestoration(median: found) : nil)
        }
    }

    /// Photos that would take the shared values. The one in view has its own
    /// permission already, others keep channel curves they have.
    var fadeTargets: [FilmAsset] {
        guard let session = fade, session.group?.isDone == true, session.restoration != nil else { return [] }
        return fadeGroup.filter { !isHeld($0.id) && ($0.id == session.assetID || !Self.bendsChannels($0)) }
    }

    /// Writes the shared values to all of them in one step and closes the tool.
    func applyFadeToGroup() {
        let targets = fadeTargets, group = fadeGroup
        guard let session = fade, let restoration = session.restoration, !targets.isEmpty else { return }
        // The step for the photo in view becomes part of the one for all.
        if let step = session.step, step == editPosition, undoManager?.canUndo == true { undoManager?.undo() }
        guard registerUndo("还原整卷褪色", changing: targets.map(\.id)) else { return }
        closeFade()
        if spatialEditingMode == .fade { spatialEditingMode = .none }
        for target in targets {
            mutateAsset(target.id) { asset in
                let curve = restoration.applied(to: asset.adjustments.toneCurve ?? ToneCurve(), strength: session.strength)
                asset.adjustments.toneCurve = curve.isNeutral ? nil : curve
                asset.isEdited = true
            }
        }
        isShowingOriginal = false
        saveLibrary()
        schedulePreviewRender()
        refreshCachedThumbnails()
        setNeedsConsistency()
        let kept = group.count { !isHeld($0.id) && $0.id != session.assetID && Self.bendsChannels($0) }
        answer((kept == 0 ? StudioMessage("studio.fadeApplied", "已还原 %@ 张的褪色", targets.count)
            : StudioMessage("studio.fadeAppliedSome", "已还原 %@ 张的褪色，%@ 张已有通道曲线，没有改动", targets.count, kept))
            + leftLocked(group.map(\.id).filter { isHeld($0) }))
    }

    // MARK: Leaving

    /// Return keeps the curves; so does leaving for another tool.
    internal func keepFade(silent: Bool) {
        guard let session = fade else { return }
        let kept = session.step != nil && session.restoration != nil
        closeFade()
        if !silent {
            statusNotice = kept ? StudioMessage("studio.fadeKept", "已把还原褪色保存到红、绿、蓝曲线") : StudioMessage("studio.fadeNothing", "未还原褪色")
        }
    }

    /// Esc: the photo looks as it did before the tool.
    func discardFade() {
        guard let session = fade else { return }
        if let step = session.step, step == editPosition, undoManager?.canUndo == true {
            undoManager?.undo()
        } else if session.step != nil {
            setFadeCurves(session.original)
        }
        closeFade()
        if spatialEditingMode == .fade { spatialEditingMode = .none }
        answer(StudioMessage("studio.fadeDiscarded", "已放弃还原褪色"))
    }

    // MARK: Words

    /// What was found, or why nothing changes.
    var fadeSummary: String {
        func words(_ key: String, _ fallback: String, _ values: String...) -> String {
            var text = L10n.catalogueTitle(key, fallback: fallback)
            for value in values { if let place = text.range(of: "%@") { text.replaceSubrange(place, with: value) } }
            return text
        }
        guard let session = fade else { return "" }
        if let group = session.group, !group.isDone {
            return words("fade.group.measuring", "正在测量第 %@ 张，共 %@ 张", String(min(group.seen + 1, group.total)), String(group.total))
        }
        switch session.phase {
        case .measuring: return words("fade.measuring", "正在测量…")
        case .even: return words("fade.even", "各层染料褪色相近。整体偏色请用白平衡")
        case .unclear: return session.group == nil ? words("fade.unclear", "画面里从暗到亮的灰色太少，无法判断褪色")
            : words("fade.group.unclear", "这些照片里的灰色太少，无法判断褪色")
        case .ready: break
        }
        guard let restoration = session.restoration else { return "" }
        var parts: [String] = []
        if let group = session.group {
            parts.append(words("fade.group.used", "按 %@ 张估算", String(group.total - group.unclear.count)))
            if !group.unclear.isEmpty { parts.append(words("fade.group.unused", "%@ 张灰色太少，未参与", String(group.unclear.count))) }
        } else {
            parts.append(words("fade.ready", "已按画面里的灰色还原"))
        }
        if restoration.isNearlyLost {
            let left = restoration.survival, least = min(left.red, left.green, left.blue)
            // Red light is held back by the cyan layer, and so on.
            let layer = least == left.red ? words("fade.cyan", "青") : least == left.green ? words("fade.magenta", "品红") : words("fade.yellow", "黄")
            parts.append(words("fade.lost", "%@染料已所剩无几，只能部分还原", layer))
        }
        return parts.joined(separator: " · ")
    }
}
