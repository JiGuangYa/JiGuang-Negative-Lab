import Foundation
import JNLCore

enum ImagePipelineError: LocalizedError {
    case unsupportedImage(URL)
    case renderFailed
    case whiteBalanceRequiresConversion
    case invalidWhiteBalanceSample
    case whiteBalanceSampleOutsideAperture
    case invalidDensityReferenceSample
    case incompatibleFlatFieldReference
    case invalidFlatFieldProfile
    case flatFieldRendererUnavailable
    case flatFieldRenderFailed
    case flatFieldSourceSetChanged
    case missingRenderStep(String)
    case metadataWriteFailed
    case colorCheckerSampleInvalid
    case colorCheckerPreviewChanged

    var errorDescription: String? {
        switch self {
        case .unsupportedImage(let url): "无法读取图像：\(url.lastPathComponent)"
        case .renderFailed: "图像渲染失败"
        case .whiteBalanceRequiresConversion: "请先完成一键去色罩，再取样白平衡"
        case .invalidWhiteBalanceSample: "该区域过暗或已过曝，请选择有细节的中性区域"
        case .whiteBalanceSampleOutsideAperture: "白平衡只能在主体画幅内取样"
        case .invalidDensityReferenceSample: "该区域信号过低、过曝或无效，请改选均匀片基区域"
        case .incompatibleFlatFieldReference: "平场图与当前胶卷不兼容，请核对图像类型、原始尺寸、相机、镜头、光圈和焦距。旧版 RAW 或已渲染图像还需核对方向标记。"
        case .invalidFlatFieldProfile: "平场校正数据已损坏，请移除后重新导入参考图"
        case .flatFieldRendererUnavailable: "当前设备无法初始化平场渲染器，请重新启动软件或关闭平场校正"
        case .flatFieldRenderFailed: "平场校正渲染失败，未输出未经校正的替代图像"
        case .flatFieldSourceSetChanged: "验证平场时胶卷内容发生变化，请重新导入参考图"
        case .missingRenderStep(let step): "无法应用\(step)，未导出缺少该步骤的替代图像；请重新启动软件"
        case .metadataWriteFailed: "图像已导出，但无法写入评分与胶片元数据"
        case .colorCheckerSampleInvalid: "色卡色块超出画面或信号无效，请把四个角对准色卡角上的色块中心"
        case .colorCheckerPreviewChanged: "请等待完整预览后再校准"
        }
    }
}

struct StudioFrame<Image: Sendable>: Sendable {
    var image: Image
    var thumbnail: Image
    var histogram: HistogramData
    var filmBase: FilmBaseColor
    var analysis: FilmAnalysis?
    var sourceIdentity: PreviewSourceIdentity?
    var missingStep: String?
    var analysisToSave: FilmAnalysis? { missingStep == nil ? analysis : nil }
    /// The picture crop the output was cut to (top-left, normalized to the
    /// corrected picture), so overlays can map through it.
    var crop: NormalizedRect? = nil
}

struct StudioDetailRegion<Image: Sendable>: Sendable {
    static var baseLimit: CGFloat { 4_096 }
    let image: Image
    /// Top-left coordinates of the pixels actually drawn, relative to the full raster.
    let rect: CGRect
    let fullSize: CGSize
    /// Integral raster bounds can hide a fractional downsample.
    let targetLongEdge: CGFloat
    let sourceIdentity: PreviewSourceIdentity?

    // One RGBA8 overlay, at most 64 MiB. Leave room for rounding both
    // the scaled extent and the two region edges outward.
    static var pixelBudget: CGFloat { 4_096 * 4_096 }
    // Full-resolution diagnostic references can exceed the 4096 px UI base.
    // Bound their RGBA8 destination to 256 MiB, including integral rounding.
    static var fullPixelBudget: CGFloat { 64 * 1_024 * 1_024 }

    static func limitedLongEdge(_ target: CGFloat, size: CGSize, rect: CGRect) -> CGFloat {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return 0 }
        let capped = min(longest, target)
        let scale = capped / longest
        let width = size.width * rect.width * scale
        let height = size.height * rect.height * scale
        let pixels = (width + 4) * (height + 4)
        guard pixels > pixelBudget else { return capped }
        // Solve (width * factor + 4) * (height * factor + 4) == budget.
        let sum = 2 * (width + height)
        let factor = (pixelBudget - 16) / (sqrt(sum * sum + width * height * (pixelBudget - 16)) + sum)
        return (capped * factor).rounded(.down)
    }
}

/// Dust found by `ImagePipeline.detectDust`, with sources already chosen.
/// Infrared finds are applied; visible-light finds are proposals.
struct DustDetectionResult: Sendable {
    var spots: [HealSpot]
    var channel: DustDetectionChannel
    /// The file has an infrared channel, but it shows the picture (silver
    /// black-and-white film), so the visible-light search was used.
    var infraredShowsPicture = false
}

struct StudioThumbnail<Image: Sendable>: Sendable {
    var image: Image
    var analysis: FilmAnalysis?
    var missingStep: String?
    var analysisToSave: FilmAnalysis? { missingStep == nil ? analysis : nil }
}

struct StudioStripPreview<Image: Sendable>: Sendable {
    var image: Image
    var segmentation: FilmStripSegmentation
    var rawCoordinates: [UUID: FilmStripRAWCoordinates]
}

/// The same original may back both old and sensor-coordinate frames in a roll.
struct FlatFieldSource: Hashable, Sendable {
    var url: URL
    var rawSourceOrientation: RAWSourceOrientation?

    init(_ asset: FilmAsset) {
        url = asset.url
        rawSourceOrientation = asset.rawSourceOrientation
    }
}
