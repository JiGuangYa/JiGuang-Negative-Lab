import Foundation
import JNLCore

package extension LibraryStore {
    /// Sample the developed picture just before this adjustment. Its own
    /// exposure (and any later look) must not move the range being picked.
    func maskPreview(for id: UUID, source: Bool) async throws -> StudioImage {
        guard var asset = selectedAsset, previewShowsSelectedPhoto,
              let index = asset.adjustments.resolvedLocalAdjustments.firstIndex(where: { $0.id == id })
        else { throw CancellationError() }
        asset.filmAnalysis = filmAnalysis
        let aspect = scanAspect(of: asset)
        let framing = asset.framing(aspect: aspect)
        let inverse = asset.displayMapper(aspect: aspect).matrices.toScan
        let entry = asset.adjustments.localAdjustments(on: framing.canvas)[index].clamped
        let pipeline = pipeline
        var input: StudioImage?
        if source || entry.parts.contains(where: { $0.kind == .color || $0.kind == .luminance }) {
            asset.adjustments.localAdjustments = Array(asset.adjustments.resolvedLocalAdjustments.prefix(index))
            asset.adjustments.colorGrading = nil
            asset.adjustments.colorLookID = nil
            asset.adjustments.monochrome = nil
            asset.adjustments.toneCurve = nil
            input = try await pipeline.thumbnail(for: asset, colorLook: nil, flatFieldProfile: flatFieldProfile(for: asset),
                                                 rollDensityReference: renderedRollDensityReference(for: asset), maxDimension: 512,
                                                 filmEdgeSource: filmEdgeSource(for: asset))
            if source, let input { return input }
        }
        try Task.checkCancellation()
        let size = previewImage?.size ?? CGSize(width: 1, height: 1)
        let task = Task.detached(priority: .userInitiated) { [input] in
            let raster = try input.map(pipeline.raster)
            let long = max(1, size.width, size.height)
            let width = raster?.width ?? max(1, Int(512 * size.width / long))
            let height = raster?.height ?? max(1, Int(512 * size.height / long))
            let canvas = framing.canvas, rect = framing.edited
            let ratio = canvas?.aspect ?? aspect
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                try Task.checkCancellation()
                let v = (Double(y) + 0.5) / Double(height)
                for x in 0..<width {
                    let u = (Double(x) + 0.5) / Double(width)
                    let w = inverse[6] * u + inverse[7] * v + inverse[8]
                    let scan = NormalizedPoint(x: (inverse[0] * u + inverse[1] * v + inverse[2]) / w,
                                               y: (inverse[3] * u + inverse[4] * v + inverse[5]) / w)
                    let p = canvas?.point(forScanPoint: scan) ?? scan
                    guard p.x >= rect.x, p.x <= rect.maxX, p.y >= rect.y, p.y <= rect.maxY else { continue }
                    let color = raster?.color(x, y) ?? RGBValue(red: 0, green: 0, blue: 0)
                    let weight = entry.weight(at: p, color: color, aspect: ratio)
                    let offset = (y * width + x) * 4
                    let value = UInt8(min(255, max(0, weight * 255)))
                    pixels[offset] = value
                    pixels[offset + 1] = value
                    pixels[offset + 2] = value
                }
            }
            guard let result = PrintRaster(width: width, height: height, rgba: pixels) else { throw ImagePipelineError.renderFailed }
            return try pipeline.image(result)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func sampleMask(at point: NormalizedPoint) async {
        guard let entry = selectedLocalAdjustment, let assetID = selectedAssetID else { return }
        let part = maskPartIndex
        guard let image = try? await maskPreview(for: entry.id, source: true),
              let raster = try? pipeline.raster(image), selectedAssetID == assetID, selectedLocalAdjustment == entry,
              spatialEditingMode == .radialMask, maskPartIndex == part else { return }
        let sample = raster.color(min(raster.width - 1, Int(point.x * Double(raster.width))),
                                  min(raster.height - 1, Int(point.y * Double(raster.height))))
        editMaskPart { $0.sample = sample }
    }
}

package extension MaskKind {
    var title: String {
        let fallback = switch self {
        case .radial: L10n.text("径向")
        case .linear: L10n.text("线性渐变")
        case .luminance: L10n.text("亮度范围")
        case .color: L10n.text("颜色范围")
        }
        return L10n.catalogueTitle("windows.mask." + rawValue, fallback: fallback)
    }
}
