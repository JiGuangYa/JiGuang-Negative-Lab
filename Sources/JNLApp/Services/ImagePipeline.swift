import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Metal
import UniformTypeIdentifiers

enum ImagePipelineError: LocalizedError {
    case unsupportedImage(URL)
    case renderFailed
    case exportDestinationFailed
    case exportFinalizeFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedImage(let url): "无法读取图像：\(url.lastPathComponent)"
        case .renderFailed: "图像渲染失败"
        case .exportDestinationFailed: "无法创建导出文件"
        case .exportFinalizeFailed: "写入导出文件失败"
        }
    }
}

struct RenderedFrame: @unchecked Sendable {
    var image: CGImage
    var histogram: HistogramData
    var filmBase: FilmBaseColor
}

private struct NegativeProfile: Sendable {
    var low: SIMD3<Double>
    var high: SIMD3<Double>
    var channelGamma: SIMD3<Double>
    var filmBase: FilmBaseColor

    static let fallback = NegativeProfile(
        low: SIMD3(0.20, 0.05, 0.20),
        high: SIMD3(0.88, 0.72, 0.78),
        channelGamma: SIMD3(repeating: 1),
        filmBase: .fallback
    )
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
    private let negativeKernel: CIColorKernel?

    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(
                mtlDevice: device,
                options: [
                    .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB) as Any,
                    .outputColorSpace: CGColorSpace(name: CGColorSpace.displayP3) as Any,
                    .cacheIntermediates: true
                ]
            )
        } else {
            context = CIContext(options: [.useSoftwareRenderer: false])
        }

        negativeKernel = CIColorKernel(source: Self.negativeKernelSource)
    }

    func thumbnail(for asset: FilmAsset, maxDimension: CGFloat = 240) throws -> CGImage {
        let source = try sourceImage(at: asset.url, maxDimension: maxDimension)
        let rendered = process(source, asset: asset, estimateBase: asset.isConverted)
        return try makeCGImage(rendered.image, maxDimension: maxDimension)
    }

    func preview(for asset: FilmAsset, maxDimension: CGFloat = 1_800) throws -> RenderedFrame {
        let source = try sourceImage(at: asset.url, maxDimension: maxDimension)
        let rendered = process(source, asset: asset, estimateBase: asset.isConverted)
        let image = try makeCGImage(rendered.image, maxDimension: maxDimension)
        return RenderedFrame(
            image: image,
            histogram: histogram(from: rendered.image),
            filmBase: rendered.base
        )
    }

    func metadata(for url: URL) -> ImageMetadata {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return ImageMetadata() }

        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let make = tiff?[kCGImagePropertyTIFFMake] as? String ?? ""
        let model = tiff?[kCGImagePropertyTIFFModel] as? String ?? ""
        let lens = exif?[kCGImagePropertyExifLensModel] as? String ?? "未知镜头"

        return ImageMetadata(
            pixelWidth: width,
            pixelHeight: height,
            camera: [make, model].filter { !$0.isEmpty }.joined(separator: " "),
            lens: lens,
            capturedAt: nil
        )
    }

    func export(
        asset: FilmAsset,
        to destination: URL,
        format: UTType,
        quality: Double = 0.95
    ) throws {
        let source = try sourceImage(at: asset.url, maxDimension: nil)
        let rendered = process(source, asset: asset, estimateBase: asset.isConverted)
        let finalImage = try makeCGImage(rendered.image, maxDimension: nil)

        guard
            let destinationRef = CGImageDestinationCreateWithURL(
                destination as CFURL,
                format.identifier as CFString,
                1,
                nil
            )
        else { throw ImagePipelineError.exportDestinationFailed }

        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyColorModel: kCGImagePropertyColorModelRGB
        ]
        CGImageDestinationAddImage(destinationRef, finalImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destinationRef) else {
            throw ImagePipelineError.exportFinalizeFailed
        }
        context.clearCaches()
    }

    private func sourceImage(at url: URL, maxDimension: CGFloat?) throws -> CIImage {
        let ext = url.pathExtension.lowercased()

        if Self.rawExtensions.contains(ext), let raw = CIRAWFilter(imageURL: url) {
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
            guard let image = raw.outputImage else {
                throw ImagePipelineError.unsupportedImage(url)
            }
            return image.oriented(forExifOrientation: Int32(raw.orientation.rawValue))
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
        return image
    }

    private func process(
        _ source: CIImage,
        asset: FilmAsset,
        estimateBase: Bool
    ) -> (image: CIImage, base: FilmBaseColor) {
        var image = source
        var base = FilmBaseColor.fallback

        if asset.isConverted {
            let profile = estimateBase ? analyzeNegative(image) : .fallback
            base = profile.filmBase
            image = developNegative(image, profile: profile, adjustments: asset.adjustments)
        }

        let adjustments = asset.adjustments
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

        if !adjustments.preserveSprockets {
            let extent = image.extent
            let crop = CGRect(
                x: extent.minX + extent.width * 0.125,
                y: extent.minY + extent.height * 0.17,
                width: extent.width * 0.75,
                height: extent.height * 0.66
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

        return (image, base)
    }

    private func developNegative(
        _ image: CIImage,
        profile: NegativeProfile,
        adjustments: FilmAdjustments
    ) -> CIImage {
        guard let negativeKernel else {
            return image.applyingFilter("CIColorInvert")
        }

        let extent = image.extent
        let borderColor: SIMD3<Double>
        let paperColor: SIMD3<Double>

        switch adjustments.borderTone {
        case .warmWhite:
            borderColor = SIMD3(0.016, 0.014, 0.012)
            paperColor = SIMD3(0.93, 0.90, 0.84)
        case .charcoal:
            borderColor = SIMD3(0.010, 0.010, 0.011)
            paperColor = SIMD3(0.76, 0.77, 0.78)
        case .transparent:
            borderColor = SIMD3(0.035, 0.035, 0.038)
            paperColor = SIMD3(0.90, 0.90, 0.90)
        }

        let arguments: [Any] = [
            image,
            CIVector(x: profile.low.x, y: profile.low.y, z: profile.low.z, w: 0),
            CIVector(x: profile.high.x, y: profile.high.y, z: profile.high.z, w: 1),
            CIVector(
                x: profile.channelGamma.x * adjustments.gamma,
                y: profile.channelGamma.y * adjustments.gamma,
                z: profile.channelGamma.z * adjustments.gamma,
                w: 1
            ),
            0.42,
            CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
            adjustments.preserveSprockets ? 1.0 : 0.0,
            CIVector(x: borderColor.x, y: borderColor.y, z: borderColor.z, w: 1),
            CIVector(x: paperColor.x, y: paperColor.y, z: paperColor.z, w: 1)
        ]

        return negativeKernel.apply(extent: extent, arguments: arguments) ?? image
    }

    private func analyzeNegative(_ image: CIImage) -> NegativeProfile {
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

        var roiRed: [Double] = []
        var roiGreen: [Double] = []
        var roiBlue: [Double] = []
        var baseRed: [Double] = []
        var baseGreen: [Double] = []
        var baseBlue: [Double] = []

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let r = sRGBEncode(Double(pixels[offset]) / 255)
                let g = sRGBEncode(Double(pixels[offset + 1]) / 255)
                let b = sRGBEncode(Double(pixels[offset + 2]) / 255)

                let normalizedX = Double(x) / Double(width - 1)
                let normalizedY = Double(y) / Double(height - 1)
                let isAperture = normalizedX > 0.18 && normalizedX < 0.94
                    && normalizedY > 0.13 && normalizedY < 0.87

                if isAperture {
                    roiRed.append(r)
                    roiGreen.append(g)
                    roiBlue.append(b)
                }

                let isFilmBand = normalizedX > 0.16 && normalizedX < 0.96
                    && (normalizedY < 0.115 || normalizedY > 0.885)
                let maximum = max(r, g, b)
                let minimum = min(r, g, b)
                let saturation = maximum - minimum

                if isFilmBand,
                   r > 0.48,
                   maximum < 0.995,
                   saturation > 0.14,
                   r - b > 0.16 {
                    baseRed.append(r)
                    baseGreen.append(g)
                    baseBlue.append(b)
                }
            }
        }

        guard roiRed.count > 200 else { return .fallback }

        let low = SIMD3(
            percentile(roiRed, fraction: 0.005),
            percentile(roiGreen, fraction: 0.005),
            percentile(roiBlue, fraction: 0.005)
        )
        let high = SIMD3(
            percentile(roiRed, fraction: 0.995),
            percentile(roiGreen, fraction: 0.995),
            percentile(roiBlue, fraction: 0.995)
        )
        let median = SIMD3(
            percentile(roiRed, fraction: 0.50),
            percentile(roiGreen, fraction: 0.50),
            percentile(roiBlue, fraction: 0.50)
        )
        let normalizedMedian = SIMD3(
            clamp((high.x - median.x) / max(high.x - low.x, 0.001), 0.01, 0.99),
            clamp((high.y - median.y) / max(high.y - low.y, 0.001), 0.01, 0.99),
            clamp((high.z - median.z) / max(high.z - low.z, 0.001), 0.01, 0.99)
        )
        let targetMedian = clamp(
            (normalizedMedian.x + normalizedMedian.y + normalizedMedian.z) / 3,
            0.18,
            0.82
        )
        let gamma = SIMD3(
            clamp(log(targetMedian) / log(normalizedMedian.x), 0.50, 2.40),
            clamp(log(targetMedian) / log(normalizedMedian.y), 0.50, 2.40),
            clamp(log(targetMedian) / log(normalizedMedian.z), 0.50, 2.40)
        )

        let filmBase: FilmBaseColor
        if baseRed.count > 20 {
            filmBase = FilmBaseColor(
                red: percentile(baseRed, fraction: 0.75),
                green: percentile(baseGreen, fraction: 0.75),
                blue: percentile(baseBlue, fraction: 0.75)
            )
        } else {
            filmBase = .fallback
        }

        return NegativeProfile(
            low: low,
            high: high,
            channelGamma: gamma,
            filmBase: filmBase
        )
    }

    private func sRGBEncode(_ linear: Double) -> Double {
        if linear <= 0.003_130_8 { return max(0, linear) * 12.92 }
        return 1.055 * pow(max(0, linear), 1 / 2.4) - 0.055
    }

    private func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(upper, max(lower, value))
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
        return result
    }

    private func percentile(_ values: [Double], fraction: Double) -> Double {
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * fraction)))
        return sorted[index]
    }

    private static let negativeKernelSource = """
    kernel vec4 jnlNegative(
        __sample pixel,
        vec4 low,
        vec4 high,
        vec4 curveGamma,
        float saturation,
        vec4 bounds,
        float preserveSprockets,
        vec4 borderColor,
        vec4 paperColor
    ) {
        vec3 linear = max(pixel.rgb, vec3(0.0));
        vec3 perceptual = mix(
            linear * 12.92,
            1.055 * pow(linear, vec3(1.0 / 2.4)) - 0.055,
            step(vec3(0.0031308), linear)
        );

        vec3 span = max(high.rgb - low.rgb, vec3(0.001));
        vec3 positive = clamp((high.rgb - perceptual) / span, 0.0, 1.0);
        positive = pow(positive, curveGamma.rgb);
        positive = positive * positive * (3.0 - 2.0 * positive);

        float luma = dot(positive, vec3(0.2126, 0.7152, 0.0722));
        positive = clamp(vec3(luma) + saturation * (positive - vec3(luma)), 0.0, 1.0);

        vec2 uv = (destCoord() - bounds.xy) / bounds.zw;
        if (preserveSprockets > 0.5 &&
            (uv.x < 0.18 || uv.x > 0.94 || uv.y < 0.13 || uv.y > 0.87)) {
            float sourceLuma = dot(perceptual, vec3(0.2126, 0.7152, 0.0722));
            float sourceChroma = max(perceptual.r, max(perceptual.g, perceptual.b))
                - min(perceptual.r, min(perceptual.g, perceptual.b));
            vec3 matte = borderColor.rgb;
            if (sourceLuma > 0.90 && sourceChroma < 0.14) matte = paperColor.rgb;
            return vec4(matte, pixel.a);
        }

        vec3 outputLinear = mix(
            positive / 12.92,
            pow((positive + 0.055) / 1.055, vec3(2.4)),
            step(vec3(0.04045), positive)
        );
        return vec4(outputLinear, pixel.a);
    }
    """
}
