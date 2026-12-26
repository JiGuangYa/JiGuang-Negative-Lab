import Foundation

/// A small, platform independent linear-light RGB raster.
///
/// Decoders hand the stitching engine their untouched RAW samples after the
/// camera transfer function has been removed.  Alpha is deliberately absent
/// because a transparent sample has no useful meaning in density space.
public struct LinearRGBImage: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var pixels: [Float]

    public init(width: Int, height: Int, pixels: [Float]) throws {
        guard width > 0, height > 0, width <= Int.max / height,
              width * height <= Int.max / 3 else {
            throw StitchingError.invalidDimensions
        }
        guard pixels.count == width * height * 3,
              pixels.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw StitchingError.invalidPixels
        }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, repeating color: RGBValue) throws {
        let value = [Float(color.red), Float(color.green), Float(color.blue)]
        guard value.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw StitchingError.invalidPixels
        }
        try self.init(width: width, height: height,
                     pixels: Array(repeating: value, count: width * height).flatMap { $0 })
    }

    public func value(x: Int, y: Int) -> SIMD3<Float> {
        let offset = (y * width + x) * 3
        return SIMD3(pixels[offset], pixels[offset + 1], pixels[offset + 2])
    }

    public func sampled(x: Double, y: Double) -> SIMD3<Float>? {
        guard x >= 0, y >= 0, x < Double(width), y < Double(height) else { return nil }
        let x0 = min(width - 1, max(0, Int(floor(x))))
        let y0 = min(height - 1, max(0, Int(floor(y))))
        let x1 = min(width - 1, x0 + 1)
        let y1 = min(height - 1, y0 + 1)
        let fx = Float(x - Double(x0))
        let fy = Float(y - Double(y0))
        let top = value(x: x0, y: y0) + (value(x: x1, y: y0) - value(x: x0, y: y0)) * fx
        let bottom = value(x: x0, y: y1) + (value(x: x1, y: y1) - value(x: x0, y: y1)) * fx
        return top + (bottom - top) * fy
    }

    /// A preview used for registration.  Averaging in the linear domain keeps
    /// phase/correlation independent of the display transfer function.
    public func reduced(maxDimension: Int) throws -> LinearRGBImage {
        guard maxDimension > 0 else { throw StitchingError.invalidDimensions }
        let longest = max(width, height)
        guard longest > maxDimension else { return self }
        let factor = Double(longest) / Double(maxDimension)
        let outputWidth = max(1, Int((Double(width) / factor).rounded()))
        let outputHeight = max(1, Int((Double(height) / factor).rounded()))
        var result = [Float](repeating: 0, count: outputWidth * outputHeight * 3)
        for y in 0..<outputHeight {
            let sy = (Double(y) + 0.5) * Double(height) / Double(outputHeight) - 0.5
            for x in 0..<outputWidth {
                let sx = (Double(x) + 0.5) * Double(width) / Double(outputWidth) - 0.5
                let p = sampled(x: sx, y: sy) ?? .zero
                let offset = (y * outputWidth + x) * 3
                result[offset] = p.x
                result[offset + 1] = p.y
                result[offset + 2] = p.z
            }
        }
        return try LinearRGBImage(width: outputWidth, height: outputHeight, pixels: result)
    }
}

public enum StitchingError: Error, Equatable, Sendable {
    case invalidDimensions
    case invalidPixels
    case invalidPartCount
    case dimensionsDiffer
    case insufficientOverlap
    case registrationFailed
    case cancelled
}

/// The affine mapping from a part to the first shot.  A point in a part is
/// transformed as `R(scale * point) + translation` around the part's centre.
public struct StitchTransform: Codable, Hashable, Sendable {
    public var translationX: Double
    public var translationY: Double
    public var rotationDegrees: Double
    public var scale: Double

    public init(translationX: Double = 0, translationY: Double = 0,
                rotationDegrees: Double = 0, scale: Double = 1) {
        self.translationX = translationX
        self.translationY = translationY
        self.rotationDegrees = rotationDegrees
        self.scale = scale
    }

    public static let identity = StitchTransform()

