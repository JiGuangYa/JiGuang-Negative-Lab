// Compiled in a temporary file alongside ImagePipeline.swift so the two
// engines can consume the same immutable float buffer, including P3 values
// outside the sRGB gamut. No changes to the shipping pipeline are needed.
import JNLRender

extension ImagePipeline {
    func decodeFixture(_ asset: FilmAsset) throws -> LinearImage {
        let decoded = try sourceImage(
            at: asset.url, rawSourceOrientation: asset.rawSourceOrientation, maxDimension: nil)
        let extent = decoded.image.extent.integral
        let w = Int(extent.width)
        let h = Int(extent.height)
        var pixels = [SIMD4<Float>](repeating: .zero, count: w * h)
        context.render(
            decoded.image, toBitmap: &pixels, rowBytes: w * 16, bounds: extent,
            format: .RGBAf, colorSpace: analysisColorSpace)
        return try LinearImage(width: w, height: h, pixels: pixels)
    }

    func reference(_ scenario: JNLRenderDigest.Scenario, _ request: RenderRequest) throws -> (
        CGImage, HistogramData?, CGImage?
    ) {
        defer { context.clearCaches() }
        let asset = scenario.asset
        let pixels = request.source
        let image = CIImage(
            bitmapData: pixels.pixels.withUnsafeBytes { Data($0) }, bytesPerRow: pixels.width * 16,
            size: CGSize(width: pixels.width, height: pixels.height), format: .RGBAf,
            colorSpace: analysisColorSpace)
        let decoded = DecodedSource(
            image: image, decodeClass: .renderedImageLinearV1,
            nativePixelWidth: pixels.width, nativePixelHeight: pixels.height)
        var source = try applyingFlatFieldIfCompatible(
            to: decoded, profile: scenario.flatFieldProfile, captureSignature: nil)
        if let crop = asset.sourceCrop, let rect = StudioGeometry.frameRect(crop, in: source.image.extent) {
            source.image = source.image.cropped(to: rect).transformed(
                by: .init(translationX: -rect.minX, y: -rect.minY))
        }
        let edge: CGFloat?
        switch request.target {
        case .preview(let n), .thumbnail(let n): edge = CGFloat(n)
        case .detail(let n, _): edge = CGFloat(n)
        case .export(let recipe): edge = recipe.maxLongEdge.map { CGFloat($0) }
        }
        let frame = try process(
            source, asset: asset, maxDimension: edge, colorLook: scenario.colorLook,
            forceAnalysis: request.forceAnalysis, rollDensityReference: request.rollReference)
        if let step = frame.missingStep { throw ImagePipelineError.missingRenderStep(step) }
        let result: CGImage
        var hist: HistogramData?
        var thumbnail: CGImage?
        switch request.target {
        case .preview:
            result = try makeCGImage(frame.image, maxDimension: edge)
            if case .preview = request.target {
                hist = histogram(from: CIImage(cgImage: result))
                thumbnail = try makeCGImage(CIImage(cgImage: result), maxDimension: 240)
            }
        case .thumbnail:
            result = try makeCGImage(
                mountedFilmEdgeIfNeeded(frame.image, asset: asset, maxDimension: edge, source: request.filmEdgeSource),
                maxDimension: nil
            )
        case .detail(let n, let region):
            let extent = frame.image.extent
            let aligned = frame.image.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
            let rect = region.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
            let target = rect.map { RenderedDetailRegion.limitedLongEdge(n, size: extent.size, rect: $0) } ?? n
            let output = scaledForPreview(aligned, maxDimension: target)
            let bounds = output.extent.integral
            let view =
                rect?.applying(.init(scaleX: bounds.width, y: bounds.height)).integral.intersection(bounds)
                ?? bounds
            let draw = CGRect(x: view.minX, y: bounds.maxY - view.maxY, width: view.width, height: view.height)
            if max(bounds.width, bounds.height) > RenderedDetailRegion.baseLimit {
                result = try drawDetailTiles(output, bounds: bounds, draw: draw)
            } else {
                result = try drawPreview(output, from: draw)
            }
        case .export(let recipe):
            let mounted = mountedFilmEdgeIfNeeded(frame.image, asset: asset, maxDimension: nil, source: request.filmEdgeSource)
            let resized = try sharpened(
                resizedForExport(mounted, recipe: recipe, captionLines: request.frameLines.count),
                for: recipe.sharpening)
            let output = recipe.frame.map {
                onSheet(resized, frame: $0, caption: request.frameLines, longEdge: recipe.maxLongEdge)
            } ?? resized
            guard
                let image = context.createCGImage(
                    output, from: output.extent,
                    format: recipe.bitDepth == .sixteen ? .RGBA16 : .RGBA8,
                    colorSpace: outputColorSpace(for: recipe.colorSpace), deferred: true)
            else { throw ImagePipelineError.renderFailed }
            result = image
        }
        return (result, hist, thumbnail)
    }
}
