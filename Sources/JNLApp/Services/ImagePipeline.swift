import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import JNLCore
import Metal
import UniformTypeIdentifiers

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
    case metadataWriteFailed
    case colorCheckerSampleInvalid

    var errorDescription: String? {
        switch self {
        case .unsupportedImage(let url): "无法读取图像：\(url.lastPathComponent)"
        case .renderFailed: "图像渲染失败"
        case .whiteBalanceRequiresConversion: "请先完成一键去色罩，再取样白平衡"
        case .invalidWhiteBalanceSample: "该区域过暗或已过曝，请选择有细节的中性区域"
        case .whiteBalanceSampleOutsideAperture: "白平衡只能在主体画幅内取样"
        case .invalidDensityReferenceSample: "该区域信号过低、过曝或无效，请改选均匀片基区域"
        case .incompatibleFlatFieldReference: "平场图与当前胶卷的 RAW/已渲染类型、原始尺寸、相机、镜头、光圈、焦距或画面方向不一致"
        case .invalidFlatFieldProfile: "平场校正数据已损坏，请移除后重新导入参考图"
        case .flatFieldRendererUnavailable: "当前设备无法初始化平场渲染器，请重新启动软件或关闭平场校正"
        case .flatFieldRenderFailed: "平场校正渲染失败，未输出未经校正的替代图像"
        case .flatFieldSourceSetChanged: "验证平场时胶卷内容发生变化，请重新导入参考图"
        case .metadataWriteFailed: "图像已导出，但无法写入评分与胶片元数据"
        case .colorCheckerSampleInvalid: "色卡色块超出画面或信号无效，请把四个角对准色卡角上的色块中心"
        }
    }
}

struct RenderedFrame: @unchecked Sendable {
    var image: CGImage
    var thumbnail: CGImage
    var histogram: HistogramData
    var filmBase: FilmBaseColor
    var analysis: FilmAnalysis?
}

struct RenderedThumbnail: @unchecked Sendable {
    var image: CGImage
    var analysis: FilmAnalysis?
}

struct FilmStripAnalysisPreview: @unchecked Sendable {
    var image: CGImage
    var segmentation: FilmStripSegmentation
}

private struct NegativeProfile: Sendable {
    var low: SIMD3<Double>
    var high: SIMD3<Double>
    var channelGamma: SIMD3<Double>
    var filmBase: FilmBaseColor

    init(analysis: FilmAnalysis) {
        low = SIMD3(analysis.low.red, analysis.low.green, analysis.low.blue)
        high = SIMD3(analysis.high.red, analysis.high.green, analysis.high.blue)
        channelGamma = SIMD3(
            analysis.channelGamma.red,
            analysis.channelGamma.green,
            analysis.channelGamma.blue
        )
        filmBase = analysis.filmBase
    }
}

private struct PreparedSource {
    var image: CIImage
    var flatFieldRevision: UUID?
}

private struct DecodedSource {
    var image: CIImage
    var decodeClass: FlatFieldDecodeClass
    /// Full-resolution dimensions after the decoder's EXIF orientation.
    var nativePixelWidth: Int
    var nativePixelHeight: Int
}

