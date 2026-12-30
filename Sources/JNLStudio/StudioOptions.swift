import Foundation
import JNLCore

/// Option order is part of the UI contract. Keep schema-owned choices tied
/// to the corresponding JNLCore catalogues.
package enum StudioOptions {
    package static let cropRatios = CropAspectPreset.allCases
    package static let paperRatios = cropRatios.filter { $0.gate == nil }
    package static let exportPictures = OutputPicture.allCases
    package static let formats = ExportFileFormat.allCases
    package static let bitDepths = ExportBitDepth.allCases
    package static let avifBitDepths = [8, 10]
    package static let colorSpaces = ExportColorSpace.allCases
    package static let longEdges = ExportRecipe.longEdgePresets
    package static let printUnits = PrintLengthUnit.allCases
    package static let printResolutions = ExportPrintSize.resolutions
    package static let namingTokens = ExportFilenameTemplate.tokens
    package static let sharpeningTargets = SharpeningTarget.allCases
    package static let sharpeningStrengths = SharpeningStrength.allCases
    package static let sameNamePolicies = SameNamePolicy.allCases
    package static let frameShapes = FrameShape.allCases
    package static let frameMattes = FrameMatte.allCases
    package static let frameCaptions = FrameCaptionField.allCases
    package static let frameMargin = ExportFrame.marginRange
    package static let frameMarginStep = 0.01
    package static let printFits = PrintFit.allCases
    package static let contactSheetLayouts = ContactSheetLayout.allCases
    package static let contactSheetSizes = ContactSheetSize.allCases
    package static let contactSheetPapers = ContactSheetPaper.allCases
    package static let contactSheetFormats = ContactSheetFormat.allCases
    package static let contactSheetAnnotations = ContactSheetAnnotation.allCases
    package static let contactSheetResolutions = ContactSheetRecipe.resolutions
    package static let webAlbumStyles = WebAlbumStyle.allCases
    package static let webAlbumPackagings = WebAlbumPackaging.allCases
    package static let webAlbumLongEdges = WebAlbumRecipe.longEdges
    package static let webAlbumCaptions = WebAlbumCaption.allCases
    package static let quality = 0.5...1
    package static let qualityStep = 0.01
    package static let sortOrders = AssetSortOrder.allCases
    package static let developmentStates = DevelopmentStateFilter.allCases
    package static let colorLabels = FilmColorLabel.allCases
    package static let ratings = 0...5
    package static let minimumRatings = 1...5
    package static let borderTones = BorderTone.allCases
    package static let conversionMethods = NegativeConversionMethod.allCases
    package static let tonalRanges = TonalRange.allCases
    package static let curveChannels = CurveChannel.allCases
    package static let curveStyles = CurveStyle.allCases
    package static let monochromeFilters = MonochromeFilter.allCases
    package static let monochromeTonings = MonochromeToning.allCases
    package static let orientationPolicies = RAWOrientationPolicy.allCases
    package static let filmStocks = FilmStockProfileCatalog.builtIn
    package static let builtInPresets = DevelopmentPresetCatalog.builtIn
    package static let presetKeys = Dictionary(uniqueKeysWithValues: zip(
        builtInPresets.map(\.id), ["studio.smooth", "studio.sun", "studio.portrait", "studio.street", "studio.scan"]
    ))
    package static let stripFormats = Dictionary(uniqueKeysWithValues: zip(
        FilmStripTemplateCatalog.builtIn.map(\.id), ["35mm", "35mm", "120"]
    ))
    package static let stripTemplates = FilmStripTemplateCatalog.builtIn
    package static let stripEdges = 0.0...1.0
    package static let stripEdgeStep = 0.001
    package static let stripCounts = 2...24
    package static let stripInsets = 0.0...0.18
    package static let stripCrossInsets = 0.0...0.16
    package static let stripGaps = 0.0...0.08
}

package extension ExportRecipe {
    var usesJPEGQuality: Bool { format == .jpeg }
    var usesAVIFQuality: Bool { format == .avif }
    var usesQuality: Bool { usesJPEGQuality || usesAVIFQuality }
    var allowsDepthSelection: Bool { format != .jpeg }
    var allowsAVIFDepthSelection: Bool { format == .avif }
    var qualityText: String { "\(Int((jpegQuality * 100).rounded()))%" }

    var editableTemplate: String {
        get { filenameTemplate ?? "" }
        set { filenameTemplate = newValue.isEmpty ? nil : newValue }
    }

    mutating func appendToken(_ key: String) {
        guard StudioOptions.namingTokens.contains(where: { $0.key == key }) else { return }
        let current = editableTemplate
        let separator = current.isEmpty || current.hasSuffix("-") || current.hasSuffix("_") ? "" : "-"
        filenameTemplate = current + separator + "{\(key)}"
    }

    mutating func applyFormatConstraints() {
        if !allowsDepthSelection { bitDepth = .eight }
    }
}