    public func applying(to point: SIMD2<Double>, width: Int, height: Int) -> SIMD2<Double> {
        let centre = SIMD2(Double(width - 1) / 2, Double(height - 1) / 2)
        let radians = rotationDegrees * .pi / 180
        let c = cos(radians) * scale
        let s = sin(radians) * scale
        let p = point - centre
        return SIMD2(c * p.x - s * p.y + centre.x + translationX,
                     s * p.x + c * p.y + centre.y + translationY)
    }

    public func inverse(_ point: SIMD2<Double>, width: Int, height: Int) -> SIMD2<Double> {
        let centre = SIMD2(Double(width - 1) / 2, Double(height - 1) / 2)
        let radians = rotationDegrees * .pi / 180
        let c = cos(radians) / scale
        let s = sin(radians) / scale
        let p = point - centre - SIMD2(translationX, translationY)
        return SIMD2(c * p.x + s * p.y + centre.x,
                     -s * p.x + c * p.y + centre.y)
    }

    public var displacement: Double {
        hypot(translationX, translationY)
    }
}

public struct StitchRegistration: Codable, Hashable, Sendable {
    public var transform: StitchTransform
    public var overlapFraction: Double
    public var residualPixels: Double
    public var confidence: Double

    public init(transform: StitchTransform, overlapFraction: Double,
                residualPixels: Double, confidence: Double) {
        self.transform = transform
        self.overlapFraction = overlapFraction
        self.residualPixels = residualPixels
        self.confidence = confidence
    }
}

public struct StitchPart: Codable, Hashable, Sendable {
    public var identifier: String
    public var image: LinearRGBImage
    /// Optional exposure metadata. It is not used by normal stitching, but is
    /// retained in the side-note so a bracket can be audited later.
    public var exposureEV: Double?
    public var capturedAt: Date?
    public var sourceURL: String?

    public init(identifier: String, image: LinearRGBImage, exposureEV: Double? = nil,
                capturedAt: Date? = nil, sourceURL: String? = nil) {
        self.identifier = identifier
        self.image = image
        self.exposureEV = exposureEV
        self.capturedAt = capturedAt
        self.sourceURL = sourceURL
    }
}

public struct StitchMetadata: Codable, Hashable, Sendable {
    public var operation: String
    public var partIdentifiers: [String]
    public var note: String
    public var createdAt: Date

    public init(operation: String, partIdentifiers: [String], note: String,
                createdAt: Date = .now) {
        self.operation = operation
        self.partIdentifiers = partIdentifiers
        self.note = note
        self.createdAt = createdAt
    }
}

public struct StitchResult: Sendable {
    public var image: LinearRGBImage
    public var registrations: [StitchRegistration]
    public var metadata: StitchMetadata

    public init(image: LinearRGBImage, registrations: [StitchRegistration], metadata: StitchMetadata) {
        self.image = image
        self.registrations = registrations
        self.metadata = metadata
    }
}

public struct StitchOptions: Codable, Hashable, Sendable {
    public var minimumOverlap: Double
    public var maximumRegistrationResidual: Double
    public var registrationPreviewDimension: Int
    public var tileSize: Int
    public var flatField: LinearRGBImage?

    public init(minimumOverlap: Double = 0.08,
                maximumRegistrationResidual: Double = 2.0,
                registrationPreviewDimension: Int = 96,
                tileSize: Int = 1024,
                flatField: LinearRGBImage? = nil) {
        self.minimumOverlap = min(0.9, max(0.001, minimumOverlap))
        self.maximumRegistrationResidual = max(0.05, maximumRegistrationResidual)
        self.registrationPreviewDimension = max(16, registrationPreviewDimension)
        self.tileSize = max(64, tileSize)
        self.flatField = flatField
    }
}

public struct ExposureBracket: Codable, Hashable, Sendable {
    public var identifier: String
    public var image: LinearRGBImage
    /// Relative exposure in stops. The value is subtracted before blending.
    public var exposureEV: Double

    public init(identifier: String, image: LinearRGBImage, exposureEV: Double) {
        self.identifier = identifier
        self.image = image
        self.exposureEV = exposureEV
    }
}

public struct ExposureMergeOptions: Codable, Hashable, Sendable {
    public var minimumWeight: Double
    public var lowClip: Double
    public var highClip: Double
    public var noiseFloor: Double
    public var minimumOverlap: Double
    public var registrationPreviewDimension: Int

