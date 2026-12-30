import Foundation
import JNLCore

/// Derived labels and decisions used by the grid, preview and inspector.
package extension LibraryStore {
    var collectionSubtitle: String {
        let visible = filteredAssets.count
        let total = unfilteredCollectionCount
        if visible != total { return L10n.text("%@ / %@ 张", visible, total) }
        return L10n.text("%@ 张", visible)
    }

    var selectionSummary: String {
        let count = selectedAssetCount
        if count > 1 { return L10n.text("已选择 %@ 张", count) }
        if let asset = selectedAsset { return asset.filename }
        return L10n.text("未选择")
    }

    var emptyStateTitle: String {
        switch selectedSection {
        case .trash: L10n.text("回收站为空")
        case .missingOriginals: L10n.text("所有原片都在线")
        case .unconverted: L10n.text("所有负片都已校正")
        case .favorites: L10n.text("还没有收藏")
        case .recentlyEdited: L10n.text("最近没有编辑")
        case .smartAlbum: selectedPhotoAlbum == nil ? L10n.text("没有符合条件的照片") : L10n.catalogueTitle("windows.album.empty", fallback: "相簿还是空的")
        default: activeRolls.isEmpty ? L10n.text("欢迎使用 JiGuang Negative Lab") : L10n.text("没有胶片")
        }
    }

    var emptyStateDescription: String {
        switch selectedSection {
        case .trash: L10n.text("移到回收站的照片会显示在这里，原片不会被删除。")
        case .missingOriginals: L10n.text("当前图库没有需要重新定位的文件。")
        case .unconverted: L10n.text("当前图库没有待去色罩的负片。")
        case .favorites: L10n.text("选中照片后按 . 或 P 即可收藏。")
        case .smartAlbum: selectedPhotoAlbum == nil ? L10n.text("照片符合这个相簿的条件后，会自动出现在这里。")
            : L10n.catalogueTitle("windows.album.empty-text", fallback: "把照片拖到边栏里的这个相簿上，或选中照片后从“照片”菜单的“相簿”里选择它。")
        default: L10n.text("把 RAW、TIFF、JPEG 或整个翻拍文件夹拖到窗口中，或点按“导入胶片”。JNL 只链接原片，不复制也不修改它们。")
        }
    }

    /// What a screen reader says for a photo in the contact sheet, the name
    /// first. `spokenName` in ui/src/film.ts says the same.
    func assetDescription(_ asset: FilmAsset, index: Int, count: Int? = nil) -> String {
        func phrase(_ key: String, _ fallback: String, _ values: String...) -> String {
            values.reduce(L10n.catalogueTitle("windows." + key, fallback: fallback)) { text, value in
                text.range(of: "%@").map { text.replacingCharacters(in: $0, with: value) } ?? text
            }
        }
        var parts = [asset.filename]
        if let roll = rollName(besides: asset) { parts.append(roll) }
        if let copy = asset.copyIndex { parts.append(phrase("contact.spoken.copy", "虚拟副本 %@", "\(copy)")) }
        if asset.rating > 0 { parts.append(phrase("contact.spoken.rating", "%@ 星", "\(asset.rating)")) }
        let label = FilmColorLabel(storedValue: asset.colorLabel)
        if label != .none {
            parts.append(phrase("contact.spoken.label", "%@色标", phrase("label\(label.rawValue)", label.title)))
        }
        if asset.isFavorite { parts.append(phrase("contact.favorite", "收藏")) }
        if asset.isLocked == true { parts.append(phrase("contact.locked", "已锁定")) }
        if isSourceMissing(asset) { parts.append(phrase("contact.offline", "原片已离线")) }
        if asset.threeLightFrom != nil { parts.append(phrase("rgb.photo", "三色光合成底片")) }
        if asset.exposureBracketFrom != nil { parts.append(phrase("bracket.photo", "包围曝光合成底片")) }
        if asset.isStitched { parts.append(phrase("contact.stitched", "拼接而成")) }
        if isStitchPart(asset) { parts.append(phrase("contact.stitch-part", "已拼入另一张照片")) }
        if asset.isRetouched { parts.append(phrase("contact.retouched", "已在外部修图")) }
        else if asset.isSlide == true { parts.append(phrase("slide", "反转片")) }
        else if !asset.isDeveloped { parts.append(phrase("contact.negative", "负片")) }
        parts += scanWarnings(of: asset).map(\.title)
        if exportState(of: asset) == .changed { parts.append(phrase("contact.changed", "导出后改过")) }
        parts.append(phrase("lightbox.position", "第 %@ 张，共 %@ 张", "\(index + 1)", "\(count ?? filteredAssets.count)"))
        return parts.joined(separator: ", ")
    }

    var analysisGuideLabel: String {
        guard let analysis = filmAnalysis else { return L10n.text("画幅") }
        if isEditingFilmAperture { return L10n.text("拖动四边微调") }
        if analysis.isManuallyAdjusted { return L10n.text("手动画幅") }
        return L10n.text("自动画幅 %@%", Int((analysis.confidence * 100).rounded()))
    }

    var canCompareSelected: Bool { selectedAsset != nil && !isRendering }
    var showsConversionActions: Bool { selectedAsset != nil || !batchConversionCandidates.isEmpty }
    var previewNavigationLocked: Bool { isEditingFilmAperture || isSpatialEditing }
    var previewToolsLocked: Bool { isPhotoHeld(framing: true) || isEditingFilmAperture || selectedSection == .trash }
    var cropSupportsOrientation: Bool {
        guard let crop = selectedAsset?.adjustments.crop else { return false }
        return crop.preset != .free && crop.preset != .square
    }

    var previewEditingLocked: Bool {
        isRendering
            || isPhotoHeld(framing: true)
            || selectedSection == .trash
            || isEditingFilmAperture
            || isSpatialEditing
    }

    var spatialEditingTitle: String {
        if isEditingFilmAperture { return L10n.text("拖动四边微调画幅") }
        switch spatialEditingMode {
        case .densityFilmBase: return L10n.text("点选 Dmin · 透明橙色片基")
        case .densityMaximum: return L10n.text("点选 Dmax · 充分曝光的最深区域")
        case .neutralWhiteBalance: return L10n.text("点选中性灰或白色区域")
        case .greyPair: return greyPairSummary
        case .fade: return fadeSummary
        case .radialMask:
            return switch selectedPart?.kind {
            case .luminance, .color: L10n.catalogueTitle("windows.mask.pick", fallback: "点按照片取样")
            case .linear: L10n.catalogueTitle("windows.canvas.gradient", fallback: "拖动渐变")
            default: L10n.text("拖动蒙版中心与右下控制点")
            }
        case .straightenLine: return L10n.text("沿地平线或垂直边缘拖一条线")
        case .colorChecker: return L10n.text("四个角对准色卡 1·6·24·19 号色块")
        case .healSpots: return L10n.text("点按灰尘 · 拖动涂抹划痕")
        case .crop: return L10n.text("裁剪")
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
        if let selectedFilmStockProfile, !selectedFilmStockProfile.isNameOnly { return L10n.text(profile.summary) }
        return L10n.catalogueTitle(
            profile.family == .colorNegative ? "windows.film.genericColor" : "windows.film.genericBW",
            fallback: profile.family == .colorNegative ? "没有专门的建议，按通用彩色负片起步" : "没有专门的建议，按通用黑白负片起步"
        )
    }

    var filmStockTitle: String {
        selectedFilmStockProfile.map { L10n.text($0.name) }
            ?? selectedAssetRoll.flatMap { $0.filmStock.isEmpty ? nil : $0.filmStock }
            ?? L10n.text("选择胶片型号")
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