package extension LibraryStore {
    var canEnqueueExportDraft: Bool { exportDestinationFolder != nil && exportDraftFileCount > 0 && exportPreflight?.writesNothing != true }

    func terminationPrompt() -> StudioPrompt? {
        guard flushPendingSave() else {
            return .init(
                kind: .quitWithoutSaving, title: StudioMessage("studio.quitFailed", "部分修改未能保存"),
                message: StudioMessage("studio.quitFailedMessage", "仍要退出可能丢失对图库、显影预设、LUT 目录或分帧模板的修改。导出队列中的新任务可能丢失，已取消或完成的任务也可能再次导出。原片不受影响。建议取消退出，检查磁盘空间和文件夹写入权限后再试。"),
                accept: StudioMessage("studio.quit", "仍要退出"), warning: true
            )
        }
        guard isLibraryWriteProtected, hasUnsavedReadOnlyChanges else { return nil }
        return .init(
            kind: .quitReadOnly, title: StudioMessage("studio.quitReadOnly", "图库处于只读状态"),
            message: libraryWriter.lockNotice ?? StudioMessage("studio.quitReadOnlyMessage", "原图库文件无法读取，本次会话中的导入和修改不会保存。可以先“恢复图库…”从备份恢复或开始新图库。"),
            accept: StudioMessage("studio.quit", "仍要退出"), warning: true
        )
    }
}

package extension AdjustmentSyncGroups {
    var title: String {
        switch self {
        case .negativeConversion: L10n.text("负片转换")
        case .tone: L10n.text("影调")
        case .toneCurve: L10n.text("色调曲线")
        case .chromaNoiseReduction: L10n.text("彩噪抑制")
        case .whiteBalance: L10n.text("白平衡")
        case .monochrome: L10n.text("黑白与暗房调色")
        case .colorGrading: L10n.text("三向调色")
        case .colorLook: "3D LUT"
        case .skinProtection: L10n.text("肤色保护")
        case .sprocketBorder: L10n.text("齿孔与边框")
        case .localAdjustments: L10n.text("径向蒙版")
        case .orientation: L10n.text("方向、拉直与梯形")
        case .crop: L10n.text("裁剪")
        case .healSpots: L10n.text("除尘点")
        default: L10n.text("显影设置")
        }
    }

    var detail: String {
        switch self {
        case .negativeConversion: L10n.text("显影方法、伽马、饱和度、相纸响应与 Dmin/Dmax 参考值（不含取样点位置）")
        case .tone: L10n.text("曝光、对比度、高光、阴影、白色与黑色色阶")
        case .toneCurve: L10n.text("RGB 曲线与红、绿、蓝单色曲线")
        case .chromaNoiseReduction: L10n.text("在保持明暗不变的情况下抑制薄部彩色颗粒")
        case .whiteBalance: L10n.text("色温与色调滑杆")
        case .monochrome: L10n.text("黑白开关、镜头滤镜、相纸号数、暗房调色与纸基色温")
        case .colorGrading: L10n.text("阴影、中间调与高光色轮")
        case .colorLook: L10n.text("所引用的 Cube LUT，或无 LUT")
        case .skinProtection: L10n.text("自动肤色保护强度")
        case .sprocketBorder: L10n.text("是否保留齿孔及边框底色")
        case .localAdjustments: L10n.text("按相对位置复制；仅适合构图一致的画格")
        case .orientation: L10n.text("90° 旋转、水平翻转、拉直角度与梯形校正")
        case .crop: L10n.text("裁剪比例与裁剪框；按相同画面内容对应方向")
        case .healSpots: L10n.text("同一位置的除尘点；只适合传感器或灯箱上固定不动的灰尘")
        default: ""
        }
    }
}

package extension ExportFileFormat {
    var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .tiff: "TIFF"
        case .avif: "AVIF"
        }
    }
}

package extension ExportBitDepth {
    var title: String { "\(rawValue)-bit" }
}

package extension ExportColorSpace {
    var title: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .adobeRGB1998: "Adobe RGB (1998)"
        }
    }
}