    public init(minimumWeight: Double = 0.0001, lowClip: Double = 0.01,
                highClip: Double = 0.98, noiseFloor: Double = 0.0001,
                minimumOverlap: Double = 0.12, registrationPreviewDimension: Int = 96) {
        self.minimumWeight = max(0, minimumWeight)
        self.lowClip = min(0.25, max(0, lowClip))
        self.highClip = min(1, max(self.lowClip + 0.05, highClip))
        self.noiseFloor = max(0, noiseFloor)
        self.minimumOverlap = min(0.9, max(0.001, minimumOverlap))
        self.registrationPreviewDimension = max(16, registrationPreviewDimension)
    }
}

public struct ExposureMergeResult: Sendable {
    public var image: LinearRGBImage
    public var registrations: [StitchRegistration]
    public var metadata: StitchMetadata
    public var contributingSamples: Int

    public init(image: LinearRGBImage, registrations: [StitchRegistration], metadata: StitchMetadata,
                contributingSamples: Int) {
        self.image = image
        self.registrations = registrations
        self.metadata = metadata
        self.contributingSamples = contributingSamples
    }
}

public struct CaptureCandidate: Codable, Hashable, Sendable {
    public var identifier: String
    public var capturedAt: Date?
    public var exposureEV: Double?
    public var image: LinearRGBImage?

    public init(identifier: String, capturedAt: Date? = nil, exposureEV: Double? = nil,
                image: LinearRGBImage? = nil) {
        self.identifier = identifier
        self.capturedAt = capturedAt
        self.exposureEV = exposureEV
        self.image = image
    }
}

public enum CaptureGroupKind: String, Codable, Hashable, Sendable {
    case stitch
    case exposureMerge
}

public struct CaptureGroupSuggestion: Codable, Hashable, Sendable {
    public var kind: CaptureGroupKind
    public var identifiers: [String]
    public var confidence: Double
    public var reason: String

    public init(kind: CaptureGroupKind, identifiers: [String], confidence: Double, reason: String) {
        self.kind = kind
        self.identifiers = identifiers
        self.confidence = confidence
        self.reason = reason
    }
}

public struct CaptureGroupingOptions: Codable, Hashable, Sendable {
    public var maximumGap: TimeInterval
    public var minimumCorrelation: Double
    public var minimumExposureSpan: Double

    public init(maximumGap: TimeInterval = 90, minimumCorrelation: Double = 0.62,
                minimumExposureSpan: Double = 1.0) {
        self.maximumGap = max(1, maximumGap)
        self.minimumCorrelation = min(0.99, max(0.1, minimumCorrelation))
        self.minimumExposureSpan = max(0.1, minimumExposureSpan)
    }
}

/// CPU reference implementation shared by macOS and Windows. It intentionally
/// avoids Core Image, Metal, OpenCV and platform file APIs so both decoders can
/// feed exactly the same density-domain algorithm.
public enum FilmCaptureEngine {
    public static func register(_ source: LinearRGBImage, to reference: LinearRGBImage,
                                previewDimension: Int = 96,
                                minimumOverlap: Double = 0.08) throws -> StitchRegistration {
        guard source.width == reference.width, source.height == reference.height else {
            throw StitchingError.dimensionsDiffer
        }
        let sourcePreview = try source.reduced(maxDimension: previewDimension)
        let referencePreview = try reference.reduced(maxDimension: previewDimension)
        let scaleX = Double(source.width) / Double(sourcePreview.width)
        let scaleY = Double(source.height) / Double(sourcePreview.height)
        guard abs(scaleX - scaleY) < 0.02 else { throw StitchingError.registrationFailed }
        let previewScale = (scaleX + scaleY) / 2
        let coarse = coarseTranslation(sourcePreview, referencePreview)
        let initial = StitchTransform(translationX: coarse.x * previewScale,
                                     translationY: coarse.y * previewScale)
        let transformed = refine(source, reference, initial: initial, previewDimension: previewDimension)
        let overlap = overlapFraction(source, transformed.transform, width: reference.width, height: reference.height)
        guard overlap >= minimumOverlap else { throw StitchingError.insufficientOverlap }
        guard transformed.residual <= 2.0 else { throw StitchingError.registrationFailed }
        let confidence = max(0, min(1, transformed.correlation * overlap))
        return StitchRegistration(transform: transformed.transform, overlapFraction: overlap,
                                  residualPixels: transformed.residual, confidence: confidence)
    }

