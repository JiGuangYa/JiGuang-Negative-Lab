import Foundation
import JNLCore

package enum ImagePipelineError: StudioMessageError {
    case unsupportedImage(URL)
    case renderFailed
    case negativeSize, negativeChanged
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

    package var errorDescription: String? { notice.text }

    package var notice: StudioMessage {
        switch self {
        case .unsupportedImage(let url): StudioMessage("studio.unsupported", "无法读取图像：%@", url.lastPathComponent)
        case .renderFailed: StudioMessage("studio.render", "图像渲染失败")
        case .negativeSize: StudioMessage("studio.negativeSize", "线性 DNG 的每边须在 22 至 64000 像素之间，文件须小于 4 GiB。请调整裁剪或尺寸。")
        case .negativeChanged: StudioMessage("studio.negativeChanged", "导出前后原片有变化。请检查原片，再重新加入导出队列。")
        case .whiteBalanceRequiresConversion: StudioMessage("studio.balanceFirst", "请先完成去色罩，再取样白平衡")
        case .invalidWhiteBalanceSample: StudioMessage("studio.badSample", "该区域过暗或已过曝，请选择有细节的中性区域")
        case .whiteBalanceSampleOutsideAperture: StudioMessage("studio.outside", "白平衡只能在主体画幅内取样")
        case .invalidDensityReferenceSample: StudioMessage("studio.badDensity", "该区域信号过低、过曝或无效，请改选均匀片基区域")
        case .incompatibleFlatFieldReference: StudioMessage("studio.incompatibleFlat", "平场图与当前胶卷不兼容，请核对图像类型、原始尺寸、相机、镜头、光圈和焦距。旧版 RAW 或已渲染图像还需核对方向标记。")
        case .invalidFlatFieldProfile: StudioMessage("studio.badFlat", "平场校正数据已损坏，请移除后重新导入参考图")
        case .flatFieldRendererUnavailable: StudioMessage("studio.noFlat", "当前设备无法初始化平场渲染器，请重新启动软件或关闭平场校正")
        case .flatFieldRenderFailed: StudioMessage("studio.flatRender", "平场校正渲染失败，未输出未经校正的替代图像")
        case .flatFieldSourceSetChanged: StudioMessage("studio.flatChanged", "验证平场时胶卷内容发生变化，请重新导入参考图")
        case .missingRenderStep(let step): StudioMessage("studio.missingRender", "无法应用%@，未导出缺少该步骤的替代图像；请重新启动软件", step)
        case .metadataWriteFailed: StudioMessage("studio.metadata", "图像已导出，但无法写入评分与胶片元数据")
        case .colorCheckerSampleInvalid: StudioMessage("studio.chartSignal", "色卡色块超出画面或信号无效，请把四个角对准色卡角上的色块中心")
        case .colorCheckerPreviewChanged: StudioMessage("studio.chartWait", "请等待完整预览后再校准")
        }
    }
}

package struct StudioFrame<Image: Sendable>: Sendable {
    package var image: Image
    package var thumbnail: Image
    package var histogram: HistogramData
    package var filmBase: FilmBaseColor
    package var analysis: FilmAnalysis?
    package var sourceIdentity: PreviewSourceIdentity?
    package var missingStep: String?
    package var analysisToSave: FilmAnalysis? { missingStep == nil ? analysis : nil }
    /// The picture crop the output was cut to (top-left, normalized to the
    /// corrected picture), so overlays can map through it.
    package var crop: NormalizedRect? = nil

    package init(
        image: Image,
        thumbnail: Image,
        histogram: HistogramData,
        filmBase: FilmBaseColor,
        analysis: FilmAnalysis? = nil,
        sourceIdentity: PreviewSourceIdentity? = nil,
        missingStep: String? = nil,
        crop: NormalizedRect? = nil
    ) {
        self.image = image
        self.thumbnail = thumbnail
        self.histogram = histogram
        self.filmBase = filmBase
        self.analysis = analysis
        self.sourceIdentity = sourceIdentity
        self.missingStep = missingStep
        self.crop = crop
    }
}

package struct StudioDetailRegion<Image: Sendable>: Sendable {
    package static var baseLimit: CGFloat { 4_096 }
    package let image: Image
    /// Top-left coordinates of the pixels actually drawn, relative to the full raster.
    package let rect: CGRect
    package let fullSize: CGSize
    /// Integral raster bounds can hide a fractional downsample.
    package let targetLongEdge: CGFloat
    package let sourceIdentity: PreviewSourceIdentity?

    // One RGBA8 overlay, at most 64 MiB. Leave room for rounding both
    // the scaled extent and the two region edges outward.
    package static var pixelBudget: CGFloat { 4_096 * 4_096 }
    // Full-resolution diagnostic references can exceed the 4096 px UI base.
    // Bound their RGBA8 destination to 256 MiB, including integral rounding.
    package static var fullPixelBudget: CGFloat { 64 * 1_024 * 1_024 }

    package static func limitedLongEdge(_ target: CGFloat, size: CGSize, rect: CGRect) -> CGFloat {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return 0 }
        let capped = min(longest, target)
        let scale = capped / longest
        let width = size.width * rect.size.width * scale
        let height = size.height * rect.size.height * scale
        let pixels = (width + 4) * (height + 4)
        guard pixels > pixelBudget else { return capped }
        // Solve (width * factor + 4) * (height * factor + 4) == budget.
        let sum = 2 * (width + height)
        let factor = (pixelBudget - 16) / (sqrt(sum * sum + width * height * (pixelBudget - 16)) + sum)
        return (capped * factor).rounded(.down)
    }

    package init(
        image: Image,
        rect: CGRect,
        fullSize: CGSize,
        targetLongEdge: CGFloat,
        sourceIdentity: PreviewSourceIdentity? = nil
    ) {
        self.image = image
        self.rect = rect
        self.fullSize = fullSize
        self.targetLongEdge = targetLongEdge
        self.sourceIdentity = sourceIdentity
    }
}

package struct StudioThumbnail<Image: Sendable>: Sendable {
    package var image: Image
    package var analysis: FilmAnalysis?
    package var missingStep: String?
    package var analysisToSave: FilmAnalysis? { missingStep == nil ? analysis : nil }

    package init(
        image: Image,
        analysis: FilmAnalysis? = nil,
        missingStep: String? = nil
    ) {
        self.image = image
        self.analysis = analysis
        self.missingStep = missingStep
    }
}

package struct StudioStripPreview<Image: Sendable>: Sendable {
    package var image: Image
    package var segmentation: FilmStripSegmentation
    package var rawCoordinates: [UUID: FilmStripRAWCoordinates]

    package init(
        image: Image,
        segmentation: FilmStripSegmentation,
        rawCoordinates: [UUID: FilmStripRAWCoordinates]
    ) {
        self.image = image
        self.segmentation = segmentation
        self.rawCoordinates = rawCoordinates
    }
}

/// The same original may back both old and sensor-coordinate frames in a roll.
package struct FlatFieldSource: Hashable, Sendable {
    package var url: URL
    package var rawSourceOrientation: RAWSourceOrientation?

    package init(_ asset: FilmAsset) {
        url = asset.url
        rawSourceOrientation = asset.rawSourceOrientation
    }
}