actor ImagePipeline {
    static let supportedExtensions: Set<String> = [
        "nef", "nrw", "cr2", "cr3", "arw", "dng", "raf", "rw2", "orf", "pef",
        "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp"
    ]

    private static let rawExtensions: Set<String> = [
        "nef", "nrw", "cr2", "cr3", "arw", "dng", "raf", "rw2", "orf", "pef"
    ]

    private let context: CIContext
    private let displayColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    private let analysisColorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!
    private let samplingColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let negativeKernel: CIColorKernel?
    private let gradingKernel: CIColorKernel?
    private let whiteBalanceKernel: CIColorKernel?
    private let localToneKernel: CIColorKernel?
    private let skinProtectionKernel: CIColorKernel?
    private let filmEdgeKernel: CIColorKernel?
    private let flatFieldKernel: CIColorKernel?

    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(
                mtlDevice: device,
                options: [
                    .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB) as Any,
                    .outputColorSpace: CGColorSpace(name: CGColorSpace.displayP3) as Any,
                    // Interactive RAW edits rebuild the graph frequently. Do
                    // not retain every intermediate Metal texture between
                    // frames; this keeps long editing sessions bounded.
                    .cacheIntermediates: false
                ]
            )
        } else {
            context = CIContext(options: [
                .useSoftwareRenderer: false,
                .cacheIntermediates: false
            ])
        }

        negativeKernel = CIColorKernel(source: Self.negativeKernelSource)
        gradingKernel = CIColorKernel(source: Self.gradingKernelSource)
        whiteBalanceKernel = CIColorKernel(source: Self.whiteBalanceKernelSource)
        localToneKernel = CIColorKernel(source: Self.localToneKernelSource)
        skinProtectionKernel = CIColorKernel(source: Self.skinProtectionKernelSource)
        filmEdgeKernel = CIColorKernel(source: Self.filmEdgeKernelSource)
        flatFieldKernel = CIColorKernel(source: Self.flatFieldKernelSource)
    }

    func thumbnail(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat = 240
    ) throws -> CGImage {
        try thumbnailFrame(
            for: asset,
            colorLook: colorLook,
            flatFieldProfile: flatFieldProfile,
            rollDensityReference: rollDensityReference,
            maxDimension: maxDimension
        ).image
    }

    func thumbnailFrame(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat = 240
    ) throws -> RenderedThumbnail {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        try Task.checkCancellation()
        let rendered = process(
            source.image,
            asset: asset,
            colorLook: colorLook,
            sourceFlatFieldRevision: source.flatFieldRevision,
            rollDensityReference: rollDensityReference
        )
        let image = try makeCGImage(rendered.image, maxDimension: maxDimension)
        try Task.checkCancellation()
        return RenderedThumbnail(
            image: image,
            analysis: rendered.analysis
        )
    }

    func preview(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat = 1_800,
        forceAnalysis: Bool = false
    ) throws -> RenderedFrame {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        try Task.checkCancellation()
        let rendered = process(
            source.image,
            asset: asset,
            colorLook: colorLook,
            forceAnalysis: forceAnalysis,
            sourceFlatFieldRevision: source.flatFieldRevision,
            rollDensityReference: rollDensityReference
        )
        let image = try makeCGImage(rendered.image, maxDimension: maxDimension)
        try Task.checkCancellation()
        // Build follow-up products from the materialized preview instead of
        // evaluating the full RAW + local-adjustment graph a second time.
        let materialized = CIImage(cgImage: image)
        let thumbnail = try makeCGImage(materialized, maxDimension: 240)
        let histogram = histogram(from: materialized)
        try Task.checkCancellation()
        return RenderedFrame(
            image: image,
            thumbnail: thumbnail,
            histogram: histogram,
            filmBase: rendered.analysis?.filmBase ?? .fallback,
            analysis: rendered.analysis
        )
    }

    /// A higher-resolution render of the current preview for zoomed
    /// inspection. It reuses the stored film analysis (never re-analyses)
    /// and skips the thumbnail and histogram the regular preview produces.
    func detailPreview(
        for asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        maxDimension: CGFloat
    ) throws -> CGImage {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        try Task.checkCancellation()
        let rendered = process(
            source.image,
            asset: asset,
            colorLook: colorLook,
            sourceFlatFieldRevision: source.flatFieldRevision,
            rollDensityReference: rollDensityReference
        )
        let image = try makeCGImage(rendered.image, maxDimension: maxDimension)
        try Task.checkCancellation()
        return image
    }

    /// Analyses a converted frame without rendering it, so anchors that other
    /// frames rely on (the automatic roll film base) do not depend on which
    /// photos were browsed. Uses the thumbnail resolution, like batch
    /// conversion, so analyses from either path agree.
    func densityAnalysis(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile? = nil,
        maxDimension: CGFloat = 240
    ) throws -> FilmAnalysis {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        try Task.checkCancellation()
        var analysis = analyzeNegative(
            source.image,
            densityApertureOverride: asset.filmAnalysis?.manualAperture,
            sourceFlatFieldRevision: source.flatFieldRevision,
            scanSession: metadata(for: asset.url).densityScanSession
        )
        if let manualAperture = asset.filmAnalysis?.manualAperture {
            analysis.setManualAperture(manualAperture)
        }
        return analysis
    }

    /// Samples the converted positive before global/local corrections. The
    /// returned deterministic gains are persisted in the photo rather than
    /// recomputed during every render.
    func sampleNeutralWhiteBalance(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        sampleRadius: Double = 0.012,
        maxDimension: CGFloat = 1_800
    ) throws -> NeutralWhiteBalance {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        guard asset.isConverted else { throw ImagePipelineError.whiteBalanceRequiresConversion }
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        try Task.checkCancellation()
        let analysis: FilmAnalysis
        if let stored = asset.filmAnalysis,
           stored.version == FilmAnalysis.currentVersion,
           stored.sourceFlatFieldRevision == source.flatFieldRevision {
            analysis = stored
        } else {
            analysis = analyzeNegative(
                source.image,
                densityApertureOverride: asset.filmAnalysis?.manualAperture,
                sourceFlatFieldRevision: source.flatFieldRevision,
                rollDensityReference: rollDensityReference,
                scanSession: metadata(for: asset.url).densityScanSession
            )
        }

        let samplePoint = point.clamped()
        let aperture = analysis.effectiveAperture.clamped()
        guard samplePoint.x >= aperture.x, samplePoint.x <= aperture.maxX,
              samplePoint.y >= aperture.y, samplePoint.y <= aperture.maxY else {
            throw ImagePipelineError.whiteBalanceSampleOutsideAperture
        }

        let developed = developNegative(
            source.image,
            analysis: analysis,
            aperture: aperture,
            adjustments: asset.adjustments,
            sourceFlatFieldRevision: source.flatFieldRevision,
            rollDensityReference: rollDensityReference
        )
        let extent = developed.extent
        let radius = min(0.08, max(0.002, sampleRadius.isFinite ? sampleRadius : 0.012))
        let apertureRect = CGRect(
            x: extent.minX + extent.width * aperture.x,
            y: extent.minY + extent.height * aperture.y,
            width: extent.width * aperture.width,
            height: extent.height * aperture.height
        )
        // `sampleRadius` is relative to the shorter source edge so the picker
        // always covers a square pixel patch, including portrait and panorama
        // scans. The persisted point remains in normalized source space.
        let radiusPixels = min(extent.width, extent.height) * radius
        let sampleCenter = CGPoint(
            x: extent.minX + extent.width * samplePoint.x,
            y: extent.minY + extent.height * samplePoint.y
        )
        let sampleRect = CGRect(
            x: sampleCenter.x - radiusPixels,
            y: sampleCenter.y - radiusPixels,
            width: radiusPixels * 2,
            height: radiusPixels * 2
        ).intersection(apertureRect).intersection(extent)
        guard sampleRect.width >= 1, sampleRect.height >= 1 else {
            throw ImagePipelineError.invalidWhiteBalanceSample
        }

        let average = developed.applyingFilter(
            "CIAreaAverage",
            parameters: [kCIInputExtentKey: CIVector(cgRect: sampleRect)]
        )
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            average,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: average.extent,
            format: .RGBA8,
            colorSpace: samplingColorSpace
        )
        try Task.checkCancellation()
        let sampledColor = RGBValue(
            red: Double(pixel[0]) / 255,
            green: Double(pixel[1]) / 255,
            blue: Double(pixel[2]) / 255
        )
        guard let correction = NeutralWhiteBalanceSampler.correction(
            at: samplePoint,
            sampledColor: sampledColor,
            sampleRadius: radius,
            sourceFlatFieldRevision: source.flatFieldRevision
        ) else {
            throw ImagePipelineError.invalidWhiteBalanceSample
        }
        return correction
    }

    /// Samples the untouched source in Float32 linear sRGB. Unlike neutral
    /// white balance, density references may intentionally live on the film
    /// border or leader outside the detected image aperture.
    func sampleDensityReference(
        for asset: FilmAsset,
        at point: NormalizedPoint,
        flatFieldProfile: FlatFieldProfile? = nil,
        sampleRadius: Double = 0.012,
        maxDimension: CGFloat = 2_400
    ) throws -> DensityReference {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        let extent = source.image.extent
        let samplePoint = point.clamped()
        let radius = min(0.08, max(0.002, sampleRadius.isFinite ? sampleRadius : 0.012))
        let radiusPixels = min(extent.width, extent.height) * radius
        let center = CGPoint(
            x: extent.minX + extent.width * samplePoint.x,
            y: extent.minY + extent.height * samplePoint.y
        )
        let sampleRect = CGRect(
            x: center.x - radiusPixels,
            y: center.y - radiusPixels,
            width: radiusPixels * 2,
            height: radiusPixels * 2
        ).intersection(extent)
        guard sampleRect.width >= 1, sampleRect.height >= 1 else {
            throw ImagePipelineError.invalidDensityReferenceSample
        }

        guard let linear = try trimmedLinearMean(of: source.image, in: sampleRect) else {
            throw ImagePipelineError.invalidDensityReferenceSample
        }
        return DensityReference(
            linearRGB: linear,
            point: samplePoint,
            sourceAssetID: asset.id,
            sourceFlatFieldRevision: source.flatFieldRevision
        )
    }

    /// Linear scan averages at a grid of patch centers (ColorChecker
    /// calibration). Each sample square follows the patch spacing, so it
    /// stays inside its patch whatever the chart's size or rotation.
    func sampleLinearPatches(
        for asset: FilmAsset,
        at centers: [NormalizedPoint],
        flatFieldProfile: FlatFieldProfile? = nil,
        spacingFraction: Double = 0.22,
        maxDimension: CGFloat = 2_400
    ) throws -> (samples: [RGBValue], flatFieldRevision: UUID?) {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        guard centers.count >= 2 else { throw ImagePipelineError.colorCheckerSampleInvalid }
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: maxDimension
        )
        let extent = source.image.extent
        let points = centers.map {
            CGPoint(x: extent.minX + extent.width * $0.x, y: extent.minY + extent.height * $0.y)
        }
        let spacings = points.indices.map { index in
            points.indices
                .filter { $0 != index }
                .map { hypot(points[$0].x - points[index].x, points[$0].y - points[index].y) }
                .min() ?? 0
        }.sorted()
        let half = max(1.5, spacings[spacings.count / 2] * spacingFraction)
        var samples: [RGBValue] = []
        samples.reserveCapacity(points.count)
        for point in points {
            try Task.checkCancellation()
            let rect = CGRect(x: point.x - half, y: point.y - half, width: half * 2, height: half * 2)
            guard extent.contains(rect),
                  let linear = try trimmedLinearMean(of: source.image, in: rect) else {
                throw ImagePipelineError.colorCheckerSampleInvalid
            }
            samples.append(linear)
        }
        return (samples, source.flatFieldRevision)
    }

    /// A 10%-trimmed patch statistic rejects small dust spots, scratches and
    /// illuminated sprocket pixels that would bias CIAreaAverage.
    private func trimmedLinearMean(of image: CIImage, in rect: CGRect) throws -> RGBValue? {
        let integralRect = rect.integral.intersection(image.extent)
        guard integralRect.width >= 1, integralRect.height >= 1 else { return nil }
        let pixelWidth = max(1, Int(integralRect.width))
        let pixelHeight = max(1, Int(integralRect.height))
        var pixels = [Float](repeating: 0, count: pixelWidth * pixelHeight * 4)
        context.render(
            image,
            toBitmap: &pixels,
            rowBytes: pixelWidth * MemoryLayout<Float>.size * 4,
            bounds: integralRect,
            format: .RGBAf,
            colorSpace: analysisColorSpace
        )
        try Task.checkCancellation()
        var channels = Array(repeating: [Float](), count: 3)
        channels.indices.forEach { channels[$0].reserveCapacity(pixelWidth * pixelHeight) }
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let red = pixels[offset]
            let green = pixels[offset + 1]
            let blue = pixels[offset + 2]
            guard red.isFinite, green.isFinite, blue.isFinite,
                  red >= 0, green >= 0, blue >= 0 else { continue }
            channels[0].append(red)
            channels[1].append(green)
            channels[2].append(blue)
        }
        guard let red = Self.trimmedMean(channels[0]),
              let green = Self.trimmedMean(channels[1]),
              let blue = Self.trimmedMean(channels[2]) else { return nil }
        let linear = RGBValue(red: red, green: green, blue: blue)
        guard linear.red.isFinite, linear.green.isFinite, linear.blue.isFinite,
              min(linear.red, linear.green, linear.blue) > DensityDevelopmentProfile.minimumSignal,
              max(linear.red, linear.green, linear.blue) < 8 else { return nil }
        return linear
    }

    /// Builds a compact low-frequency profile from a blank light-source frame.
    /// The original file is never retained or copied into the library.
    func makeFlatFieldProfile(from url: URL) throws -> FlatFieldProfile {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let metadata = metadata(for: url)
        let decoded = try sourceImage(
            at: url,
            maxDimension: 1_024,
            disableAutomaticLensCorrection: true
        )
        let source = decoded.image
        let extent = source.extent.integral
        let longest = max(extent.width, extent.height)
        let scale = min(1, 768 / max(longest, 1))
        let width = max(32, Int((extent.width * scale).rounded()))
        let height = max(24, Int((extent.height * scale).rounded()))
        let normalized = source.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let scaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(width) / max(extent.width, 1),
                y: CGFloat(height) / max(extent.height, 1)
            )
        )
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: width * MemoryLayout<Float>.size * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBAf,
            colorSpace: analysisColorSpace
        )
        try Task.checkCancellation()
        return try FlatFieldCalibrator.build(
            linearRGBA: pixels,
            width: width,
            height: height,
            sourceFilename: url.lastPathComponent,
            // Persist the full native raster after EXIF orientation, never the
            // 768 px analysis buffer. This distinguishes same-aspect sensor
            // crop modes that cannot share one physical shading map.
            sourcePixelWidth: decoded.nativePixelWidth,
            sourcePixelHeight: decoded.nativePixelHeight,
            decodeClass: decoded.decodeClass,
            captureSignature: metadata.flatFieldCaptureSignature,
            rowOrder: .bottomToTop
        )
    }

    /// Fully decodes, applies and materializes a candidate profile against one
    /// source. Metadata-only compatibility is insufficient because a missing
    /// Core Image kernel or decoder/runtime failure otherwise appears only
    /// after the profile has already been persisted.
    func validateFlatFieldProfile(
        _ profile: FlatFieldProfile,
        for sourceURL: URL,
        materializationDimension: CGFloat = 96
    ) throws {
        try validateFlatFieldProfile(
            profile,
            for: [sourceURL],
            materializationDimension: materializationDimension
        )
    }

    /// Materializes every distinct linked original before an atomic roll-level
    /// commit. Callers may pass a representative one-element list when that is
    /// the desired validation scope; the import path deliberately passes all.
    func validateFlatFieldProfile(
        _ profile: FlatFieldProfile,
        for sourceURLs: [URL],
        materializationDimension: CGFloat = 96
    ) throws {
        defer { context.clearCaches() }
        guard profile.isEnabled, profile.isValid else {
            throw ImagePipelineError.invalidFlatFieldProfile
        }
        let uniqueURLs = Array(Set(sourceURLs)).sorted { $0.path < $1.path }
        guard !uniqueURLs.isEmpty else {
            throw ImagePipelineError.incompatibleFlatFieldReference
        }
        let materializationDimension = min(256, max(32, materializationDimension))

        for sourceURL in uniqueURLs {
            try Task.checkCancellation()
            let metadata = metadata(for: sourceURL)
            let decoded = try sourceImage(
                at: sourceURL,
                maxDimension: max(256, materializationDimension),
                disableAutomaticLensCorrection: true
            )
            let corrected = try applyingFlatFieldIfCompatible(
                to: decoded.image,
                profile: profile,
                sourcePixelWidth: decoded.nativePixelWidth,
                sourcePixelHeight: decoded.nativePixelHeight,
                decodeClass: decoded.decodeClass,
                captureSignature: profile.captureSignature == nil
                    ? nil
                    : metadata.flatFieldCaptureSignature
            ).image
            _ = try makeCGImage(corrected, maxDimension: materializationDimension)
            try Task.checkCancellation()
            context.clearCaches()
        }
    }

    func metadata(for url: URL) -> ImageMetadata {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return ImageMetadata() }

        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        var width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5...8).contains(orientation) {
            swap(&width, &height)
        }
        let make = tiff?[kCGImagePropertyTIFFMake] as? String ?? ""
        let model = tiff?[kCGImagePropertyTIFFModel] as? String ?? ""
        let lens = exif?[kCGImagePropertyExifLensModel] as? String ?? "未知镜头"
        let cameraSerial = exif?[kCGImagePropertyExifBodySerialNumber] as? String
        let lensSerial = exif?[kCGImagePropertyExifLensSerialNumber] as? String
        let focalLength = (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
        let aperture = (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        let exposureTime = (exif?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue

        return ImageMetadata(
            pixelWidth: width,
            pixelHeight: height,
            camera: [make, model].filter { !$0.isEmpty }.joined(separator: " "),
            lens: lens,
            cameraSerial: cameraSerial,
            lensSerial: lensSerial,
            focalLengthMM: focalLength,
            apertureFNumber: aperture,
            exposureTimeSeconds: exposureTime,
            isoSpeed: iso,
            sourceOrientation: orientation,
            capturedAt: nil
        )
    }

    func metadata(for asset: FilmAsset) -> ImageMetadata {
        var value = metadata(for: asset.url)
        if let crop = asset.sourceCrop?.clamped() {
            value.pixelWidth = Int((Double(value.pixelWidth) * crop.width).rounded())
            value.pixelHeight = Int((Double(value.pixelHeight) * crop.height).rounded())
        }
        let turns = ((asset.adjustments.rotationQuarterTurns ?? 0) % 4 + 4) % 4
        if turns % 2 == 1 {
            swap(&value.pixelWidth, &value.pixelHeight)
        }
        if asset.adjustments.hasGeometryCorrection, value.pixelWidth > 0, value.pixelHeight > 0 {
            let scale = asset.adjustments.geometryCorrection(
                aspect: Double(value.pixelWidth) / Double(value.pixelHeight)
            ).cropScale
            value.pixelWidth = max(1, Int((Double(value.pixelWidth) * scale).rounded(.down)))
            value.pixelHeight = max(1, Int((Double(value.pixelHeight) * scale).rounded(.down)))
        }
        return value
    }

    func analyzeFilmStrip(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile? = nil,
        previewMaxDimension: CGFloat = 1_600,
        analysisMaxDimension: Int = 1_000
    ) throws -> FilmStripAnalysisPreview {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        // Always inspect the linked original rather than an existing child crop.
        let sourceMetadata = metadata(for: asset.url)
        let decoded = try sourceImage(
            at: asset.url,
            maxDimension: previewMaxDimension,
            disableAutomaticLensCorrection: flatFieldProfile?.isEnabled == true
        )
        let source = try applyingFlatFieldIfCompatible(
            to: decoded.image,
            profile: flatFieldProfile,
            sourcePixelWidth: decoded.nativePixelWidth,
            sourcePixelHeight: decoded.nativePixelHeight,
            decodeClass: decoded.decodeClass,
            captureSignature: flatFieldProfile?.captureSignature == nil
                ? nil
                : sourceMetadata.flatFieldCaptureSignature
        ).image
        let preview = try makeCGImage(source, maxDimension: previewMaxDimension)
        try Task.checkCancellation()
        let extent = source.extent
        let longest = max(extent.width, extent.height)
        let scale = CGFloat(analysisMaxDimension) / max(longest, 1)
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let normalized = source.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let scaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(width) / max(extent.width, 1),
                y: CGFloat(height) / max(extent.height, 1)
            )
        )
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: analysisColorSpace
        )
        try Task.checkCancellation()
        let segmentation = FilmStripAnalyzer.analyze(
            rgba8: pixels,
            width: width,
            height: height,
            transferFunction: .linearSRGB,
            rowOrder: .bottomToTop
        )
        return FilmStripAnalysisPreview(image: preview, segmentation: segmentation)
    }

    /// Returns false when the image was written but its XMP could not be
    /// added; the finished image is kept either way.
    @discardableResult
    func export(
        asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        to destination: URL,
        recipe: ExportRecipe = .standardJPEG,
        metadata: ExportMetadata? = nil
    ) throws -> Bool {
        defer { context.clearCaches() }
        try Task.checkCancellation()
        let recipe = recipe.normalized
        let source = try preparedSource(
            for: asset,
            flatFieldProfile: flatFieldProfile,
            maxDimension: nil
        )
        try Task.checkCancellation()
        let rendered = process(
            source.image,
            asset: asset,
            colorLook: colorLook,
            sourceFlatFieldRevision: source.flatFieldRevision,
            rollDensityReference: rollDensityReference
        )
        let colorSpace = outputColorSpace(for: recipe.colorSpace)
        let output = resizedForExport(rendered.image, recipe: recipe)

        switch recipe.format {
        case .jpeg:
            let qualityKey = CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality as String
            )
            try context.writeJPEGRepresentation(
                of: output,
                to: destination,
                colorSpace: colorSpace,
                options: [qualityKey: recipe.jpegQuality]
            )
        case .tiff:
            try context.writeTIFFRepresentation(
                of: output,
                to: destination,
                format: recipe.bitDepth == .sixteen ? .RGBA16 : .RGBA8,
                colorSpace: colorSpace,
                options: [:]
            )
        }
        try Task.checkCancellation()
        guard let metadata, recipe.resolvedEmbedsMetadata else { return true }
        do {
            try Self.embed(metadata, in: destination)
            return true
        } catch {
            return false
        }
    }

    /// A standard XMP packet: language-alternative title and description and
    /// a keyword bag, as Lightroom, Bridge and Photos expect.
    nonisolated static func xmpPacket(for metadata: ExportMetadata) -> String {
        func escaped(_ value: String) -> String {
            value
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        var attributes = [
            "xmp:Rating=\"\(min(5, max(0, metadata.rating)))\"",
            "xmp:CreatorTool=\"\(escaped("JiGuang Negative Lab" + (version.map { " \($0)" } ?? "")))\""
        ]
        if let label = metadata.colorLabelName {
            attributes.append("xmp:Label=\"\(label)\"")
        }
        var elements: [String] = []
        if !metadata.title.isEmpty {
            elements.append("<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">\(escaped(metadata.title))</rdf:li></rdf:Alt></dc:title>")
        }
        if !metadata.summary.isEmpty {
            elements.append("<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">\(escaped(metadata.summary))</rdf:li></rdf:Alt></dc:description>")
        }
        let keywords = metadata.keywords.map { "<rdf:li>\(escaped($0))</rdf:li>" }.joined()
        elements.append("<dc:subject><rdf:Bag>\(keywords)</rdf:Bag></dc:subject>")
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:xmp="http://ns.adobe.com/xap/1.0/" \(attributes.joined(separator: " "))>\
        \(elements.joined())</rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }

    /// Adds XMP to an encoded JPEG/TIFF without re-encoding pixels: the image
    /// data, bit depth and ICC profile are copied unchanged.
    nonisolated static func embed(_ metadata: ExportMetadata, in url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) else {
            throw ImagePipelineError.metadataWriteFailed
        }
        guard let xmp = CGImageMetadataCreateFromXMPData(Data(xmpPacket(for: metadata).utf8) as CFData) else {
            throw ImagePipelineError.metadataWriteFailed
        }

        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".jnl-metadata-\(UUID().uuidString)-\(url.lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, type, 1, nil) else {
            throw ImagePipelineError.metadataWriteFailed
        }
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: xmp,
            kCGImageDestinationMergeMetadata: true
        ]
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? ImagePipelineError.metadataWriteFailed
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }

    /// Full-quality render, then a Lanczos downsample to the recipe's long
    /// edge. Decoding stays at full resolution (no RAW draft mode) so small
    /// exports keep full demosaic quality.
    private func resizedForExport(_ image: CIImage, recipe: ExportRecipe) -> CIImage {
        let extent = image.extent
        let scale = recipe.downscaleFactor(width: extent.width, height: extent.height)
        guard scale < 1 else { return image }
        let normalized = image.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        // Clamp first: Lanczos samples beyond the edge, and transparent
        // pixels there would darken (JPEG) or fade (TIFF alpha) the border.
        let scaled = normalized.clampedToExtent().applyingFilter(
            "CILanczosScaleTransform",
            parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1]
        )
        let width = max(1, (extent.width * scale).rounded())
        let height = max(1, (extent.height * scale).rounded())
        return scaled.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private func outputColorSpace(for colorSpace: ExportColorSpace) -> CGColorSpace {
        let name: CFString
        switch colorSpace {
        case .sRGB: name = CGColorSpace.sRGB
        case .displayP3: name = CGColorSpace.displayP3
        case .adobeRGB1998: name = CGColorSpace.adobeRGB1998
        }
        return CGColorSpace(name: name) ?? displayColorSpace
    }

    private func sourceImage(
        at url: URL,
        maxDimension: CGFloat?,
        disableAutomaticLensCorrection: Bool = false
    ) throws -> DecodedSource {
        let ext = url.pathExtension.lowercased()

        if Self.rawExtensions.contains(ext) {
            guard let raw = CIRAWFilter(imageURL: url) else {
                throw ImagePipelineError.unsupportedImage(url)
            }
            if let maxDimension {
                let longest = max(raw.nativeSize.width, raw.nativeSize.height)
                raw.scaleFactor = Float(min(1, maxDimension / max(longest, 1)))
                raw.isDraftModeEnabled = maxDimension <= 2_000
            } else {
                raw.scaleFactor = 1
                raw.isDraftModeEnabled = false
            }
            raw.boostAmount = 0
            raw.localToneMapAmount = 0
            raw.extendedDynamicRangeAmount = 0
            // A JNL flat-field map models the complete physical copy rig,
            // including lens falloff. Apple's RAW lens correction default
            // varies by image, so leaving it enabled would double-correct some
            // files and make one roll nondeterministic. Preserve the historic
            // decoder default when no JNL profile is active.
            if disableAutomaticLensCorrection, raw.isLensCorrectionSupported {
                raw.isLensCorrectionEnabled = false
            }
            guard let image = raw.outputImage else {
                throw ImagePipelineError.unsupportedImage(url)
            }
            let orientation = Int(raw.orientation.rawValue)
            var nativeWidth = max(1, Int(raw.nativeSize.width.rounded()))
            var nativeHeight = max(1, Int(raw.nativeSize.height.rounded()))
            if (5...8).contains(orientation) {
                swap(&nativeWidth, &nativeHeight)
            }
            return DecodedSource(
                image: image.oriented(forExifOrientation: Int32(orientation)),
                decodeClass: .rawLinearWithLensCorrectionDisabledV1,
                nativePixelWidth: nativeWidth,
                nativePixelHeight: nativeHeight
            )
        }

        guard let image = CIImage(
            contentsOf: url,
            options: [
                .applyOrientationProperty: true,
                .cacheImmediately: false
            ]
        ) else {
            throw ImagePipelineError.unsupportedImage(url)
        }
        // Scanner TIFFs often store an infrared dust channel in the fourth
        // sample. Core Image exposes that sample as alpha, so explicitly
        // unpremultiply RGB and then make photographic sources opaque. This
        // prevents IR data from darkening the visible scan.
        let unpremultiplied = image.applyingFilter("CIUnpremultiply")
        let opaqueBlack = CIImage(color: .black).cropped(to: image.extent)
        let prepared = unpremultiplied.applyingFilter(
            "CISourceOverCompositing",
            parameters: [kCIInputBackgroundImageKey: opaqueBlack]
        )
        let nativeExtent = prepared.extent.integral
        guard nativeExtent.width >= 1, nativeExtent.height >= 1 else {
            throw ImagePipelineError.unsupportedImage(url)
        }
        return DecodedSource(
            image: prepared,
            decodeClass: .renderedImageLinearV1,
            nativePixelWidth: max(1, Int(nativeExtent.width.rounded())),
            nativePixelHeight: max(1, Int(nativeExtent.height.rounded()))
        )
    }

    private static func trimmedMean(_ values: [Float], trimFraction: Double = 0.10) -> Double? {
        guard values.count >= 4 else { return nil }
        let sorted = values.sorted()
        let trim = min(sorted.count / 3, max(0, Int(Double(sorted.count) * trimFraction)))
        let range = trim..<(sorted.count - trim)
        guard !range.isEmpty else { return nil }
        let sum = range.reduce(0.0) { $0 + Double(sorted[$1]) }
        return sum / Double(range.count)
    }

    private func preparedSource(
        for asset: FilmAsset,
        flatFieldProfile: FlatFieldProfile?,
        maxDimension: CGFloat?
    ) throws -> PreparedSource {
        let sourceMetadata = flatFieldProfile?.isEnabled == true
            ? metadata(for: asset.url)
            : ImageMetadata()
        let decoded = try sourceImage(
            at: asset.url,
            maxDimension: maxDimension,
            disableAutomaticLensCorrection: flatFieldProfile?.isEnabled == true
        )
        var prepared = try applyingFlatFieldIfCompatible(
            to: decoded.image,
            profile: flatFieldProfile,
            sourcePixelWidth: decoded.nativePixelWidth,
            sourcePixelHeight: decoded.nativePixelHeight,
            decodeClass: decoded.decodeClass,
            captureSignature: flatFieldProfile?.captureSignature == nil
                ? nil
                : sourceMetadata.flatFieldCaptureSignature
        )
        guard let crop = asset.sourceCrop?.clamped(), crop.width > 0, crop.height > 0 else {
            return prepared
        }

        let extent = prepared.image.extent
        let cropRect = CGRect(
            x: extent.minX + extent.width * crop.x,
            y: extent.minY + extent.height * crop.y,
            width: extent.width * crop.width,
            height: extent.height * crop.height
        ).integral.intersection(extent)
        guard cropRect.width >= 1, cropRect.height >= 1 else { return prepared }
        prepared.image = prepared.image
            .cropped(to: cropRect)
            .transformed(
                by: CGAffineTransform(
                    translationX: -cropRect.minX,
                    y: -cropRect.minY
                )
            )
        return prepared
    }

    private func applyingFlatFieldIfCompatible(
        to source: CIImage,
        profile: FlatFieldProfile?,
        sourcePixelWidth: Int,
        sourcePixelHeight: Int,
        decodeClass: FlatFieldDecodeClass,
        captureSignature: FlatFieldCaptureSignature?
    ) throws -> PreparedSource {
        guard let profile, profile.isEnabled else {
            return PreparedSource(image: source, flatFieldRevision: nil)
        }
        guard profile.isValid,
              let revision = profile.effectiveRenderRevision,
              let log2Gains = profile.decodedLog2Gains() else {
            throw ImagePipelineError.invalidFlatFieldProfile
        }
        guard let flatFieldKernel else {
            throw ImagePipelineError.flatFieldRendererUnavailable
        }
        let extent = source.extent
        guard profile.isCompatible(
            pixelWidth: sourcePixelWidth,
            pixelHeight: sourcePixelHeight,
            decodeClass: decodeClass,
            captureSignature: captureSignature
        ) else {
            throw ImagePipelineError.incompatibleFlatFieldReference
        }

        var gainPixels: [Float] = []
        gainPixels.reserveCapacity(profile.gridWidth * profile.gridHeight * 4)
        for value in log2Gains {
            gainPixels.append(Float(exp2(value.red)))
            gainPixels.append(Float(exp2(value.green)))
            gainPixels.append(Float(exp2(value.blue)))
            gainPixels.append(1)
        }
        let gainData = gainPixels.withUnsafeBytes { Data($0) }
        let grid = CIImage(
            bitmapData: gainData,
            bytesPerRow: profile.gridWidth * MemoryLayout<Float>.size * 4,
            size: CGSize(width: profile.gridWidth, height: profile.gridHeight),
            format: .RGBAf,
            colorSpace: nil
        )
        // FlatFieldProfile rows are explicitly serialized bottom-to-top.
        // CIImage(bitmapData:) interprets the first memory row at the opposite
        // edge on this path, so normalize it once before interpolation. Without
        // this transform a gain sampled at y=0.15 is applied from y=0.85.
        let bottomToTopGrid = grid.transformed(
            by: CGAffineTransform(
                a: 1,
                b: 0,
                c: 0,
                d: -1,
                tx: 0,
                ty: CGFloat(profile.gridHeight)
            )
        )
        let scaled = bottomToTopGrid
            .transformed(
                by: CGAffineTransform(
                    scaleX: extent.width / CGFloat(profile.gridWidth),
                    y: extent.height / CGFloat(profile.gridHeight)
                )
            )
            .transformed(
                by: CGAffineTransform(translationX: extent.minX, y: extent.minY)
            )
            .cropped(to: extent)
        guard let corrected = flatFieldKernel.apply(
            extent: extent,
            arguments: [source, scaled]
        ) else {
            throw ImagePipelineError.flatFieldRenderFailed
        }
        return PreparedSource(image: corrected, flatFieldRevision: revision)
    }

    private func process(
        _ source: CIImage,
        asset: FilmAsset,
        colorLook: ColorLook? = nil,
        forceAnalysis: Bool = false,
        sourceFlatFieldRevision: UUID? = nil,
        rollDensityReference: RollDensityReference? = nil
    ) -> (image: CIImage, analysis: FilmAnalysis?) {
        var image = source
        var analysis: FilmAnalysis?

        if asset.isConverted {
            let resolvedAnalysis: FilmAnalysis
            let stored = asset.filmAnalysis
            let needsDensityAnalysis = asset.adjustments.resolvedNegativeConversionMethod == .densityV1
                && stored?.densityStatistics == nil
            let needsFlatFieldAnalysis = stored?.sourceFlatFieldRevision != sourceFlatFieldRevision
            // A borderless frame's Dmax chroma check is measured against the
            // roll base it renders with; a new roll base needs a new check.
            let needsRollMaximumDensity = stored?.densityStatistics.map { statistics in
                rollDensityReference?.applies(to: statistics, flatFieldRevision: sourceFlatFieldRevision) == true
                    && statistics.maximumDensityBaseLinear != rollDensityReference?.filmBaseLinear
            } ?? false
            if !forceAnalysis,
               let stored,
               stored.version == FilmAnalysis.currentVersion,
               !needsDensityAnalysis,
               !needsFlatFieldAnalysis,
               !needsRollMaximumDensity {
                resolvedAnalysis = stored
            } else {
                var refreshed = analyzeNegative(
                    image,
                    densityApertureOverride: stored?.manualAperture,
                    sourceFlatFieldRevision: sourceFlatFieldRevision,
                    rollDensityReference: rollDensityReference,
                    scanSession: metadata(for: asset.url).densityScanSession
                )
                // A density upgrade or explicit reanalysis must not discard a
                // user's carefully corrected picture aperture.
                if let manualAperture = stored?.manualAperture {
                    refreshed.setManualAperture(manualAperture)
                }
                resolvedAnalysis = refreshed
            }
            analysis = resolvedAnalysis
            image = developNegative(
                image,
                analysis: resolvedAnalysis,
                aperture: resolvedAnalysis.effectiveAperture,
                adjustments: asset.adjustments,
                sourceFlatFieldRevision: sourceFlatFieldRevision,
                rollDensityReference: rollDensityReference
            )
        }

        let adjustments = asset.adjustments
        let aperture = analysis?.effectiveAperture ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        if asset.isConverted,
           let correction = adjustments.neutralWhiteBalance,
           correction.sourceFlatFieldRevision == sourceFlatFieldRevision {
            image = applyNeutralWhiteBalance(
                to: image,
                correction: correction,
                aperture: aperture,
                limitToAperture: analysis != nil
            )
        }
        image = image
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: adjustments.exposure])
            .applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: [
                    "inputHighlightAmount": max(0, min(1, 1 + adjustments.highlights)),
                    "inputShadowAmount": max(-1, min(1, adjustments.shadows))
                ]
            )
            .applyingFilter(
                "CIColorControls",
                parameters: [
                    kCIInputContrastKey: 1 + adjustments.contrast,
                    kCIInputSaturationKey: 1 + adjustments.saturation,
                    kCIInputBrightnessKey: (adjustments.whites + adjustments.blacks) * 0.035
                ]
            )

        if adjustments.temperature != 0 || adjustments.tint != 0 {
            image = image.applyingFilter(
                "CITemperatureAndTint",
                parameters: [
                    "inputNeutral": CIVector(x: 6_500, y: 0),
                    "inputTargetNeutral": CIVector(
                        x: 6_500 + adjustments.temperature,
                        y: adjustments.tint
                    )
                ]
            )
        }

        image = applyLocalAdjustments(
            to: image,
            adjustments: asset.isConverted ? adjustments.resolvedLocalAdjustments : [],
            skinProtection: asset.isConverted ? adjustments.resolvedSkinProtection : 0,
            aperture: aperture,
            limitToAperture: analysis != nil
        )

        let creativeOriginal = image
        let hasCreativeEffect = !adjustments.resolvedColorGrading.isNeutral || colorLook != nil
        image = applyColorGrading(
            to: image,
            grading: adjustments.resolvedColorGrading,
            aperture: aperture,
            preserveSprockets: adjustments.preserveSprockets && analysis != nil
        )
        if let colorLook {
            image = applyColorLook(
                to: image,
                cube: colorLook.cube,
                aperture: aperture,
                preserveSprockets: adjustments.preserveSprockets && analysis != nil
            )
        }
        if asset.isConverted, hasCreativeEffect, adjustments.resolvedSkinProtection > 0 {
            image = applySkinProtection(
                original: creativeOriginal,
                transformed: image,
                strength: adjustments.resolvedSkinProtection,
                aperture: aperture,
                limitToAperture: analysis != nil
            )
        }

        // Film edge is a final-stage composite. Every edit above can affect the
        // picture aperture, while the matte/sprocket rendering remains stable
        // and can never change the subject's crop or tonal response.
        if asset.isConverted,
           adjustments.preserveSprockets,
           analysis != nil,
           adjustments.resolvedNegativeConversionMethod == .densityV1 {
            image = compositeFilmEdge(
                developed: image,
                source: source,
                aperture: aperture,
                borderTone: NegativeBorderTone(rawValue: adjustments.borderTone.rawValue) ?? .warmWhite
            )
        }

        if !adjustments.preserveSprockets {
            let extent = image.extent
            let crop = CGRect(
                x: extent.minX + extent.width * aperture.x,
                y: extent.minY + extent.height * aperture.y,
                width: extent.width * aperture.width,
                height: extent.height * aperture.height
            )
            image = image.cropped(to: crop)
        }

        let quarterTurns = ((adjustments.rotationQuarterTurns ?? 0) % 4 + 4) % 4
        switch quarterTurns {
        case 1:
            image = image.oriented(.right)
        case 2:
            image = image.oriented(.down)
        case 3:
            image = image.oriented(.left)
        default:
            break
        }

        if adjustments.isHorizontallyFlipped == true {
            image = image.oriented(.upMirrored)
        }

        image = geometryCorrected(image, adjustments: adjustments)

        return (image, analysis)
    }

    /// Keystone, then straightening, on the finished oriented frame, cropped
    /// to the largest centered same-aspect rectangle with no empty areas.
    /// Uses `GeometryCorrection` so overlays and taps stay exactly aligned.
    private func geometryCorrected(_ image: CIImage, adjustments: FilmAdjustments) -> CIImage {
        guard adjustments.hasGeometryCorrection else { return image }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }
        let correction = adjustments.geometryCorrection(aspect: extent.width / extent.height)
        // Clamp first so resampling at the crop edge never sees the
        // transparent pixels outside the warped and rotated frame.
        var output = image.clampedToExtent()

        if correction.hasKeystone {
            // Aspect space is measured in units of the frame height, y down;
            // Core Image is y up.
            let corners = GeometryCorrection.keystoneCorners(
                aspect: correction.aspect,
                vertical: correction.keystoneVertical,
                horizontal: correction.keystoneHorizontal
            )
            func vector(_ corner: (x: Double, y: Double)) -> CIVector {
                CIVector(
                    x: extent.minX + corner.x * extent.height,
                    y: extent.minY + (1 - corner.y) * extent.height
                )
            }
            output = output.applyingFilter(
                "CIPerspectiveTransformWithExtent",
                parameters: [
                    "inputExtent": CIVector(cgRect: extent),
                    "inputTopLeft": vector(corners[0]),
                    "inputTopRight": vector(corners[1]),
                    "inputBottomRight": vector(corners[2]),
                    "inputBottomLeft": vector(corners[3])
                ]
            )
        }

        let center = CGPoint(x: extent.midX, y: extent.midY)
        if correction.straightenDegrees != 0 {
            // A clockwise turn on screen is negative in y-up Core Image space.
            let rotation = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: -correction.straightenDegrees * .pi / 180)
                .translatedBy(x: -center.x, y: -center.y)
            output = output.transformed(by: rotation)
        }

        let width = max(1, (extent.width * correction.cropScale).rounded(.down))
        let height = max(1, (extent.height * correction.cropScale).rounded(.down))
        let crop = CGRect(
            x: center.x - width / 2,
            y: center.y - height / 2,
            width: width,
            height: height
        )
        return output
            .cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
    }

    private func applyNeutralWhiteBalance(
        to image: CIImage,
        correction: NeutralWhiteBalance,
        aperture: NormalizedRect,
        limitToAperture: Bool
    ) -> CIImage {
        guard let whiteBalanceKernel else { return image }
        let extent = image.extent
        let gains = correction.effectiveGains
        return whiteBalanceKernel.apply(
            extent: extent,
            arguments: [
                image,
                CIVector(x: gains.red, y: gains.green, z: gains.blue, w: 1),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                limitToAperture ? 1.0 : 0.0
            ]
        ) ?? image
    }

    private func applyLocalAdjustments(
        to image: CIImage,
        adjustments: [RadialLocalAdjustment],
        skinProtection: Double,
        aperture: NormalizedRect,
        limitToAperture: Bool
    ) -> CIImage {
        guard let localToneKernel else { return image }
        let extent = image.extent
        var output = image
        for entry in adjustments.prefix(RadialLocalAdjustment.maximumCount)
        where entry.isEnabled && !entry.tone.isNeutral {
            let safe = entry.clamped
            output = localToneKernel.apply(
                extent: extent,
                arguments: [
                    output,
                    CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                    CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                    limitToAperture ? 1.0 : 0.0,
                    CIVector(
                        x: safe.mask.center.x,
                        y: safe.mask.center.y,
                        z: safe.mask.radiusX,
                        w: safe.mask.radiusY
                    ),
                    safe.mask.feather,
                    CIVector(
                        x: safe.tone.exposure,
                        y: safe.tone.contrast,
                        z: safe.tone.saturation,
                        w: safe.tone.temperature
                    ),
                    safe.tone.tint,
                    skinProtection
                ]
            ) ?? output
        }
        return output
    }

    private func applySkinProtection(
        original: CIImage,
        transformed: CIImage,
        strength: Double,
        aperture: NormalizedRect,
        limitToAperture: Bool
    ) -> CIImage {
        guard let skinProtectionKernel else { return transformed }
        let extent = original.extent
        return skinProtectionKernel.apply(
            extent: extent,
            arguments: [
                original,
                transformed,
                min(1, max(0, strength)),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                limitToAperture ? 1.0 : 0.0
            ]
        ) ?? transformed
    }

    private func applyColorGrading(
        to image: CIImage,
        grading: ThreeWayColorGrading,
        aperture: NormalizedRect,
        preserveSprockets: Bool
    ) -> CIImage {
        guard !grading.isNeutral, let gradingKernel else { return image }
        let extent = image.extent
        let shadows = grading.shadows.clamped
        let midtones = grading.midtones.clamped
        let highlights = grading.highlights.clamped
        let shadowTint = ThreeWayColorGrader.tintVector(for: shadows)
        let midtoneTint = ThreeWayColorGrader.tintVector(for: midtones)
        let highlightTint = ThreeWayColorGrader.tintVector(for: highlights)
        let arguments: [Any] = [
            image,
            CIVector(x: shadowTint.red, y: shadowTint.green, z: shadowTint.blue, w: shadows.amount),
            CIVector(x: midtoneTint.red, y: midtoneTint.green, z: midtoneTint.blue, w: midtones.amount),
            CIVector(x: highlightTint.red, y: highlightTint.green, z: highlightTint.blue, w: highlights.amount),
            CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
            CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
            preserveSprockets ? 1.0 : 0.0
        ]
        return gradingKernel.apply(extent: extent, arguments: arguments) ?? image
    }

    private func applyColorLook(
        to image: CIImage,
        cube: CubeLUT,
        aperture: NormalizedRect,
        preserveSprockets: Bool
    ) -> CIImage {
        let domainScale = RGBValue(
            red: 1 / (cube.domainMax.red - cube.domainMin.red),
            green: 1 / (cube.domainMax.green - cube.domainMin.green),
            blue: 1 / (cube.domainMax.blue - cube.domainMin.blue)
        )
        let normalized = image.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: domainScale.red, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: domainScale.green, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: domainScale.blue, w: 0),
                "inputBiasVector": CIVector(
                    x: -cube.domainMin.red * domainScale.red,
                    y: -cube.domainMin.green * domainScale.green,
                    z: -cube.domainMin.blue * domainScale.blue,
                    w: 0
                )
            ]
        )
        let values = cube.values.flatMap { color in
            [Float(color.red), Float(color.green), Float(color.blue), Float(1)]
        }
        let data = values.withUnsafeBytes { Data($0) }
        let looked = normalized.applyingFilter(
            "CIColorCubeWithColorSpace",
            parameters: [
                "inputCubeDimension": cube.size,
                "inputCubeData": data,
                "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB) as Any
            ]
        )
        guard preserveSprockets else { return looked }

        let extent = image.extent
        let apertureRect = CGRect(
            x: extent.minX + extent.width * aperture.x,
            y: extent.minY + extent.height * aperture.y,
            width: extent.width * aperture.width,
            height: extent.height * aperture.height
        )
        let background = CIImage(color: .black).cropped(to: extent)
        let foreground = CIImage(color: .white).cropped(to: apertureRect)
        let mask = foreground.composited(over: background)
        return looked.applyingFilter(
            "CIBlendWithMask",
            parameters: [
                kCIInputBackgroundImageKey: image,
                kCIInputMaskImageKey: mask
            ]
        )
    }

    private func developNegative(
        _ image: CIImage,
        analysis: FilmAnalysis,
        aperture: NormalizedRect,
        adjustments: FilmAdjustments,
        sourceFlatFieldRevision: UUID? = nil,
        rollDensityReference: RollDensityReference? = nil
    ) -> CIImage {
        guard let negativeKernel else {
            return image.applyingFilter("CIColorInvert")
        }

        let extent = image.extent
        let profile = NegativeProfile(analysis: analysis)
        let sharedSettings = NegativeDevelopmentSettings(
            gammaScale: adjustments.gamma,
            preserveSprockets: adjustments.preserveSprockets,
            borderTone: NegativeBorderTone(rawValue: adjustments.borderTone.rawValue) ?? .warmWhite,
            conversionMethod: adjustments.resolvedNegativeConversionMethod,
            densityCalibration: adjustments.densityCalibration,
            sourceFlatFieldRevision: sourceFlatFieldRevision
        )
        let density = DensityDevelopmentProfile(
            analysis: analysis,
            calibration: sharedSettings.densityCalibration,
            sourceFlatFieldRevision: sourceFlatFieldRevision,
            rollReference: rollDensityReference
        )
        let useDensity = sharedSettings.conversionMethod == .densityV1 && density.isValid
        let borderColor = sharedSettings.borderTone.linearBorderColor
        let paperColor = sharedSettings.borderTone.linearPaperColor
        let matrix = density.crosstalkMatrix

        let arguments: [Any] = [
            image,
            CIVector(x: profile.low.x, y: profile.low.y, z: profile.low.z, w: 0),
            CIVector(x: profile.high.x, y: profile.high.y, z: profile.high.z, w: 1),
            CIVector(
                x: profile.channelGamma.x * sharedSettings.gammaScale,
                y: profile.channelGamma.y * sharedSettings.gammaScale,
                z: profile.channelGamma.z * sharedSettings.gammaScale,
                w: 1
            ),
            sharedSettings.saturation,
            CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
            CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
            // Density mode composites the edge after every creative/global
            // edit. Legacy mode retains the exact 0.14 early-edge behavior.
            useDensity ? 0.0 : (sharedSettings.preserveSprockets ? 1.0 : 0.0),
            CIVector(x: borderColor.red, y: borderColor.green, z: borderColor.blue, w: 1),
            CIVector(x: paperColor.red, y: paperColor.green, z: paperColor.blue, w: 1),
            useDensity ? 1.0 : 0.0,
            CIVector(x: density.baseLinear.red, y: density.baseLinear.green, z: density.baseLinear.blue, w: 1),
            CIVector(x: density.densityRange.red, y: density.densityRange.green, z: density.densityRange.blue, w: 1),
            CIVector(x: matrix.row0.red, y: matrix.row0.green, z: matrix.row0.blue, w: 0),
            CIVector(x: matrix.row1.red, y: matrix.row1.green, z: matrix.row1.blue, w: 0),
            CIVector(x: matrix.row2.red, y: matrix.row2.green, z: matrix.row2.blue, w: 0),
            density.crosstalkStrength,
            sharedSettings.gammaScale,
            CIVector(
                x: density.channelSlope?.red ?? 1,
                y: density.channelSlope?.green ?? 1,
                z: density.channelSlope?.blue ?? 1,
                w: density.channelSlope == nil ? 0 : 1
            )
        ]

        return negativeKernel.apply(extent: extent, arguments: arguments) ?? image
    }

    private func compositeFilmEdge(
        developed: CIImage,
        source: CIImage,
        aperture: NormalizedRect,
        borderTone: NegativeBorderTone
    ) -> CIImage {
        guard let filmEdgeKernel else { return developed }
        let extent = developed.extent
        let border = borderTone.linearBorderColor
        let paper = borderTone.linearPaperColor
        return filmEdgeKernel.apply(
            extent: extent,
            arguments: [
                developed,
                source,
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: aperture.x, y: aperture.y, z: aperture.width, w: aperture.height),
                CIVector(x: border.red, y: border.green, z: border.blue, w: 1),
                CIVector(x: paper.red, y: paper.green, z: paper.blue, w: 1)
            ]
        ) ?? developed
    }

    private func analyzeNegative(
        _ image: CIImage,
        densityApertureOverride: NormalizedRect? = nil,
        sourceFlatFieldRevision: UUID? = nil,
        rollDensityReference: RollDensityReference? = nil,
        scanSession: DensityScanSession? = nil
    ) -> FilmAnalysis {
        // Keep the established 4:3 analysis raster so tonal percentiles remain
        // stable across upgrades while the new core detects its aperture.
        let width = 128
        let height = 96
        let extent = image.extent
        let normalized = image.transformed(
            by: CGAffineTransform(
                translationX: -extent.minX,
                y: -extent.minY
            )
        )
        let scaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(width) / max(extent.width, 1),
                y: CGFloat(height) / max(extent.height, 1)
            )
        )

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: analysisColorSpace
        )

        var analysis = FilmFrameAnalyzer.analyze(rgba8: pixels, width: width, height: height)

        // Density inversion receives a separate Float32 analysis raster. The
        // legacy analyzer above remains unchanged for aperture and old renders.
        let densityWidth = 256
        let densityHeight = 192
        let densityScaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(densityWidth) / max(extent.width, 1),
                y: CGFloat(densityHeight) / max(extent.height, 1)
            )
        )
        var linearPixels = [Float](repeating: 0, count: densityWidth * densityHeight * 4)
        context.render(
            densityScaled,
            toBitmap: &linearPixels,
            rowBytes: densityWidth * MemoryLayout<Float>.size * 4,
            bounds: CGRect(x: 0, y: 0, width: densityWidth, height: densityHeight),
            format: .RGBAf,
            colorSpace: analysisColorSpace
        )
        // Without a detected film edge the band outside the fallback aperture
        // is picture, never border. A roll base from the same session and
        // flat field lets a borderless frame check its Dmax chroma.
        let session = scanSession?.identifying
        let externalBase = rollDensityReference.flatMap { reference in
            reference.sourceFlatFieldRevision == sourceFlatFieldRevision && reference.scanSession == session
                ? reference.filmBaseLinear
                : nil
        }
        analysis.densityStatistics = LinearDensityAnalyzer.analyze(
            rgba: linearPixels,
            width: densityWidth,
            height: densityHeight,
            aperture: densityApertureOverride ?? analysis.aperture,
            rowOrder: .bottomToTop,
            searchesFilmBorder: densityApertureOverride != nil || analysis.hasDetectedAperture,
            externalFilmBase: externalBase
        )
        analysis.densityStatistics?.scanSession = session
        analysis.sourceFlatFieldRevision = sourceFlatFieldRevision
        return analysis
    }

    private func histogram(from image: CIImage) -> HistogramData {
        let width = 256
        let height = 160
        let extent = image.extent
        let normalized = image.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let scaled = normalized.transformed(
            by: CGAffineTransform(
                scaleX: CGFloat(width) / max(extent.width, 1),
                y: CGFloat(height) / max(extent.height, 1)
            )
        )

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: analysisColorSpace
        )

        var red = [Double](repeating: 0, count: 64)
        var green = [Double](repeating: 0, count: 64)
        var blue = [Double](repeating: 0, count: 64)

        for index in stride(from: 0, to: pixels.count, by: 4) {
            red[min(63, Int(pixels[index]) / 4)] += 1
            green[min(63, Int(pixels[index + 1]) / 4)] += 1
            blue[min(63, Int(pixels[index + 2]) / 4)] += 1
        }

        let maximum = max(red.max() ?? 1, green.max() ?? 1, blue.max() ?? 1, 1)
        return HistogramData(
            red: red.map { sqrt($0 / maximum) },
            green: green.map { sqrt($0 / maximum) },
            blue: blue.map { sqrt($0 / maximum) }
        )
    }

    private func makeCGImage(_ image: CIImage, maxDimension: CGFloat?) throws -> CGImage {
        try Task.checkCancellation()
        var output = image
        let extent = image.extent

        if let maxDimension {
            let longest = max(extent.width, extent.height)
            if longest > maxDimension {
                let scale = maxDimension / longest
                output = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }

        guard let result = context.createCGImage(
            output,
            from: output.extent,
            format: .RGBA8,
            colorSpace: displayColorSpace
        ) else { throw ImagePipelineError.renderFailed }
        try Task.checkCancellation()
        return result
    }

    private static let negativeKernelSource = """
    kernel vec4 jnlNegative(
        __sample pixel,
        vec4 low,
        vec4 high,
        vec4 curveGamma,
        float saturation,
        vec4 bounds,
        vec4 aperture,
        float preserveSprockets,
        vec4 borderColor,
        vec4 paperColor,
        float useDensity,
        vec4 densityBase,
        vec4 densityRange,
        vec4 densityRow0,
        vec4 densityRow1,
        vec4 densityRow2,
        float densityCrosstalkStrength,
        float densityGrade,
        vec4 densityChannelSlope
    ) {
        vec3 linear = max(pixel.rgb, vec3(0.0));
        vec3 perceptual = mix(
            linear * 12.92,
            1.055 * pow(linear, vec3(1.0 / 2.4)) - 0.055,
            step(vec3(0.0031308), linear)
        );

        vec3 positive = vec3(0.0);
        vec3 densityPositiveLinear = vec3(0.0);
        if (useDensity > 0.5) {
            vec3 rawDensity = log(
                max(densityBase.rgb, vec3(0.000001)) /
                max(linear, vec3(0.000001))
            ) / log(10.0);
            vec3 normalizedDensity;
            if (densityChannelSlope.a > 0.5) {
                // ColorChecker calibration: unmix (Dmax - density) and fix
                // each channel's contrast by its slope, anchored at Dmax.
                vec3 plain = rawDensity / max(densityRange.rgb, vec3(0.025));
                vec3 gap = densityRange.rgb - rawDensity;
                vec3 unmixedGap = vec3(
                    dot(densityRow0.rgb, gap),
                    dot(densityRow1.rgb, gap),
                    dot(densityRow2.rgb, gap)
                );
                float scale = max(dot(densityRow1.rgb, densityRange.rgb), 0.000001);
                vec3 calibrated = vec3(1.0) - unmixedGap / (scale * max(densityChannelSlope.rgb, vec3(0.05)));
                normalizedDensity = clamp(
                    mix(plain, calibrated, clamp(densityCrosstalkStrength, 0.0, 1.0)),
                    0.0,
                    1.0
                );
            } else {
                vec3 unmixedDensity = vec3(
                    dot(densityRow0.rgb, rawDensity),
                    dot(densityRow1.rgb, rawDensity),
                    dot(densityRow2.rgb, rawDensity)
                );
                rawDensity = mix(rawDensity, unmixedDensity, clamp(densityCrosstalkStrength, 0.0, 1.0));
                normalizedDensity = clamp(rawDensity / max(densityRange.rgb, vec3(0.025)), 0.0, 1.0);
            }
            float grade = clamp(densityGrade, 0.001, 8.0);
            float denominator = max(pow(10.0, grade) - 1.0, 0.000001);
            densityPositiveLinear = clamp(
                (pow(vec3(10.0), normalizedDensity * grade) - 1.0) / denominator,
                0.0,
                1.0
            );
        } else {
            vec3 span = max(high.rgb - low.rgb, vec3(0.001));
            positive = clamp((high.rgb - perceptual) / span, 0.0, 1.0);
            positive = pow(positive, curveGamma.rgb);
            positive = positive * positive * (3.0 - 2.0 * positive);
        }

        vec2 uv = (destCoord() - bounds.xy) / bounds.zw;
        if (preserveSprockets > 0.5 &&
            (uv.x < aperture.x || uv.x > aperture.x + aperture.z ||
             uv.y < aperture.y || uv.y > aperture.y + aperture.w)) {
            float sourceLuma = dot(perceptual, vec3(0.2126, 0.7152, 0.0722));
            float sourceChroma = max(perceptual.r, max(perceptual.g, perceptual.b))
                - min(perceptual.r, min(perceptual.g, perceptual.b));
            vec3 matte = borderColor.rgb;
            if (sourceLuma > 0.90 && sourceChroma < 0.14) matte = paperColor.rgb;
            return vec4(matte, pixel.a);
        }

        if (useDensity > 0.5) {
            float linearLuma = dot(densityPositiveLinear, vec3(0.2126, 0.7152, 0.0722));
            densityPositiveLinear = clamp(
                vec3(linearLuma) + saturation * (densityPositiveLinear - vec3(linearLuma)),
                0.0,
                1.0
            );
            return vec4(densityPositiveLinear, pixel.a);
        }

        float luma = dot(positive, vec3(0.2126, 0.7152, 0.0722));
        positive = clamp(vec3(luma) + saturation * (positive - vec3(luma)), 0.0, 1.0);

        vec3 outputLinear = mix(
            positive / 12.92,
            pow((positive + 0.055) / 1.055, vec3(2.4)),
            step(vec3(0.04045), positive)
        );
        return vec4(outputLinear, pixel.a);
    }
    """

    private static let gradingKernelSource = """
    kernel vec4 jnlThreeWayGrade(
        __sample pixel,
        vec4 shadows,
        vec4 midtones,
        vec4 highlights,
        vec4 bounds,
        vec4 aperture,
        float preserveSprockets
    ) {
        vec2 uv = (destCoord() - bounds.xy) / bounds.zw;
        if (preserveSprockets > 0.5 &&
            (uv.x < aperture.x || uv.x > aperture.x + aperture.z ||
             uv.y < aperture.y || uv.y > aperture.y + aperture.w)) {
            return pixel;
        }

        vec3 linear = max(pixel.rgb, vec3(0.0));
        vec3 perceptual = mix(
            linear * 12.92,
            1.055 * pow(linear, vec3(1.0 / 2.4)) - 0.055,
            step(vec3(0.0031308), linear)
        );
        float luma = clamp(dot(perceptual, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
        float shadowWeight = (1.0 - luma) * (1.0 - luma);
        float midtoneWeight = 4.0 * luma * (1.0 - luma);
        float highlightWeight = luma * luma;
        perceptual += shadows.rgb * shadows.a * shadowWeight * 0.18;
        perceptual += midtones.rgb * midtones.a * midtoneWeight * 0.18;
        perceptual += highlights.rgb * highlights.a * highlightWeight * 0.18;
        perceptual = clamp(perceptual, 0.0, 1.0);

        vec3 outputLinear = mix(
            perceptual / 12.92,
            pow((perceptual + 0.055) / 1.055, vec3(2.4)),
            step(vec3(0.04045), perceptual)
        );
        return vec4(outputLinear, pixel.a);
    }
    """

    private static let filmEdgeKernelSource = """
    kernel vec4 jnlFilmEdge(
        __sample developed,
        __sample source,
        vec4 bounds,
        vec4 aperture,
        vec4 borderColor,
        vec4 paperColor
    ) {
        vec2 uv = (destCoord() - bounds.xy) / bounds.zw;
        if (uv.x >= aperture.x && uv.x <= aperture.x + aperture.z &&
            uv.y >= aperture.y && uv.y <= aperture.y + aperture.w) {
            return developed;
        }

        vec3 linear = max(source.rgb, vec3(0.0));
        vec3 perceptual = mix(
            linear * 12.92,
            1.055 * pow(linear, vec3(1.0 / 2.4)) - 0.055,
            step(vec3(0.0031308), linear)
        );
        float luma = dot(perceptual, vec3(0.2126, 0.7152, 0.0722));
        float chroma = max(perceptual.r, max(perceptual.g, perceptual.b))
            - min(perceptual.r, min(perceptual.g, perceptual.b));
        vec3 matte = luma > 0.90 && chroma < 0.14 ? paperColor.rgb : borderColor.rgb;
        return vec4(matte, developed.a);
    }
    """

    private static let whiteBalanceKernelSource = """
    kernel vec4 jnlNeutralWhiteBalance(
        __sample pixel,
        vec4 gains,
        vec4 bounds,
        vec4 aperture,
        float limitToAperture
    ) {
        vec2 uv = (destCoord() - bounds.xy) / bounds.zw;
        if (limitToAperture > 0.5 &&
            (uv.x < aperture.x || uv.x > aperture.x + aperture.z ||
             uv.y < aperture.y || uv.y > aperture.y + aperture.w)) return pixel;

        vec3 linear = max(pixel.rgb, vec3(0.0));
        vec3 perceptual = mix(
            linear * 12.92,
            1.055 * pow(linear, vec3(1.0 / 2.4)) - 0.055,
            step(vec3(0.0031308), linear)
        );
        perceptual = clamp(perceptual * gains.rgb, 0.0, 1.0);
        vec3 outputLinear = mix(
            perceptual / 12.92,
            pow((perceptual + 0.055) / 1.055, vec3(2.4)),
            step(vec3(0.04045), perceptual)
        );
        return vec4(outputLinear, pixel.a);
    }
    """

    private static let localToneKernelSource = """
    float jnlSmooth(float value) {
        float t = clamp(value, 0.0, 1.0);
        return t * t * (3.0 - 2.0 * t);
    }

    float jnlDescending(float value, float fullUntil, float zeroAt) {
        return 1.0 - jnlSmooth((value - fullUntil) / max(0.000001, zeroAt - fullUntil));
    }

    float jnlBand(float value, float lowerZero, float lowerFull, float upperFull, float upperZero) {
        float rising = jnlSmooth((value - lowerZero) / max(0.000001, lowerFull - lowerZero));
        float falling = 1.0 - jnlSmooth((value - upperFull) / max(0.000001, upperZero - upperFull));
        return clamp(min(rising, falling), 0.0, 1.0);
    }

    float jnlSkin(vec3 color) {
        float maximum = max(color.r, max(color.g, color.b));
        float minimum = min(color.r, min(color.g, color.b));
        float chroma = maximum - minimum;
        if (maximum <= 0.06 || maximum >= 0.985 || chroma <= 0.015) return 0.0;

        float hue = 0.0;
        if (maximum == color.r) hue = 60.0 * mod((color.g - color.b) / chroma, 6.0);
        else if (maximum == color.g) hue = 60.0 * ((color.b - color.r) / chroma + 2.0);
        else hue = 60.0 * ((color.r - color.g) / chroma + 4.0);
        if (hue < 0.0) hue += 360.0;
        float hueDistance = min(abs(hue - 24.0), 360.0 - abs(hue - 24.0));
        float hueScore = jnlDescending(hueDistance, 12.0, 48.0);

        float saturation = chroma / max(maximum, 0.000001);
        float saturationScore = jnlBand(saturation, 0.025, 0.09, 0.68, 0.92);
        float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
        float lumaScore = jnlBand(luma, 0.035, 0.10, 0.88, 0.98);
        float cb = 0.5 - 0.168736 * color.r - 0.331264 * color.g + 0.5 * color.b;
        float cr = 0.5 + 0.5 * color.r - 0.418688 * color.g - 0.081312 * color.b;
        float ellipse = sqrt(pow((cb - 0.42) / 0.16, 2.0) + pow((cr - 0.595) / 0.13, 2.0));
        return clamp(hueScore * saturationScore * lumaScore * jnlDescending(ellipse, 0.42, 1.18), 0.0, 1.0);
    }

    kernel vec4 jnlLocalTone(
        __sample pixel,
        vec4 bounds,
        vec4 aperture,
        float limitToAperture,
        vec4 ellipse,
        float feather,
        vec4 tone,
        float tint,
        float skinProtection
    ) {
        vec2 uv = (destCoord() - bounds.xy) / bounds.zw;
        if (limitToAperture > 0.5 &&
            (uv.x < aperture.x || uv.x > aperture.x + aperture.z ||
             uv.y < aperture.y || uv.y > aperture.y + aperture.w)) return pixel;

        vec2 delta = (uv - ellipse.xy) / max(ellipse.zw, vec2(0.015));
        float distance = length(delta);
        if (distance >= 1.0) return pixel;
        float innerEdge = 1.0 - clamp(feather, 0.0, 1.0);
        float weight = distance <= innerEdge || feather <= 0.000001
            ? 1.0
            : jnlSmooth((1.0 - distance) / feather);

        vec3 linear = max(pixel.rgb, vec3(0.0));
        vec3 color = mix(
            linear * 12.92,
            1.055 * pow(linear, vec3(1.0 / 2.4)) - 0.055,
            step(vec3(0.0031308), linear)
        );
        float colorWeight = weight * (1.0 - clamp(skinProtection, 0.0, 1.0) * jnlSkin(color));

        color *= pow(2.0, clamp(tone.x, -2.0, 2.0) * weight);
        float contrast = 1.0 + clamp(tone.y, -1.0, 1.0) * weight;
        color = (color - vec3(0.5)) * contrast + vec3(0.5);
        float warmth = clamp(tone.w, -1.0, 1.0) * colorWeight * 0.12;
        float magenta = clamp(tint, -1.0, 1.0) * colorWeight * 0.08;
        color += vec3(warmth + magenta * 0.5, -magenta, -warmth + magenta * 0.5);
        float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
        color = vec3(luma) + (color - vec3(luma)) * (1.0 + clamp(tone.z, -1.0, 1.0) * colorWeight);
        color = clamp(color, 0.0, 1.0);

        vec3 outputLinear = mix(
            color / 12.92,
            pow((color + 0.055) / 1.055, vec3(2.4)),
            step(vec3(0.04045), color)
        );
        return vec4(outputLinear, pixel.a);
    }
    """

    private static let skinProtectionKernelSource = """
    float jnlProtectSmooth(float value) {
        float t = clamp(value, 0.0, 1.0);
        return t * t * (3.0 - 2.0 * t);
    }

    float jnlProtectDescending(float value, float fullUntil, float zeroAt) {
        return 1.0 - jnlProtectSmooth((value - fullUntil) / max(0.000001, zeroAt - fullUntil));
    }

    float jnlProtectBand(float value, float lowerZero, float lowerFull, float upperFull, float upperZero) {
        float rising = jnlProtectSmooth((value - lowerZero) / max(0.000001, lowerFull - lowerZero));
        float falling = 1.0 - jnlProtectSmooth((value - upperFull) / max(0.000001, upperZero - upperFull));
        return clamp(min(rising, falling), 0.0, 1.0);
    }

    float jnlProtectSkin(vec3 color) {
        float maximum = max(color.r, max(color.g, color.b));
        float minimum = min(color.r, min(color.g, color.b));
        float chroma = maximum - minimum;
        if (maximum <= 0.06 || maximum >= 0.985 || chroma <= 0.015) return 0.0;
        float hue = 0.0;
        if (maximum == color.r) hue = 60.0 * mod((color.g - color.b) / chroma, 6.0);
        else if (maximum == color.g) hue = 60.0 * ((color.b - color.r) / chroma + 2.0);
        else hue = 60.0 * ((color.r - color.g) / chroma + 4.0);
        if (hue < 0.0) hue += 360.0;
        float hueDistance = min(abs(hue - 24.0), 360.0 - abs(hue - 24.0));
        float hueScore = jnlProtectDescending(hueDistance, 12.0, 48.0);
        float saturation = chroma / max(maximum, 0.000001);
        float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
        float cb = 0.5 - 0.168736 * color.r - 0.331264 * color.g + 0.5 * color.b;
        float cr = 0.5 + 0.5 * color.r - 0.418688 * color.g - 0.081312 * color.b;
        float ellipse = sqrt(pow((cb - 0.42) / 0.16, 2.0) + pow((cr - 0.595) / 0.13, 2.0));
        return clamp(
            hueScore *
            jnlProtectBand(saturation, 0.025, 0.09, 0.68, 0.92) *
            jnlProtectBand(luma, 0.035, 0.10, 0.88, 0.98) *
            jnlProtectDescending(ellipse, 0.42, 1.18),
            0.0,
            1.0
        );
    }

    kernel vec4 jnlSkinProtection(
        __sample originalPixel,
        __sample transformedPixel,
        float strength,
        vec4 bounds,
        vec4 aperture,
        float limitToAperture
    ) {
        vec2 uv = (destCoord() - bounds.xy) / bounds.zw;
        if (limitToAperture > 0.5 &&
            (uv.x < aperture.x || uv.x > aperture.x + aperture.z ||
             uv.y < aperture.y || uv.y > aperture.y + aperture.w)) return transformedPixel;

        // Classification uses a bounded perceptual copy, while the actual
        // blend stays in the extended linear working space. This preserves
        // LUT values below zero or above one for wide-gamut/16-bit output.
        vec3 originalLinear = clamp(originalPixel.rgb, 0.0, 1.0);
        vec3 original = mix(
            originalLinear * 12.92,
            1.055 * pow(originalLinear, vec3(1.0 / 2.4)) - 0.055,
            step(vec3(0.0031308), originalLinear)
        );
        float restore = clamp(strength, 0.0, 1.0) * jnlProtectSkin(original);
        vec3 outputLinear = mix(transformedPixel.rgb, originalPixel.rgb, restore);
        return vec4(outputLinear, transformedPixel.a);
    }
    """

    private static let flatFieldKernelSource = """
    kernel vec4 jnlFlatField(
        __sample source,
        __sample gain
    ) {
        // Deliberately retain extended linear values. Density development and
        // the selected output format decide later where clipping belongs.
        return vec4(source.rgb * max(gain.rgb, vec3(0.0)), source.a);
    }
    """
}