    public static func stitch(_ parts: [StitchPart], options: StitchOptions = StitchOptions(),
                              progress: ((Double) -> Void)? = nil,
                              isCancelled: (() -> Bool)? = nil) throws -> StitchResult {
        guard (2...9).contains(parts.count) else { throw StitchingError.invalidPartCount }
        guard parts.allSatisfy({ $0.image.width == parts[0].image.width && $0.image.height == parts[0].image.height }) else {
            throw StitchingError.dimensionsDiffer
        }
        try checkCancelled(isCancelled)
        let images = parts.map { corrected($0.image, flatField: options.flatField) }
        var registrations = [StitchRegistration(transform: .identity, overlapFraction: 1,
                                                 residualPixels: 0, confidence: 1)]
        progress?(0.05)
        for index in 1..<images.count {
            try checkCancelled(isCancelled)
            let registration = try register(images[index], to: images[0],
                                            previewDimension: options.registrationPreviewDimension,
                                            minimumOverlap: options.minimumOverlap)
            guard registration.residualPixels <= options.maximumRegistrationResidual else {
                throw StitchingError.registrationFailed
            }
            registrations.append(registration)
            progress?(0.05 + Double(index) / Double(images.count) * 0.45)
        }

        let corrections = images.enumerated().map { index, image in
            index == 0 ? ChannelCorrection.identity : equalization(image, reference: images[0],
                                                                    transform: registrations[index].transform,
                                                                    minimumOverlap: options.minimumOverlap)
        }
        let bounds = canvasBounds(images: images, registrations: registrations)
        let width = max(1, Int(ceil(bounds.maxX - bounds.minX)))
        let height = max(1, Int(ceil(bounds.maxY - bounds.minY)))
        guard width <= Int.max / height, width * height <= Int.max / 3 else {
            throw StitchingError.invalidDimensions
        }
        var output = [Float](repeating: 0, count: width * height * 3)
        let tile = max(64, options.tileSize)
        for firstY in stride(from: 0, to: height, by: tile) {
            try checkCancelled(isCancelled)
            let endY = min(height, firstY + tile)
            for y in firstY..<endY {
                let worldY = bounds.minY + Double(y) + 0.5
                for x in 0..<width {
                    let worldX = bounds.minX + Double(x) + 0.5
                    var sum = SIMD3<Float>.zero
                    var total: Float = 0
                    for index in images.indices {
                        let transform = registrations[index].transform
                        let sourcePoint = transform.inverse(SIMD2(worldX, worldY), width: images[index].width,
                                                           height: images[index].height)
                        guard let value = images[index].sampled(x: sourcePoint.x, y: sourcePoint.y) else { continue }
                        let weight = featherWeight(sourcePoint, width: images[index].width, height: images[index].height)
                        let adjusted = corrections[index].apply(value)
                        sum += adjusted * weight
                        total += weight
                    }
                    let offset = (y * width + x) * 3
                    if total > 0 {
                        let value = sum / total
                        output[offset] = max(0, value.x)
                        output[offset + 1] = max(0, value.y)
                        output[offset + 2] = max(0, value.z)
                    }
                }
            }
            progress?(0.5 + Double(endY) / Double(height) * 0.5)
        }
        try checkCancelled(isCancelled)
        let image = try LinearRGBImage(width: width, height: height, pixels: output)
        let names = parts.map(\.identifier)
        let note = "拼接翻拍由 \(names.joined(separator: "、")) 组成；原片保持不变。"
        return StitchResult(image: image, registrations: registrations,
                            metadata: StitchMetadata(operation: "stitch", partIdentifiers: names, note: note))
    }

