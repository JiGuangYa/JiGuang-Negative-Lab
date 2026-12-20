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
        case .develop: "显影"
        case .color: "色彩"
        case .local: "局部"
        case .frame: "画幅"
        case .info: "信息"
        }
    }

}

package extension TonalRange {
    var title: String {
        switch self {
        case .shadows: "阴影"
        case .midtones: "中间调"
        case .highlights: "高光"
        }
    }

    var shortTitle: String {
        switch self {
        case .shadows: "阴影"
        case .midtones: "中调"
        case .highlights: "高光"
        }
    }
}

package extension LibraryStore {
    var inspectorEditingDisabled: Bool {
        isBatchRunning || selectedSection == .trash || selectedSourceMissing
    }

    var cropSummary: String {
        guard let crop = selectedAsset?.adjustments.crop, selectedCropIsEffective else { return "未裁剪" }
        return cropSizeLabel(for: crop)
    }

    var cropNote: String {
        guard let asset = selectedAsset, asset.isConverted else {
            return "一键去色罩后即可裁剪；裁剪框位于识别出的画幅内。"
        }
        if asset.adjustments.preserveSprockets {
            return "保留齿孔时，裁去的画面以边框色遮挡、片边与齿孔保留；关闭“保留齿孔”即输出裁剪后的画面。裁剪在拉直与梯形校正之后，导出一致。"
        }
        return "裁剪在拉直与梯形校正之后生效，导出与缩略图一致。按 R 进入裁剪，⏎ 完成，X 切换横竖。"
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
        let flipped = selectedAsset?.adjustments.isHorizontallyFlipped == true ? " · 已翻转" : ""
        let straighten = selectedAsset?.adjustments.resolvedStraightenDegrees ?? 0
        let fine = straighten == 0 ? "" : String(format: " %+.1f°", straighten)
        return "\(degrees)°\(fine)\(flipped)"
    }

    func analysisHealth(_ analysis: FilmAnalysis) -> String {
        if analysisIsReliable(analysis) { return "可靠 \(Int((analysis.confidence * 100).rounded()))%" }
        if analysis.confidence >= 0.18 { return "可用 \(Int((analysis.confidence * 100).rounded()))%" }
        return "安全回退"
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
            components.append("参考图 EXIF 方向 \(orientation)")
        }
        return components.isEmpty ? "未读取到拍摄装置元数据" : components.joined(separator: " · ")
    }

    func analysisIsReliable(_ analysis: FilmAnalysis) -> Bool { analysis.confidence >= 0.55 }
}

package extension LibraryStore {
    var batchConversionTitle: String {
        if hasMultipleSelection { return "批量去色罩所选 \(batchConversionCandidates.count) 张" }
        return selectedSection == .roll
            ? "批量去色罩本卷 \(batchConversionCandidates.count) 张"
            : "批量去色罩当前相簿 \(batchConversionCandidates.count) 张"
    }

    var exportQueueHelp: String {
        let pending = pendingExportCount
        let failed = failedExportCount
        if failed > 0 { return "导出队列：\(failed) 项失败（⇧⌘J）" }
        if pending > 0 { return "导出队列：\(pending) 项进行中（⇧⌘J）" }
        return "导出队列（⇧⌘J）"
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
