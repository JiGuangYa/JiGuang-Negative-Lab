import Foundation
import JNLCore

/// Derived labels and decisions used by the grid, preview and inspector.
package extension LibraryStore {
    var collectionSubtitle: String {
        let visible = filteredAssets.count
        let total = unfilteredCollectionCount
        if visible != total { return "\(visible) / \(total) 张" }
        return "\(visible) 张"
    }

    var selectionSummary: String {
        let count = selectedAssetCount
        if count > 1 { return "已选择 \(count) 张" }
        if let asset = selectedAsset { return asset.filename }
        return "未选择"
    }

    var emptyStateTitle: String {
        switch selectedSection {
        case .trash: "回收站为空"
        case .missingOriginals: "所有原片都在线"
        case .unconverted: "所有负片都已校正"
        case .favorites: "还没有收藏"
        case .recentlyEdited: "最近没有编辑"
        case .smartAlbum: "没有符合条件的照片"
        default: activeRolls.isEmpty ? "欢迎使用 JiGuang Negative Lab" : "没有胶片"
        }
    }

    var emptyStateDescription: String {
        switch selectedSection {
        case .trash: "移到回收站的照片会显示在这里，原片不会被删除。"
        case .missingOriginals: "当前图库没有需要重新定位的文件。"
        case .unconverted: "当前图库没有待去色罩的负片。"
        case .favorites: "选中照片后按 . 或 P 即可收藏。"
        case .smartAlbum: "照片符合这个相簿的条件后，会自动出现在这里。"
        default: "把 RAW、TIFF、JPEG 或整个翻拍文件夹拖到窗口中，或点按“导入胶片”。JNL 只链接原片，不复制也不修改它们。"
        }
    }

    func assetDescription(_ asset: FilmAsset, index: Int) -> String {
        var parts = ["第 \(index + 1) 张", asset.filename]
        if asset.rating > 0 { parts.append("\(asset.rating) 星") }
        if asset.isFavorite { parts.append("已收藏") }
        let label = FilmColorLabel(storedValue: asset.colorLabel)
        if label != .none { parts.append("\(label.title)色标") }
        parts.append(asset.isSlide == true ? "反转片" : asset.isConverted ? "已去色罩" : "原始负片")
        if exportState(of: asset) == .changed { parts.append(ExportState.changed.title) }
        return parts.joined(separator: "，")
    }

    var analysisGuideLabel: String {
        guard let analysis = filmAnalysis else { return "画幅" }
        if isEditingFilmAperture { return "拖动四边微调" }
        if analysis.isManuallyAdjusted { return "手动画幅" }
        return "自动画幅 \(Int((analysis.confidence * 100).rounded()))%"
    }

    var canCompareSelected: Bool { selectedAsset != nil && !isRendering }
    var showsConversionActions: Bool { selectedAsset != nil || !batchConversionCandidates.isEmpty }
    var previewNavigationLocked: Bool { isEditingFilmAperture || isSpatialEditing }
    var previewToolsLocked: Bool { isBatchRunning || isEditingFilmAperture || selectedSection == .trash }
    var cropSupportsOrientation: Bool {
        guard let crop = selectedAsset?.adjustments.crop else { return false }
        return crop.aspect != .free && crop.aspect != .square
    }

    var previewEditingLocked: Bool {
        isRendering
            || isBatchRunning
            || selectedSection == .trash
            || isEditingFilmAperture
            || isSpatialEditing
    }

    var spatialEditingTitle: String {
        if isEditingFilmAperture { return "拖动四边微调画幅" }
        switch spatialEditingMode {
        case .densityFilmBase: return "点选 Dmin · 透明橙色片基"
        case .densityMaximum: return "点选 Dmax · 充分曝光的最深区域"
        case .neutralWhiteBalance: return "点选中性灰或白色区域"
        case .greyPair: return greyPairSummary
        case .radialMask:
            return switch selectedPart?.kind {
            case .luminance, .color: L10n.catalogueTitle("windows.mask.pick", fallback: "点按照片取样")
            case .linear: L10n.catalogueTitle("windows.canvas.gradient", fallback: "拖动渐变")
            default: "拖动蒙版中心与右下控制点"
            }
        case .straightenLine: return "沿地平线或垂直边缘拖一条线"
        case .colorChecker: return "四个角对准色卡 1·6·24·19 号色块"
        case .healSpots: return "点按灰尘 · 拖动涂抹划痕"
        case .crop: return "裁剪"
        case .none: return ""
        }
    }

    func clearFilterAndSearch() {
        clearLibraryFilter()
        searchText = ""
    }

    func canPaste(_ groups: AdjustmentSyncGroups) -> Bool {
        !groups.isEmpty && canPasteAdjustments
    }

    func pasteSelection(_ groups: AdjustmentSyncGroups) {
        guard canPaste(groups) else { return }
        pasteGroups = groups
        pasteAdjustments(groups: groups)
    }

    func stocks(in family: FilmStockFamily) -> [FilmStockProfile] {
        filmStockProfiles.filter { $0.family == family }
    }

    /// Says so when a film of one's own gets the general starting point.
    var filmStockSummary: String? {
        guard let profile = recommendedFilmStockProfile else { return nil }
        if let selectedFilmStockProfile, !selectedFilmStockProfile.isNameOnly { return profile.summary }
        return L10n.catalogueTitle(
            profile.family == .colorNegative ? "windows.film.genericColor" : "windows.film.genericBW",
            fallback: profile.family == .colorNegative ? "没有专门的建议，按通用彩色负片起步" : "没有专门的建议，按通用黑白负片起步"
        )
    }

    var filmStockTitle: String {
        selectedFilmStockProfile?.name
            ?? selectedAssetRoll.flatMap { $0.filmStock.isEmpty ? nil : $0.filmStock }
            ?? "选择胶片型号"
    }

    var canToggleCropOrientation: Bool {
        canEditCrop && cropSupportsOrientation
    }
}

package extension FilmStockFamily {
    var title: String {
        switch self {
        case .colorNegative: L10n.catalogueTitle("windows.film.colorNegative", fallback: "彩色负片")
        case .blackAndWhiteNegative: L10n.catalogueTitle("windows.film.blackAndWhiteNegative", fallback: "黑白负片")
        }
    }
}
