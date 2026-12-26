import Foundation
import JNLCore

package enum InspectorTab: String, CaseIterable, Identifiable {
    case develop
    case color
    case local
    case frame
    case info

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .develop: L10n.text("显影")
        case .color: L10n.text("色彩")
        case .local: L10n.text("局部")
        case .frame: L10n.text("画幅")
        case .info: L10n.text("信息")
        }
    }
}

package extension TonalRange {
    var title: String {
        switch self {
        case .shadows: L10n.text("阴影")
        case .midtones: L10n.text("中间调")
        case .highlights: L10n.text("高光")
        }
    }

    var shortTitle: String {
        switch self {
        case .shadows: L10n.text("阴影")
        case .midtones: L10n.text("中调")
        case .highlights: L10n.text("高光")
        }
    }
}

package extension LibraryStore {
    var inspectorEditingDisabled: Bool {
        isPhotoHeld() || selectedSection == .trash || selectedSourceMissing || testStrip != nil
    }

    /// The crop, the frame and the dust repairs belong to all versions.
    var framingEditingDisabled: Bool { inspectorEditingDisabled || isPhotoHeld(framing: true) }

    /// Snapshots are kept with a locked photo as well.
    var snapshotEditingDisabled: Bool {
        isPhotoWaiting || selectedSection == .trash || selectedSourceMissing || testStrip != nil
    }

    var cropSummary: String {
        guard let crop = selectedAsset?.adjustments.crop, selectedCropIsEffective else { return L10n.text("未裁剪") }
        return cropSizeLabel(for: crop)
    }

    var cropNote: String {
        guard let asset = selectedAsset, asset.isDeveloped else {
            return L10n.text("去色罩后即可裁剪；裁剪框位于识别出的画幅内。")
        }
        if asset.isSlide == true {
            return L10n.text("反转片的裁剪框位于整张扫描内，在拉直与梯形校正之后生效。按 R 进入裁剪，⏎ 完成，X 切换横竖。")
        }
        if asset.adjustments.preserveSprockets {
            return L10n.text("保留齿孔时，裁去的画面以边框色遮挡、片边与齿孔保留；关闭“保留齿孔”即输出裁剪后的画面。裁剪在拉直与梯形校正之后，导出一致。")
        }
        return L10n.text("裁剪在拉直与梯形校正之后生效，导出与缩略图一致。按 R 进入裁剪，⏎ 完成，X 切换横竖。")
    }

    var sizeDescription: String {
        guard metadata.pixelWidth > 0 else { return "—" }
        return "\(metadata.pixelWidth) × \(metadata.pixelHeight) (\(metadata.megapixels))"
    }

    var selectedSourceMissing: Bool {
        guard let asset = selectedAsset else { return false }
        return isSourceMissing(asset)
    }

    var rotationDescription: String {
        let turns = selectedAsset?.adjustments.rotationQuarterTurns ?? 0
        let degrees = ((turns % 4 + 4) % 4) * 90
        let flipped = selectedAsset?.adjustments.isHorizontallyFlipped == true ? L10n.text(" · 已翻转") : ""
        let straighten = selectedAsset?.adjustments.resolvedStraightenDegrees ?? 0
        let fine = straighten == 0 ? "" : String(format: " %+.1f°", straighten)
        return "\(degrees)°\(fine)\(flipped)"
    }

    func analysisHealth(_ analysis: FilmAnalysis) -> String {
        if analysisIsReliable(analysis) { return L10n.text("可靠 %@%", Int((analysis.confidence * 100).rounded())) }
        if analysis.confidence >= 0.18 { return L10n.text("可用 %@%", Int((analysis.confidence * 100).rounded())) }
        return L10n.text("安全回退")
    }

    func flatFieldRigDescription(_ signature: FlatFieldCaptureSignature) -> String {
        var components: [String] = []
        if let camera = signature.camera { components.append(camera) }
        if let lens = signature.lens { components.append(lens) }
        if let focalLength = signature.focalLengthMM {
            components.append(String(format: "%.0f mm", focalLength))
        }
        if let aperture = signature.apertureFNumber {
            components.append(String(format: "f/%.1f", aperture))
        }
        if let orientation = signature.sourceOrientation {
            components.append(L10n.text("参考图 EXIF 方向 %@", orientation))
        }
        return components.isEmpty ? L10n.text("未读取到拍摄装置元数据") : components.joined(separator: " · ")
    }

    func analysisIsReliable(_ analysis: FilmAnalysis) -> Bool { analysis.confidence >= 0.55 }
}