    public static func merge(_ bracket: [ExposureBracket], options: ExposureMergeOptions = ExposureMergeOptions(),
                             progress: ((Double) -> Void)? = nil,
                             isCancelled: (() -> Bool)? = nil) throws -> ExposureMergeResult {
        guard (2...5).contains(bracket.count) else { throw StitchingError.invalidPartCount }
        guard bracket.allSatisfy({ $0.image.width == bracket[0].image.width && $0.image.height == bracket[0].image.height }) else {
            throw StitchingError.dimensionsDiffer
        }
        try checkCancelled(isCancelled)
        var registrations = [StitchRegistration(transform: .identity, overlapFraction: 1,
                                                 residualPixels: 0, confidence: 1)]
        progress?(0.05)
        for index in 1..<bracket.count {
            try checkCancelled(isCancelled)
            let item = try register(bracket[index].image, to: bracket[0].image,
                                    previewDimension: options.registrationPreviewDimension,
                                    minimumOverlap: options.minimumOverlap)
            registrations.append(item)
            progress?(0.05 + Double(index) / Double(bracket.count) * 0.45)
        }
        let width = bracket[0].image.width
        let height = bracket[0].image.height
        var output = [Float](repeating: 0, count: width * height * 3)
        var contributing = 0
        for y in 0..<height {
            try checkCancelled(isCancelled)
            for x in 0..<width {
                let point = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                var sum = SIMD3<Float>.zero
                var denominator: Float = 0
                var fallback = SIMD3<Float>.zero
                var fallbackWeight: Float = -1
                for index in bracket.indices {
                    let item = bracket[index]
                    let sourcePoint = registrations[index].transform.inverse(point, width: width, height: height)
                    guard let sample = item.image.sampled(x: sourcePoint.x, y: sourcePoint.y) else { continue }
                    let normalized = sample / Float(pow(2, item.exposureEV))
                    let weight = hdrWeight(sample, low: options.lowClip, high: options.highClip,
                                           noiseFloor: options.noiseFloor)
                    let luminance = max(0.000001, Double((sample.x + sample.y + sample.z) / 3))
                    if Float(luminance) > fallbackWeight {
                        fallbackWeight = Float(luminance)
                        fallback = normalized
                    }
                    if Double(weight) > options.minimumWeight {
                        sum += normalized * weight
                        denominator += weight
                    }
                }
                let offset = (y * width + x) * 3
                if denominator > 0 {
                    let result = sum / denominator
                    output[offset] = max(0, result.x)
                    output[offset + 1] = max(0, result.y)
                    output[offset + 2] = max(0, result.z)
                    contributing += 1
                } else {
                    output[offset] = max(0, fallback.x)
                    output[offset + 1] = max(0, fallback.y)
                    output[offset + 2] = max(0, fallback.z)
                }
            }
            progress?(0.5 + Double(y + 1) / Double(height) * 0.5)
        }
        let image = try LinearRGBImage(width: width, height: height, pixels: output)
        let names = bracket.map(\.identifier)
        let note = "包围曝光合并由 \(names.joined(separator: "、")) 组成；近黑和溢出像素已降低权重。"
        return ExposureMergeResult(image: image, registrations: registrations,
                                   metadata: StitchMetadata(operation: "exposureMerge", partIdentifiers: names, note: note),
                                   contributingSamples: contributing)
    }