/// Presentation choices are separate from the two legacy stored enums.
package enum OutputPicture: String, CaseIterable, Sendable {
    case finished, flatMaster, linearDNG
}

package extension ExportRecipe {
    var outputPicture: OutputPicture {
        get { isLinearDNG ? .linearDNG : isFlatMaster ? .flatMaster : .finished }
        set {
            linearDNG = newValue == .linearDNG ? true : nil
            picture = newValue == .flatMaster ? .flatMaster : nil
        }
    }

    var summary: String { summary(resolved: false) }

    func summary(resolved: Bool) -> String {
        let depth = format == .tiff ? " · \(bitDepth.rawValue)-bit" : format == .avif ? " · \(resolvedAVIFBitDepth)-bit" : ""
        let size = normalized.printSize.map { " · " + $0.title } ?? normalized.maxLongEdge.map { L10n.text(" · 长边 %@ px", $0) } ?? ""
        if isLinearDNG {
            return L10n.catalogueTitle("windows.export.linearDNG", fallback: "线性负片 DNG") + " · 16-bit" + size
        }
        if isFlatMaster {
            return L10n.catalogueTitle("windows.export.flatMaster", fallback: "平光母片") + " · TIFF · 16-bit" + size
        }
        let sheet = frame.map { " · \($0.shape.title)\($0.matte.title)" } ?? ""
        let sharp = sharpening.map { L10n.text(" · %@锐化", $0.target.title) } ?? ""
        let gray = grayscale == true ? " · " + L10n.catalogueTitle("export.grayAuto", fallback: "自动灰度") : ""
        let profile = resolved && grayscale == true ? L10n.catalogueTitle("export.gray", fallback: "灰度") : colorSpace.title + gray
        return "\(format.title)\(depth) · \(profile)\(size)\(sharp)\(sheet)"
    }
}

package extension PrintLengthUnit {
    var title: String {
        self == .centimetres ? L10n.catalogueTitle("windows.unit.centimetres", fallback: "厘米")
            : L10n.catalogueTitle("windows.unit.inches", fallback: "英寸")
    }
    /// The same in every language, for names of plans and summaries.
    var symbol: String { self == .centimetres ? "cm" : "in" }
}

package extension ExportPrintSize {
    /// "30 × 20 cm 300 dpi"
    var title: String { "\(Self.text(longSide)) × \(Self.text(shortSide)) \(unit.symbol) \(pixelsPerInch) dpi" }

    /// Without the zeros nobody writes.
    static func text(_ side: Double) -> String {
        let value = (side * 100).rounded() / 100
        return value == value.rounded() ? "\(Int(value))" : "\(value)"
    }
}

package extension PrinterPaper {
    /// "A4", or the size of a paper without a common name.
    var title: String {
        let named: [(String, Double, Double)] = [("A3", 297, 420), ("A4", 210, 297), ("A5", 148, 210), ("A6", 105, 148),
                                                 ("Letter", 215.9, 279.4), ("Legal", 215.9, 355.6), ("Tabloid", 279.4, 431.8)]
        let short = min(width, height), long = max(width, height)
        return named.first { abs($0.1 - short) < 1.5 && abs($0.2 - long) < 1.5 }?.0
            ?? "\(Int(width.rounded())) × \(Int(height.rounded())) mm"
    }
}

package extension ExportPrintCheck {
    /// What the line below the paper size says.
    func text(photos: Int) -> String {
        let size = "\(width) × \(height) px"
        guard tooSmall > 0 else {
            return photos == 1 ? size : L10n.catalogueTitle("windows.export.print.fits", fallback: "每张都够用，最小的一张 %@")
                .replacingOccurrences(of: "%@", with: size)
        }
        let format = photos == 1
            ? L10n.catalogueTitle("windows.export.print.short", fallback: "%@，原片只够 %@ dpi，不会放大")
            : L10n.catalogueTitle("windows.export.print.shortSome", fallback: "%@ 张像素不够，不会放大；最小的一张 %@，只够 %@ dpi")
        let values = photos == 1 ? [size, "\(pixelsPerInch)"] : ["\(tooSmall)", size, "\(pixelsPerInch)"]
        return values.reduce(format) { text, value in
            text.range(of: "%@").map { text.replacingCharacters(in: $0, with: value) } ?? text
        }
    }
}

