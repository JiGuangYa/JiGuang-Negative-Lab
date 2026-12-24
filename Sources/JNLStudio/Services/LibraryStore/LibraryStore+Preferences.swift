import Foundation
import JNLCore

// MARK: - Preferences

package extension LibraryStore {
    /// Re-renders the large preview after the preview-quality preference changes.
    func previewQualityDidChange() {
        guard selectedAsset != nil else { return }
        Task { await renderSelectedPreview() }
    }

    func toggleClippingOverlay() {
        showsClippingOverlay.toggle()
        statusNotice = showsClippingOverlay
            ? StudioMessage("studio.clippingOn", L10n.catalogueTitle("studio.clippingOn", fallback: "溢出警告已开启：红色为高光，蓝色为暗部"))
            : StudioMessage("studio.clippingOff", L10n.catalogueTitle("studio.clippingOff", fallback: "溢出警告已关闭"))
    }

    func setCropGuide(_ guide: CropGuide) {
        cropGuide = guide
        platform.defaults.set(guide.rawValue, forKey: Self.cropGuideDefaultsKey)
        statusNotice = StudioMessage("studio.cropGuide", "裁剪参考线：%@", guide.title)
    }

    var libraryFolderURL: URL {
        storage.library.deletingLastPathComponent()
    }
}

package extension LibraryStore {
    var lastRAWPolicy: RAWOrientationPolicy {
        get {
            platform.defaults.string(forKey: RAWOrientationPolicy.defaultsKey)
                .flatMap(RAWOrientationPolicy.init(rawValue:)) ?? .camera
        }
        set { platform.defaults.set(newValue.rawValue, forKey: RAWOrientationPolicy.defaultsKey) }
    }
}

package extension CropGuide {
    var title: String {
        let fallback = switch self {
        case .thirds: "三分线"
        case .golden: "黄金比例"
        case .diagonal: "对角线"
        case .triangle: "三角"
        case .grid: "方格"
        case .center: "中心十字"
        case .none: "不显示"
        }
        return L10n.catalogueTitle("crop.guide." + rawValue, fallback: fallback)
    }
}

package extension PhotoScope {
    var title: String {
        let fallback = switch self {
        case .histogram: "直方图"
        case .waveform: "波形图"
        case .parade: "RGB 分量图"
        case .vectorscope: "矢量图"
        }
        return L10n.catalogueTitle("windows.scope." + rawValue, fallback: fallback)
    }
}