    public static func suggestGroups(_ candidates: [CaptureCandidate],
                                     options: CaptureGroupingOptions = CaptureGroupingOptions()) -> [CaptureGroupSuggestion] {
        guard candidates.count >= 2 else { return [] }
        let ordered = candidates.enumerated().sorted { lhs, rhs in
            switch (lhs.element.capturedAt, rhs.element.capturedAt) {
            case let (a?, b?): return a == b ? lhs.offset < rhs.offset : a < b
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
        var groups = [[CaptureCandidate]]()
        var current = [ordered[0]]
        for candidate in ordered.dropFirst() {
            let close: Bool
            if let a = current.last?.capturedAt, let b = candidate.capturedAt {
                close = b.timeIntervalSince(a) <= options.maximumGap
            } else {
                close = true
            }
            if close && current.count < 9 {
                current.append(candidate)
            } else {
                groups.append(current)
                current = [candidate]
            }
        }
        groups.append(current)
        var result = [CaptureGroupSuggestion]()
        for group in groups where group.count >= 2 {
            let exposureValues = group.compactMap(\.exposureEV)
            if group.count <= 5, let low = exposureValues.min(), let high = exposureValues.max(),
               high - low >= options.minimumExposureSpan {
                let confidence = min(1, 0.55 + (high - low) / 8)
                result.append(CaptureGroupSuggestion(kind: .exposureMerge,
                                                      identifiers: group.map(\.identifier),
                                                      confidence: confidence,
                                                      reason: "曝光相差 \(String(format: "%.1f", high - low)) 档，建议合并"))
                continue
            }
            guard group.count <= 9 else { continue }
            var correlations = [Double]()
            for index in 1..<group.count {
                guard let a = group[index - 1].image, let b = group[index].image,
                      a.width == b.width, a.height == b.height else { continue }
                correlations.append(correlation(a, b, transform: .identity))
            }
            let score = correlations.isEmpty ? 0.5 : correlations.reduce(0, +) / Double(correlations.count)
            if score >= options.minimumCorrelation {
                result.append(CaptureGroupSuggestion(kind: .stitch,
                                                      identifiers: group.map(\.identifier),
                                                      confidence: min(1, score),
                                                      reason: "(group.count) 张画面有重叠，建议拼接"))
            }
        }
        return result
    }
}

private struct ChannelCorrection: Sendable {
    var gain: SIMD3<Float>
    var bias: SIMD3<Float>
    static let identity = ChannelCorrection(gain: SIMD3(repeating: 1), bias: .zero)
    func apply(_ value: SIMD3<Float>) -> SIMD3<Float> {
        let result = value * gain + bias
        return SIMD3(max(0, result.x), max(0, result.y), max(0, result.z))
    }
}

private struct Bounds {
    var minX: Double
    var minY: Double
    var maxX: Double
    var maxY: Double
}

private func checkCancelled(_ isCancelled: (() -> Bool)?) throws {
    if isCancelled?() == true { throw StitchingError.cancelled }
}

private func corrected(_ image: LinearRGBImage, flatField: LinearRGBImage?) -> LinearRGBImage {
    guard let flatField, flatField.width == image.width, flatField.height == image.height else { return image }
    var output = image.pixels
    for index in stride(from: 0, to: output.count, by: 3) {
        let map = SIMD3(flatField.pixels[index], flatField.pixels[index + 1], flatField.pixels[index + 2])
        let value = SIMD3(output[index], output[index + 1], output[index + 2])
        let gain = SIMD3(1 / max(0.000001, map.x), 1 / max(0.000001, map.y), 1 / max(0.000001, map.z))
        let corrected = value * gain
        output[index] = corrected.x
        output[index + 1] = corrected.y
        output[index + 2] = corrected.z
    }
    return try! LinearRGBImage(width: image.width, height: image.height, pixels: output)
}

private func coarseTranslation(_ source: LinearRGBImage, _ reference: LinearRGBImage) -> SIMD2<Double> {
    let width = min(source.width, reference.width)
    let height = min(source.height, reference.height)
    let maximumX = max(1, Int(Double(width) * 0.42))
    let maximumY = max(1, Int(Double(height) * 0.42))
    var best = -Double.infinity
    var result = SIMD2<Double>.zero
    let step = max(1, min(width, height) / 64)
    for dy in stride(from: -maximumY, through: maximumY, by: step) {
        for dx in stride(from: -maximumX, through: maximumX, by: step) {
            let score = correlation(source, reference, transform: StitchTransform(translationX: Double(dx), translationY: Double(dy)), step: step)
            if score > best { best = score; result = SIMD2(Double(dx), Double(dy)) }
        }
    }
    return result
}

private struct RefinedRegistration {
    var transform: StitchTransform
    var residual: Double
    var correlation: Double
}

private func refine(_ source: LinearRGBImage, _ reference: LinearRGBImage, initial: StitchTransform,
                    previewDimension: Int) -> RefinedRegistration {
    let reducedSource = try? source.reduced(maxDimension: previewDimension)
    let reducedReference = try? reference.reduced(maxDimension: previewDimension)
    let scale = reducedSource.map { Double(source.width) / Double($0.width) } ?? 1
    let initialPreview = StitchTransform(translationX: initial.translationX / scale,
                                         translationY: initial.translationY / scale)
    let candidates = [0.0, -0.5, 0.5, -1.0, 1.0]
    var best = initialPreview
    var bestScore = -Double.infinity
    for rotation in stride(from: -5.0, through: 5.0, by: 0.5) {
        for scaleFactor in stride(from: 0.98, through: 1.0201, by: 0.005) {
            for dx in candidates {
                for dy in candidates {
                    let transform = StitchTransform(translationX: initialPreview.translationX + dx,
                                                    translationY: initialPreview.translationY + dy,
                                                    rotationDegrees: rotation, scale: scaleFactor)
                    let score = correlation(reducedSource ?? source, reducedReference ?? reference, transform: transform)
                    if score > bestScore { bestScore = score; best = transform }
                }
            }
        }
    }
    var refined = StitchTransform(translationX: best.translationX * scale,
                                  translationY: best.translationY * scale,
                                  rotationDegrees: best.rotationDegrees, scale: best.scale)
    var fullScore = correlation(source, reference, transform: refined, step: max(1, min(source.width, source.height) / 180))
    let fullStep = max(1, min(source.width, source.height) / 180)
    // Coordinate descent supplies subpixel translation and closes the coarse
    // rotation/scale grid.  Keeping each pass one-dimensional avoids a costly
    // four-dimensional search while still reaching the least-squares basin.
    for _ in 0..<2 {
        for delta in stride(from: -2.5, through: 2.5001, by: 0.1) {
            var candidate = refined
            candidate.translationX = refined.translationX + delta
            let score = correlation(source, reference, transform: candidate, step: fullStep)
            if score > fullScore { fullScore = score; refined = candidate }
        }
        for delta in stride(from: -2.5, through: 2.5001, by: 0.1) {
            var candidate = refined
            candidate.translationY = refined.translationY + delta
            let score = correlation(source, reference, transform: candidate, step: fullStep)
            if score > fullScore { fullScore = score; refined = candidate }
        }
        for delta in stride(from: -0.5, through: 0.5001, by: 0.05) {
            var candidate = refined
            candidate.rotationDegrees = refined.rotationDegrees + delta
            let score = correlation(source, reference, transform: candidate, step: fullStep)
            if score > fullScore { fullScore = score; refined = candidate }
        }
        for delta in stride(from: -0.01, through: 0.01001, by: 0.001) {
            var candidate = refined
            candidate.scale = min(1.03, max(0.97, refined.scale + delta))
            let score = correlation(source, reference, transform: candidate, step: fullStep)
            if score > fullScore { fullScore = score; refined = candidate }
        }
    }
    let residual = sqrt(max(0, 2 * (1 - min(1, fullScore))))
    return RefinedRegistration(transform: refined, residual: residual, correlation: fullScore)
}

private func correlation(_ source: LinearRGBImage, _ reference: LinearRGBImage,
                         transform: StitchTransform, step: Int = 1) -> Double {
    var valuesA = [Double](), valuesB = [Double]()
    let strideValue = max(1, step)
    let width = reference.width
    let height = reference.height
    let totalSamples = max(1, ((width + strideValue - 1) / strideValue) * ((height + strideValue - 1) / strideValue))
    for y in stride(from: 0, to: height, by: strideValue) {
        for x in stride(from: 0, to: width, by: strideValue) {
            let point = transform.inverse(SIMD2(Double(x) + 0.5, Double(y) + 0.5), width: source.width, height: source.height)
            guard let a = source.sampled(x: point.x, y: point.y) else { continue }
            let b = reference.value(x: x, y: y)
            valuesA.append(Double((a.x + a.y + a.z) / 3))
            valuesB.append(Double((b.x + b.y + b.z) / 3))
        }
    }
    guard valuesA.count > 16 else { return -1 }
    let meanA = valuesA.reduce(0, +) / Double(valuesA.count)
    let meanB = valuesB.reduce(0, +) / Double(valuesB.count)
    var numerator = 0.0, aa = 0.0, bb = 0.0
    for index in valuesA.indices {
        let a = valuesA[index] - meanA, b = valuesB[index] - meanB
        numerator += a * b
        aa += a * a
        bb += b * b
    }
    guard aa > 1e-14, bb > 1e-14 else { return -1 }
    // A high-contrast edge can correlate well after most of the picture has
    // fallen outside the overlap. Penalise that result so a smaller, well
    // supported overlap wins during the coarse phase correlation search.
    let overlap = Double(valuesA.count) / Double(totalSamples)
    return numerator / sqrt(aa * bb) * sqrt(overlap)
}

private func overlapFraction(_ image: LinearRGBImage, _ transform: StitchTransform,
                             width: Int, height: Int) -> Double {
    let sampleX = max(1, width / 32), sampleY = max(1, height / 32)
    var inside = 0, total = 0
    for y in stride(from: 0, to: height, by: sampleY) {
        for x in stride(from: 0, to: width, by: sampleX) {
            total += 1
            let point = transform.inverse(SIMD2(Double(x) + 0.5, Double(y) + 0.5), width: image.width, height: image.height)
            if point.x >= 0, point.y >= 0, point.x < Double(image.width), point.y < Double(image.height) { inside += 1 }
        }
    }
    return total == 0 ? 0 : Double(inside) / Double(total)
}

private func canvasBounds(images: [LinearRGBImage], registrations: [StitchRegistration]) -> Bounds {
    var result = Bounds(minX: 0, minY: 0, maxX: Double(images[0].width), maxY: Double(images[0].height))
    for index in 1..<images.count {
        let image = images[index]
        let points = [SIMD2(0.0, 0.0), SIMD2(Double(image.width), 0),
                      SIMD2(0, Double(image.height)), SIMD2(Double(image.width), Double(image.height))]
        for point in points {
            let transformed = registrations[index].transform.applying(to: point, width: image.width, height: image.height)
            result.minX = min(result.minX, transformed.x)
            result.minY = min(result.minY, transformed.y)
            result.maxX = max(result.maxX, transformed.x)
            result.maxY = max(result.maxY, transformed.y)
        }
    }
    return result
}

private func featherWeight(_ point: SIMD2<Double>, width: Int, height: Int) -> Float {
    let edge = min(min(point.x, Double(width) - point.x), min(point.y, Double(height) - point.y))
    let normalized = min(1.0, max(0.03, edge / max(8.0, Double(min(width, height)) * 0.12)))
    let smooth = normalized * normalized * (3 - 2 * normalized)
    return Float(smooth)
}

private func equalization(_ source: LinearRGBImage, reference: LinearRGBImage,
                          transform: StitchTransform, minimumOverlap: Double) -> ChannelCorrection {
    let sampleX = max(1, reference.width / 80), sampleY = max(1, reference.height / 80)
    var pairs = [(SIMD3<Double>, SIMD3<Double>)]()
    for y in stride(from: 0, to: reference.height, by: sampleY) {
        for x in stride(from: 0, to: reference.width, by: sampleX) {
            let p = transform.inverse(SIMD2(Double(x) + 0.5, Double(y) + 0.5), width: source.width, height: source.height)
            guard let candidate = source.sampled(x: p.x, y: p.y) else { continue }
            let expected = reference.value(x: x, y: y)
            pairs.append((SIMD3(Double(candidate.x), Double(candidate.y), Double(candidate.z)),
                          SIMD3(Double(expected.x), Double(expected.y), Double(expected.z))))
        }
    }
    guard Double(pairs.count) >= Double(reference.width * reference.height) * minimumOverlap / 200 else {
        return .identity
    }
    var gains = SIMD3<Float>(repeating: 1)
    var biases = SIMD3<Float>.zero
    for channel in 0..<3 {
        let values = pairs.map { pair -> (Double, Double) in
            let a = pair.0[channel], b = pair.1[channel]
            return (a, b)
        }.filter { $0.0 > 0.000001 && $0.1.isFinite }
        guard !values.isEmpty else { continue }
        let medianRatio = values.map { $0.1 / $0.0 }.sorted()[values.count / 2]
        let gain = min(4, max(0.25, medianRatio))
        let residuals = values.map { $0.1 - $0.0 * gain }.sorted()
        let bias = min(0.15, max(-0.15, residuals[residuals.count / 2]))
        gains[channel] = Float(gain)
        biases[channel] = Float(bias)
    }
    return ChannelCorrection(gain: gains, bias: biases)
}

private func hdrWeight(_ sample: SIMD3<Float>, low: Double, high: Double, noiseFloor: Double) -> Float {
    let values = [Double(sample.x), Double(sample.y), Double(sample.z)]
    var result = 0.0
    for value in values {
        guard value > low, value < high, value.isFinite else { continue }
        let triangle = min((value - low) / max(1e-9, 0.5 - low), (high - value) / max(1e-9, high - 0.5))
        let noise = noiseFloor * noiseFloor + max(0, value) * 0.002
        result += max(0, triangle) / noise
    }
    return Float(result / 3)
}