package extension LibraryStore {
    /// Follows the selection, with the number of photos that change.
    var conversionTitle: String {
        let count = selectionToConvert.count
        return count == 0 ? L10n.catalogueTitle("command.convert", fallback: "去色罩")
            : String(format: L10n.catalogueTitle("command.convertCount", fallback: "去色罩 %@ 张"), String(count))
    }

    /// A search or a filter hides photos, so it is not the whole roll.
    private var showsWholeRoll: Bool {
        selectedSection == .roll && !libraryFilter.isActive && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var batchConversionTitle: String {
        let count = batchConversionCandidates.count
        switch (showsWholeRoll, count == 0) {
        case (true, true): return L10n.catalogueTitle("command.batchRoll", fallback: "整卷去色罩")
        case (true, false):
            return String(format: L10n.catalogueTitle("command.batchRollCount", fallback: "整卷去色罩 %@ 张"), String(count))
        case (false, true): return L10n.catalogueTitle("command.batch", fallback: "全部去色罩")
        case (false, false):
            return String(format: L10n.catalogueTitle("command.batchCount", fallback: "全部去色罩 %@ 张"), String(count))
        }
    }

    var exportQueueHelp: String {
        if let exportPauseNotice { return exportPauseNotice.text }
        let pending = pendingExportCount
        let failed = failedExportCount
        if failed > 0 { return L10n.text("导出队列：%@ 项失败（⇧⌘J）", failed) }
        if pending > 0 { return L10n.text("导出队列：%@ 项进行中（⇧⌘J）", pending) }
        return L10n.text("导出队列（⇧⌘J）")
    }
}

package struct HealSpotStyle: Equatable {
    package enum Tint { case orange, white, cyan }
    package let color: Tint
    package let isDashed: Bool

    package init(_ spot: HealSpot) {
        isDashed = !spot.isEnabled
        if spot.needsReview {
            color = .orange
        } else if !spot.isEnabled {
            // Reviewed spots should look disabled regardless of how they were found.
            color = .white
        } else {
            color = switch spot.origin {
            case .manual: .white
            case .infrared: .cyan
            case .automatic: .orange
            }
        }
    }
}

package extension LibraryStore {
    struct MetadataLine: Identifiable {
        package let label: String
        package let value: String
        package var id: String { label }
        init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    func metadataLines(for asset: FilmAsset) -> [MetadataLine] {
        var lines: [MetadataLine] = [
            .init(L10n.catalogueTitle("windows.token.roll", fallback: "胶卷"), selectedAssetRoll?.name ?? "—"),
            .init(L10n.text("型号"), selectedAssetRoll.map { $0.filmStock.isEmpty ? L10n.text("未指定") : L10n.text($0.filmStock) } ?? "—"),
            .init(L10n.text("格式"), asset.url.pathExtension.uppercased()),
            .init(L10n.text("尺寸"), sizeDescription),
            .init(L10n.text("相机"), metadata.camera.isEmpty ? L10n.text("未知相机") : L10n.text(metadata.camera)),
            .init(L10n.text("镜头"), L10n.text(metadata.lens))
        ]
        if let focal = metadata.focalLengthMM {
            lines.append(.init(L10n.text("焦距"), String(format: "%.0f mm", focal)))
        }
        if let aperture = metadata.apertureFNumber {
            lines.append(.init(L10n.text("光圈"), String(format: "f/%.1f", aperture)))
        }
        if let captured = metadata.capturedTimeText { lines.append(.init(L10n.text("翻拍"), captured)) }
        lines.append(.init(L10n.text("导入"), asset.importedAt.formatted(date: .abbreviated, time: .shortened)))
        lines.append(.init(L10n.text("方向"), rotationDescription))
        return lines
    }

    var detectedSpotCount: Int {
        selectedAsset?.adjustments.resolvedHealSpots.filter { $0.origin.isDetected }.count ?? 0
    }

    var shortSide: Int { min(metadata.pixelWidth, metadata.pixelHeight) }
}

package extension FlatFieldProfile {
    var gridDescription: String {
        String(format: L10n.text("%d×%d 源 · %d×%d 网格 · 最大补偿 %.2f EV"),
               sourcePixelWidth, sourcePixelHeight, gridWidth, gridHeight, diagnostics.maximumCompensationEV)
    }
}

package extension ColorChartFit {
    var meanErrorDescription: String {
        String(format: L10n.text("色卡校准 · 平均色差 ΔE %.1f → %.1f"), uncalibratedMeanDeltaE, meanDeltaE)
    }

    var maximumErrorDescription: String {
        String(format: L10n.text("拟合后最大色差 ΔE %.1f；只在同一胶片、灯源与相机设置下有效"), maxDeltaE)
    }
}

package extension TonalColorAdjustment {
    static func wheelValue(dx: Double, dy: Double, radius: Double) -> Self {
        var degrees = atan2(dy, dx) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        return Self(hueDegrees: degrees, amount: min(1, max(0, sqrt(dx * dx + dy * dy) / max(radius, 1))))
    }

    func steppingAmount(increasing: Bool) -> Self {
        var updated = clamped
        updated.amount = min(1, max(0, updated.amount + (increasing ? 0.05 : -0.05)))
        return updated
    }

    var wheelDescription: String {
        L10n.text("色相 %@ 度，强度 %@", Int(clamped.hueDegrees.rounded()), Int((clamped.amount * 100).rounded()))
    }
}

/// The anchors and warnings describe the active development profile. In
/// particular, fallback rendering must never claim it used a measured anchor.
package struct DensityInspectorState {
    package let profile: DensityDevelopmentProfile?
    package let statistics: DensityStatistics?
    package let rollFrames: Int
    package let converted: Bool
    package let canSynchronize: Bool
    /// White comes from the other frames of the roll.
    package let rollWhite: Bool
    /// How the frame stands to the range its roll shares.
    package let sharedRange: SharedRangeRole?
    /// The roll that lends its white, where this photo takes it.
    package let whiteSource: String?
    package let resamplingWarning: String?

    @MainActor
    init(store: LibraryStore) {
        profile = store.activeDensityProfile
        statistics = store.filmAnalysis?.densityStatistics
        rollFrames = profile?.filmBaseOrigin == .roll ? store.activeRollDensityReference?.contributingFrameCount ?? 0 : 0
        converted = store.selectedAsset?.isConverted == true
        let calibration = store.selectedAsset?.adjustments.densityCalibration
        canSynchronize = calibration?.withoutRollWhite.hasAnyManualReference(for: store.activeFlatFieldRevision) == true
        rollWhite = calibration?.maximumDensityReference(for: store.activeFlatFieldRevision)?.isRollWhite == true
        sharedRange = store.selectedAsset.flatMap(store.sharedRangeRole)
        whiteSource = rollWhite ? store.selectedAsset.flatMap { store.location(of: $0.id) }.flatMap { store.rolls[$0.roll].borrowedWhite?.name } : nil
        if store.densityReferencesNeedFlatFieldResampling,
           profile?.usesManualBase != true, profile?.usesManualMaximumDensity != true {
            resamplingWarning = store.flatFieldRowFixNeedsResampling
                ? L10n.text("平场方向已更正，旧 Dmin/Dmax 需要重新取样，当前使用自动参考")
                : L10n.text("旧 Dmin/Dmax 属于其他平场状态，当前使用自动参考")
        } else {
            resamplingWarning = nil
        }
    }

    package var baseTitle: String {
        switch profile?.filmBaseOrigin {
        case .manual where sharedRange == .shared: L10n.text("Dmin 整卷")
        case .manual: L10n.text("Dmin 手动")
        case .filmBorder: L10n.text("Dmin 片边")
        case .roll: L10n.text("Dmin 同卷")
        case .frameHighlight: L10n.text("Dmin 估计")
        case nil: L10n.text("Dmin 自动")
        }
    }

    package var manualMaximum: Bool { profile?.usesManualMaximumDensity == true && !rollWhite }
    package var twoPoint: Bool { profile?.usesManualBase == true && manualMaximum }
    package var anchorTitle: String { twoPoint ? L10n.text("双锚点") : L10n.text("自动补全") }
    private var corrected: Bool {
        let source = statistics?.maximumDensitySource
        return !manualMaximum && !rollWhite && (source == .neutralHighlight || source == .chromaLimited)
    }
    package var maximumTitle: String { rollWhite && sharedRange == .shared ? L10n.text("Dmax 整卷") : whiteSource.map { L10n.text("Dmax 取自「%@」", $0) } ?? (rollWhite ? L10n.text("Dmax 同卷") : manualMaximum ? L10n.text("Dmax 手动") : (corrected ? L10n.text("Dmax 去偏色") : L10n.text("Dmax 自动"))) }
    package var maximumHelp: String {
        rollWhite && sharedRange == .shared ? L10n.text("片基与白点由整卷共用，画格之间的明暗差别保持不变") : rollWhite ? L10n.text("画面里没有白色，白点取自同卷的其他画格") : corrected
            ? L10n.text("画面最亮处是彩色高光（如晚霞），已改用中性高光或限制其偏色，避免整张偏色")
            : L10n.text("画面中密度最高的区域作为白点")
    }

    package var rangeDescription: String? {
        guard let profile, profile.isValid else { return nil }
        let range = profile.densityRange
        return String(format: L10n.text("有效 ΔD  %.2f / %.2f / %.2f"), range.red, range.green, range.blue)
    }

    package var usesCompatibilityFallback: Bool { converted && profile?.isValid == false }

    package var baseWarning: String? {
        guard let profile, profile.isValid, profile.filmBaseOrigin == .frameHighlight else { return nil }
        return L10n.text("未找到片边，片基按画面最亮处估计")
    }

    package var notes: [String] {
        guard let profile, profile.isValid else { return [] }
        var notes: [String] = []
        switch profile.filmBaseOrigin {
        case .frameHighlight:
            notes.append(L10n.text("暗部可能偏色或偏暗。请用“Dmin 片基”点选片边；本帧没有片边时，可在同卷带片边的画格取样后同步到本卷。"))
        case .roll:
            notes.append(L10n.text("本帧没有片边，片基取自同卷 %@ 张带片边画格（自动参考，不写入手动标定）", rollFrames))
        case .manual, .filmBorder:
            break
        }
        if let sharedRange {
            switch sharedRange {
            case .shared: notes.append(L10n.text("片基与密度范围由整卷共用"))
            case .alone: notes.append(L10n.text("本张单独计算片基与密度范围"))
            case .different: notes.append(L10n.text("翻拍条件与整卷不同，本张单独计算片基与密度范围"))
            }
        }
        if let whiteSource {
            notes.append(L10n.text("白点取自「%@」。不合适时可用“Dmax 片头”取样，或恢复本卷", whiteSource))
        } else if rollWhite, sharedRange != .shared {
            notes.append(L10n.text("画面里没有可靠的白色，白点取自同卷的其他画格。不合适时可用“Dmax 片头”取样，或恢复自动。"))
        } else if !manualMaximum, !rollWhite {
            switch statistics?.maximumDensitySource {
            case .neutralHighlight:
                notes.append(L10n.text("最亮处是彩色高光，白点已改用同样明亮的中性高光"))
            case .chromaLimited:
                notes.append(L10n.text("最亮处是彩色高光且没有中性高光，已限制它对整张色彩的影响；可用“Dmax 片头”取样获得准确白点"))
            default: break
            }
        }
        if statistics != nil, statistics?.filmBaseSource == nil, profile.filmBaseOrigin != .manual {
            notes.append(L10n.text("旧版分析：点“重新分析色罩”可校验片边并识别彩色高光"))
        }
        return notes
    }
}

package extension LibraryStore {
    var densityInspector: DensityInspectorState { DensityInspectorState(store: self) }
    var canImportFlatField: Bool { selectedAsset != nil && !isImportingFlatField }
    var canStartChartCalibration: Bool { canCalibrateColorChecker && spatialEditingMode != .colorChecker }
    var canDrawStraightenLine: Bool { previewImage != nil && !isRendering }
    var canResetColorGrading: Bool { selectedAsset?.adjustments.resolvedColorGrading.isNeutral == false }
    var canResetLocalTone: Bool {
        guard let adjustment = selectedLocalAdjustment else { return false }
        return adjustment.tone != LocalToneAdjustment()
    }
    var canSampleConvertedFrame: Bool { selectedAsset?.isConverted == true }
    var stockRecommendationTitle: String {
        selectedAssetCount > 1 ? L10n.text("应用建议到 %@ 张", selectedAssetCount) : L10n.text("应用型号建议")
    }
}
