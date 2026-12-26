import Foundation
import JNLCore

/// Freeze the input and the starting curve for the whole drag.
package struct CurveTarget: Codable, Sendable {
    package let points: [CurvePoint]
    package let index: Int

    package init(color: RGBValue, channel: CurveChannel, curve: ToneCurve) {
        let x: Double
        switch channel {
        case .master:
            let y = ToneZone.luminance(color)
            x = y <= 0.0031308 ? 12.92 * y : 1.055 * pow(y, 1 / 2.4) - 0.055
        case .red: x = color.red
        case .green: x = color.green
        case .blue: x = color.blue
        }
        let start = ToneCurve.normalized(curve[channel])
        if let added = ToneCurve.inserting(at: x, in: start) {
            points = added.points
            index = added.index
        } else {
            points = start
            index = start.indices.min { abs(start[$0].x - x) < abs(start[$1].x - x) } ?? 0
        }
    }

    package func moving(by delta: Double) -> [CurvePoint] {
        let p = points[index]
        return ToneCurve.moving(index, to: CurvePoint(p.x, p.y + delta), in: points)
    }
}

// MARK: - Tone curve

package extension LibraryStore {
    /// Render to the input of the selected curve. Channel curves precede
    /// master, and paper toning follows both. Sample like the densitometer.
    func curveTarget(at point: NormalizedPoint, channel: CurveChannel) async -> CurveTarget? {
        guard var asset = selectedAsset, curveChannels.contains(channel), !inspectorEditingDisabled,
              (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        let original = asset.adjustments
        let curve = toneCurve
        if channel == .master { asset.adjustments.toneCurve?.master = ToneCurve.line }
        else { asset.adjustments.toneCurve = nil }
        asset.adjustments.monochrome?.toning = .none
        asset.adjustments.monochrome?.paperWarmth = 0
        let engine = pipeline
        guard let frame = try? await engine.preview(
            for: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
            rollDensityReference: renderedRollDensityReference(for: asset),
            maxDimension: PreviewQuality.current(in: platform.defaults).maxDimension, forceAnalysis: false
        ), frame.missingStep == nil else { return nil }
        let color = await Task.detached(priority: .userInitiated) { () -> RGBValue? in
            guard let raster = try? engine.raster(frame.image) else { return nil }
            return DensityReading.color(of: raster, at: point)
        }.value
        guard selectedAssetID == asset.id, selectedAsset?.adjustments == original, let color else { return nil }
        return CurveTarget(color: color, channel: channel, curve: curve)
    }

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
        guard registerUndo("色调曲线", coalescing: key.map { "curve|\($0)|\(selectedAssetID)" }, changing: photoInView) else { return }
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
        case .red: L10n.text("红")
        case .green: L10n.text("绿")
        case .blue: L10n.text("蓝")
        }
    }
}

package extension CurveStyle {
    var title: String {
        switch self {
        case .linear: L10n.text("线性")
        case .soft: L10n.text("柔和反差")
        case .strong: L10n.text("强反差")
        case .faded: L10n.text("褪色相纸")
        case .bright: L10n.text("提亮中间调")
        }
    }
}