package extension SharpeningTarget {
    var title: String {
        switch self {
        case .screen: L10n.text("屏幕")
        case .glossy: L10n.text("光面相纸")
        case .matte: L10n.text("绒面相纸")
        }
    }
}

package extension SharpeningStrength {
    var title: String {
        switch self {
        case .low: L10n.text("轻")
        case .standard: L10n.text("标准")
        case .high: L10n.text("强")
        }
    }
}

package extension FrameMatte {
    var title: String {
        switch self {
        case .white: L10n.text("纯白")
        case .warmWhite: L10n.text("暖白")
        case .charcoal: L10n.text("炭黑")
        }
    }
}

package extension FrameShape {
    var title: String {
        switch self {
        case .border: L10n.text("等宽边")
        case .portrait: "4:5"
        case .square: "1:1"
        case .instant: L10n.text("拍立得")
        }
    }
}

package extension FrameCaptionField {
    var title: String {
        switch self {
        case .stock: L10n.text("胶片型号")
        case .camera: L10n.text("胶片机身")
        case .lens: L10n.text("镜头")
        case .exposure: L10n.text("光圈快门")
        case .date: L10n.text("拍摄日期")
        case .number: L10n.text("帧号")
        }
    }
}

package extension ContactSheetLayout {
    var title: String {
        switch self {
        case .fiveBySeven: "35mm · 5×7"
        case .sixBySix: "35mm · 6×6"
        case .medium: "120 · 3×4"
        }
    }
}

package extension ContactSheetSize {
    var title: String {
        switch self {
        case .a4: "A4"
        case .eightByTen: L10n.text("8×10 英寸")
        }
    }
}

package extension ContactSheetPaper {
    var title: String {
        switch self {
        case .black: L10n.text("黑色相纸")
        case .white: L10n.text("白色相纸")
        }
    }
}

package extension ContactSheetFormat {
    var title: String { rawValue.uppercased() }
}

package extension ContactSheetAnnotation {
    var title: String {
        switch self {
        case .number: L10n.text("帧号")
        case .stock: L10n.text("胶片型号")
        case .date: L10n.text("拍摄日期")
        case .filename: L10n.text("文件名")
        }
    }
}

package extension WebAlbumStyle {
    var title: String {
        let fallback = switch self {
        case .dark: L10n.text("暗房黑")
        case .light: L10n.text("展墙白")
        case .system: L10n.text("跟随访客设备")
        }
        return L10n.catalogueTitle("webStyle." + rawValue, fallback: fallback)
    }
}

package extension WebAlbumPackaging {
    var title: String {
        L10n.catalogueTitle("webPackaging." + rawValue, fallback: self == .folder ? "文件夹" : "单个文件")
    }
}

package extension WebAlbumCaption {
    var title: String {
        let fallback = switch self {
        case .number: L10n.text("帧号")
        case .exposure: L10n.text("光圈快门")
        case .lens: L10n.text("镜头")
        case .place: L10n.text("地点")
        case .date: L10n.text("拍摄日期")
        case .note: L10n.text("备注")
        case .filename: L10n.text("文件名")
        }
        return L10n.catalogueTitle("webCaption." + rawValue, fallback: fallback)
    }
}

package extension MonochromeFilter {
    var title: String {
        switch self {
        case .none: L10n.text("无")
        case .yellow: L10n.text("黄")
        case .orange: L10n.text("橙")
        case .red: L10n.text("红")
        case .green: L10n.text("绿")
        }
    }

    /// What the filter does to a scene, in the words of the filter tins.
    var detail: String {
        switch self {
        case .none: L10n.text("全色片的自然亮度关系")
        case .yellow: L10n.text("蓝天略压暗，云层更清楚")
        case .orange: L10n.text("天空更深，肤色更亮，斑点减淡")
        case .red: L10n.text("蓝天接近黑色，反差最强")
        case .green: L10n.text("植物更亮，肤色更实")
        }
    }
}

package extension MonochromeToning {
    var title: String {
        switch self {
        case .none: L10n.text("不调色")
        case .selenium: L10n.text("硒调")
        case .sepia: L10n.text("棕褐调")
        case .cold: L10n.text("冷调")
        }
    }

    var detail: String {
        switch self {
        case .none: L10n.text("保持中性灰")
        case .selenium: L10n.text("从暗部开始偏紫褐，最深的黑更沉")
        case .sepia: L10n.text("从高光开始变成暖棕，暗部仍接近黑")
        case .cold: L10n.text("冷调相纸显影液的蓝黑色")
        }
    }
}
