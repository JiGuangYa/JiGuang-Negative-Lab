import Foundation
import JNLCore

// MARK: - Tone curve

package extension LibraryStore {
    /// What the editor shows. A photo without curves has four straight lines.
    var toneCurve: ToneCurve { selectedAsset?.adjustments.toneCurve ?? ToneCurve() }

    /// Channel curves would tint a black-and-white picture.
    var curveChannels: [CurveChannel] {
        selectedAsset?.adjustments.rendered.activeMonochrome == nil ? CurveChannel.allCases : [.master]
    }

    var canResetToneCurve: Bool { !toneCurve.isNeutral && !inspectorEditingDisabled }

    func setCurvePoints(_ points: [CurvePoint], channel: CurveChannel, coalescing key: String? = nil) {
        var curve = toneCurve
        curve[channel] = points
        setToneCurve(curve, coalescing: key ?? (activeDragID == nil ? nil : channel.rawValue))
    }

    /// A straight line is not stored, so resetting leaves no trace.
    func setToneCurve(_ curve: ToneCurve, coalescing key: String? = nil) {
        let curve = curve.normalized
        guard let selectedAssetID, curve != toneCurve else { return }
        guard registerUndo("色调曲线", coalescing: key.map { "curve|\($0)|\(selectedAssetID)" }) else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.toneCurve = curve == ToneCurve() ? nil : curve
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    func applyCurveStyle(_ style: CurveStyle) { setCurvePoints(style.points, channel: .master) }

    func resetToneCurve() { setToneCurve(ToneCurve()) }
}

package extension CurveChannel {
    var title: String {
        switch self {
        case .master: "RGB"
        case .red: "红"
        case .green: "绿"
        case .blue: "蓝"
        }
    }
}

package extension CurveStyle {
    var title: String {
        switch self {
        case .linear: "线性"
        case .soft: "柔和反差"
        case .strong: "强反差"
        case .faded: "褪色相纸"
        case .bright: "提亮中间调"
        }
    }
}
