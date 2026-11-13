import Foundation

public struct NormalizedRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let nearlyFullFrame = NormalizedRect(x: 0.03, y: 0.03, width: 0.94, height: 0.94)

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func clamped() -> NormalizedRect {
        let originX = min(1, max(0, x))
        let originY = min(1, max(0, y))
        return NormalizedRect(
            x: originX,
            y: originY,
            width: min(1 - originX, max(0, width)),
            height: min(1 - originY, max(0, height))
        )
    }

    /// Converts between bottom-left image coordinates and top-left display
    /// coordinates. Applying the transform twice returns the source rectangle.
    public func verticallyFlipped() -> NormalizedRect {
        NormalizedRect(
            x: x,
            y: 1 - maxY,
            width: width,
            height: height
        ).clamped()
    }

    public func oriented(quarterTurns: Int, horizontallyFlipped: Bool) -> NormalizedRect {
        let turns = ((quarterTurns % 4) + 4) % 4
        let rotated: NormalizedRect
        switch turns {
        case 1:
            rotated = NormalizedRect(x: 1 - maxY, y: x, width: height, height: width)
        case 2:
            rotated = NormalizedRect(x: 1 - maxX, y: 1 - maxY, width: width, height: height)
        case 3:
            rotated = NormalizedRect(x: y, y: 1 - maxX, width: height, height: width)
        default:
            rotated = self
        }

        guard horizontallyFlipped else { return rotated.clamped() }
        return NormalizedRect(
            x: 1 - rotated.maxX,
            y: rotated.y,
            width: rotated.width,
            height: rotated.height
        ).clamped()
    }

    /// Reverses `oriented(quarterTurns:horizontallyFlipped:)`, allowing a
    /// platform UI to edit a displayed guide and persist it in source space.
    public func unoriented(quarterTurns: Int, horizontallyFlipped: Bool) -> NormalizedRect {
        let unflipped: NormalizedRect
        if horizontallyFlipped {
            unflipped = NormalizedRect(
                x: 1 - maxX,
                y: y,
                width: width,
                height: height
            ).clamped()
        } else {
            unflipped = self
        }
        return unflipped.oriented(
            quarterTurns: -quarterTurns,
            horizontallyFlipped: false
        )
    }
}

public enum FilmApertureEdge: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case left
    case top
    case right
    case bottom

    public var id: String { rawValue }
}

/// User-facing insets use visual top/left coordinates while `NormalizedRect`
/// remains compatible with Core Image's bottom-left coordinate space.
public struct FilmApertureInsets: Codable, Hashable, Sendable {
    public static let minimumExtent = 0.06

    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double

    public init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public init(aperture: NormalizedRect) {
        let rect = aperture.clamped()
        left = rect.x
        top = 1 - rect.maxY
        right = 1 - rect.maxX
        bottom = rect.y
    }

    public func aperture(minimumExtent: Double = FilmApertureInsets.minimumExtent) -> NormalizedRect {
        let minimum = min(1, max(0.001, minimumExtent))
        let safeLeft = min(1 - minimum, max(0, left))
        let safeRight = min(1 - minimum - safeLeft, max(0, right))
        let safeTop = min(1 - minimum, max(0, top))
        let safeBottom = min(1 - minimum - safeTop, max(0, bottom))
        return NormalizedRect(
            x: safeLeft,
            y: safeBottom,
            width: 1 - safeLeft - safeRight,
            height: 1 - safeTop - safeBottom
        ).clamped()
    }

    public func setting(
        _ edge: FilmApertureEdge,
        to value: Double,
        minimumExtent: Double = FilmApertureInsets.minimumExtent
    ) -> FilmApertureInsets {
        let current = FilmApertureInsets(aperture: aperture(minimumExtent: minimumExtent))
        let minimum = min(1, max(0.001, minimumExtent))
        var updated = current

        switch edge {
        case .left:
            updated.left = min(1 - current.right - minimum, max(0, value))
        case .top:
            updated.top = min(1 - current.bottom - minimum, max(0, value))
        case .right:
            updated.right = min(1 - current.left - minimum, max(0, value))
        case .bottom:
            updated.bottom = min(1 - current.top - minimum, max(0, value))
        }
        return updated
    }
}

public struct RGBValue: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public var average: Double { (red + green + blue) / 3 }
}

public struct FilmBaseColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let fallback = FilmBaseColor(red: 0.92, green: 0.62, blue: 0.58)
}

public struct FilmAnalysis: Codable, Hashable, Sendable {
    /// 2: the macOS pipeline reads Core Image rasters top row first, so the
    /// automatic aperture is in bottom-left image coordinates. Version 1
    /// analyses written by macOS have it vertically mirrored.
    public static let currentVersion = 2

    public var version: Int
    public var aperture: NormalizedRect
    public var low: RGBValue
    public var high: RGBValue
    public var channelGamma: RGBValue
    public var filmBase: FilmBaseColor
    public var confidence: Double
    public var apertureSampleCount: Int
    public var filmBaseSampleCount: Int
    public var analyzedAt: Date
    /// Optional user correction. Missing in v0.4/v0.5 libraries and therefore
    /// decodes as nil without a migration.
    public var manualAperture: NormalizedRect?
    /// Optional full-precision linear statistics used by the v0.15 density
    /// engine. Legacy analyses decode with nil and keep their old renderer.
    public var densityStatistics: DensityStatistics?
    /// Identifies the exact flat-field map applied before this analysis. A nil
    /// value means the source was analyzed without flat-field correction.
    public var sourceFlatFieldRevision: UUID?

    public init(
        version: Int = FilmAnalysis.currentVersion,
        aperture: NormalizedRect,
        low: RGBValue,
        high: RGBValue,
        channelGamma: RGBValue,
        filmBase: FilmBaseColor,
        confidence: Double,
        apertureSampleCount: Int,
        filmBaseSampleCount: Int,
        analyzedAt: Date = .now,
        manualAperture: NormalizedRect? = nil,
        densityStatistics: DensityStatistics? = nil,
        sourceFlatFieldRevision: UUID? = nil
    ) {
        self.version = version
        self.aperture = aperture
        self.low = low
        self.high = high
        self.channelGamma = channelGamma
        self.filmBase = filmBase
        self.confidence = confidence
        self.apertureSampleCount = apertureSampleCount
        self.filmBaseSampleCount = filmBaseSampleCount
        self.analyzedAt = analyzedAt
        self.manualAperture = manualAperture
        self.densityStatistics = densityStatistics
        self.sourceFlatFieldRevision = sourceFlatFieldRevision
    }

    public var effectiveAperture: NormalizedRect {
        manualAperture ?? aperture
    }

    public var isManuallyAdjusted: Bool {
        manualAperture != nil
    }

    /// False when the aperture is only the detector's near-full-frame
    /// fallback, i.e. no film edge was found in the scan.
    public var hasDetectedAperture: Bool {
        manualAperture != nil || confidence >= FilmFrameAnalyzer.minimumApertureConfidence
    }

    public mutating func setManualAperture(_ aperture: NormalizedRect?) {
        manualAperture = aperture.map {
            FilmApertureInsets(aperture: $0).aperture()
        }
    }

    public static let fallback = FilmAnalysis(
        aperture: .nearlyFullFrame,
        low: RGBValue(red: 0.20, green: 0.05, blue: 0.20),
        high: RGBValue(red: 0.88, green: 0.72, blue: 0.78),
        channelGamma: RGBValue(red: 1, green: 1, blue: 1),
        filmBase: .fallback,
        confidence: 0,
        apertureSampleCount: 0,
        filmBaseSampleCount: 0,
        analyzedAt: Date(timeIntervalSince1970: 0)
    )
}

/// Pure pixel analysis shared by the macOS and Windows image pipelines.
/// The legacy byte-array overload reads a linear, bottom-first buffer. Core
/// Image's `render(toBitmap:)` writes the top row first, like WIC/PPM, so the
/// macOS pipeline passes `.topToBottom` explicitly. `RGBA8Image` uses
/// top-first storage with an explicit transfer function; all returned
/// apertures use bottom-left image coordinates.
public enum FilmFrameAnalyzer {
    /// Below this confidence the detected rectangle is replaced by
    /// `NormalizedRect.nearlyFullFrame`.
    public static let minimumApertureConfidence = 0.18

    public static func analyze(rgba8 pixels: [UInt8], width: Int, height: Int) -> FilmAnalysis {
        analyze(
            rgba8: pixels,
            width: width,
            height: height,
            transferFunction: .linearSRGB,
            rowOrder: .bottomToTop
        )
    }

    public static func analyze(
        _ image: RGBA8Image,
        transferFunction: RGBA8TransferFunction
    ) -> FilmAnalysis {
        analyze(
            rgba8: image.pixels,
            width: image.width,
            height: image.height,
            transferFunction: transferFunction,
            rowOrder: .topToBottom
        )
    }

    public static func analyze(
        rgba8 pixels: [UInt8],
        width: Int,
        height: Int,
        transferFunction: RGBA8TransferFunction,
        rowOrder: RGBA8RowOrder
    ) -> FilmAnalysis {
        guard width >= 32, height >= 24, pixels.count >= width * height * 4 else {
            return .fallback
        }

        let pixelCount = width * height
        var red = [Double](repeating: 0, count: pixelCount)
        var green = [Double](repeating: 0, count: pixelCount)
        var blue = [Double](repeating: 0, count: pixelCount)
        var luma = [Double](repeating: 0, count: pixelCount)

        for index in 0..<pixelCount {
            let offset = index * 4
            let r = perceptual(Double(pixels[offset]) / 255, transferFunction: transferFunction)
            let g = perceptual(Double(pixels[offset + 1]) / 255, transferFunction: transferFunction)
            let b = perceptual(Double(pixels[offset + 2]) / 255, transferFunction: transferFunction)
            red[index] = r
            green[index] = g
            blue[index] = b
            luma[index] = 0.2126 * r + 0.7152 * g + 0.0722 * b
        }

        let detected = detectAperture(luma: luma, width: width, height: height)
        let memoryAperture = detected.confidence >= minimumApertureConfidence ? detected.rect : .nearlyFullFrame
        let aperture = switch rowOrder {
        case .bottomToTop: memoryAperture
        case .topToBottom: memoryAperture.verticallyFlipped()
        }
        let insetX = max(1, Int(Double(width) * 0.01))
        let insetY = max(1, Int(Double(height) * 0.01))
        let minX = min(width - 2, max(1, Int(memoryAperture.x * Double(width)) + insetX))
        let maxX = max(minX + 1, min(width - 1, Int(memoryAperture.maxX * Double(width)) - insetX))
        let minY = min(height - 2, max(1, Int(memoryAperture.y * Double(height)) + insetY))
        let maxY = max(minY + 1, min(height - 1, Int(memoryAperture.maxY * Double(height)) - insetY))

        var roiRed: [Double] = []
        var roiGreen: [Double] = []
        var roiBlue: [Double] = []
        roiRed.reserveCapacity((maxX - minX) * (maxY - minY))
        roiGreen.reserveCapacity(roiRed.capacity)
        roiBlue.reserveCapacity(roiRed.capacity)

        for y in minY..<maxY {
            for x in minX..<maxX {
                let index = y * width + x
                roiRed.append(red[index])
                roiGreen.append(green[index])
                roiBlue.append(blue[index])
            }
        }

        guard roiRed.count > 200 else { return .fallback }

        let low = RGBValue(
            red: percentile(roiRed, fraction: 0.005),
            green: percentile(roiGreen, fraction: 0.005),
            blue: percentile(roiBlue, fraction: 0.005)
        )
        let high = RGBValue(
            red: percentile(roiRed, fraction: 0.995),
            green: percentile(roiGreen, fraction: 0.995),
            blue: percentile(roiBlue, fraction: 0.995)
        )
        let median = RGBValue(
            red: percentile(roiRed, fraction: 0.50),
            green: percentile(roiGreen, fraction: 0.50),
            blue: percentile(roiBlue, fraction: 0.50)
        )
        let normalizedMedian = RGBValue(
            red: clamp((high.red - median.red) / max(high.red - low.red, 0.001), 0.01, 0.99),
            green: clamp((high.green - median.green) / max(high.green - low.green, 0.001), 0.01, 0.99),
            blue: clamp((high.blue - median.blue) / max(high.blue - low.blue, 0.001), 0.01, 0.99)
        )
        let targetMedian = clamp(normalizedMedian.average, 0.18, 0.82)
        let gamma = RGBValue(
            red: clamp(log(targetMedian) / log(normalizedMedian.red), 0.50, 2.40),
            green: clamp(log(targetMedian) / log(normalizedMedian.green), 0.50, 2.40),
            blue: clamp(log(targetMedian) / log(normalizedMedian.blue), 0.50, 2.40)
        )

        let baseSamples = sampleFilmBase(
            red: red,
            green: green,
            blue: blue,
            width: width,
            height: height,
            aperture: memoryAperture
        )
        let filmBase: FilmBaseColor
        if baseSamples.red.count >= 16 {
            filmBase = FilmBaseColor(
                red: percentile(baseSamples.red, fraction: 0.75),
                green: percentile(baseSamples.green, fraction: 0.75),
                blue: percentile(baseSamples.blue, fraction: 0.75)
            )
        } else {
            filmBase = .fallback
        }

        return FilmAnalysis(
            aperture: aperture,
            low: low,
            high: high,
            channelGamma: gamma,
            filmBase: filmBase,
            confidence: detected.confidence,
            apertureSampleCount: roiRed.count,
            filmBaseSampleCount: baseSamples.red.count
        )
    }

    private static func detectAperture(
        luma: [Double],
        width: Int,
        height: Int
    ) -> (rect: NormalizedRect, confidence: Double) {
        let rowStart = max(1, Int(Double(width) * 0.10))
        let rowEnd = min(width - 1, Int(Double(width) * 0.98))
        let columnStart = max(1, Int(Double(height) * 0.08))
        let columnEnd = min(height - 1, Int(Double(height) * 0.92))

        var rowScores = [Double](repeating: 0, count: height)
        for y in 1..<height {
            var distances: [Double] = []
            distances.reserveCapacity(rowEnd - rowStart)
            for x in rowStart..<rowEnd {
                distances.append(min(0.40, abs(luma[y * width + x] - luma[(y - 1) * width + x])))
            }
            rowScores[y] = robustLineScore(distances)
        }

        var columnScores = [Double](repeating: 0, count: width)
        for x in 1..<width {
            var distances: [Double] = []
            distances.reserveCapacity(columnEnd - columnStart)
            for y in columnStart..<columnEnd {
                distances.append(min(0.40, abs(luma[y * width + x] - luma[y * width + x - 1])))
            }
            columnScores[x] = robustLineScore(distances)
        }

        rowScores = smoothed(rowScores)
        columnScores = smoothed(columnScores)

        let top = bestBoundary(
            scores: rowScores,
            range: Int(Double(height) * 0.06)..<Int(Double(height) * 0.38),
            expected: 0.14,
            dimension: height
        )
        let bottom = bestBoundary(
            scores: rowScores,
            range: Int(Double(height) * 0.62)..<Int(Double(height) * 0.96),
            expected: 0.87,
            dimension: height
        )
        let left = bestBoundary(
            scores: columnScores,
            range: Int(Double(width) * 0.04)..<Int(Double(width) * 0.38),
            expected: 0.18,
            dimension: width
        )
        let right = bestBoundary(
            scores: columnScores,
            // Camera-scanned 35mm frames often leave a bright carrier/leader line
            // at the extreme right. Stop before that outer edge so it cannot be
            // mistaken for the image aperture and contaminate Dmin sampling.
            range: Int(Double(width) * 0.62)..<Int(Double(width) * 0.96),
            expected: 0.94,
            dimension: width
        )

        let x = Double(left.index) / Double(max(width - 1, 1))
        let y = Double(top.index) / Double(max(height - 1, 1))
        let maxX = Double(right.index) / Double(max(width - 1, 1))
        let maxY = Double(bottom.index) / Double(max(height - 1, 1))
        let rect = NormalizedRect(x: x, y: y, width: maxX - x, height: maxY - y).clamped()
        let geometryIsPlausible = rect.width >= 0.52 && rect.width <= 0.94
            && rect.height >= 0.45 && rect.height <= 0.88
        let rawConfidence = (top.confidence + bottom.confidence + left.confidence + right.confidence) / 4
        return (rect, geometryIsPlausible ? rawConfidence : 0)
    }

    private static func bestBoundary(
        scores: [Double],
        range: Range<Int>,
        expected: Double,
        dimension: Int
    ) -> (index: Int, confidence: Double) {
        let valid = range.clamped(to: 1..<max(2, scores.count - 1))
        guard !valid.isEmpty else { return (max(1, min(scores.count - 2, Int(expected * Double(dimension)))), 0) }

        let candidates = valid.map { index -> (Int, Double) in
            let normalized = Double(index) / Double(max(dimension - 1, 1))
            let distance = (normalized - expected) / 0.18
            let prior = 0.74 + 0.26 * exp(-(distance * distance))
            return (index, scores[index] * prior)
        }
        let best = candidates.max { $0.1 < $1.1 } ?? (valid.lowerBound, 0)
        let candidateScores = candidates.map(\.1)
        let baseline = percentile(candidateScores, fraction: 0.50)
        let prominence = max(0, (best.1 - baseline) / max(best.1, 0.001))
        let strength = clamp(best.1 / 0.16, 0, 1)
        return (best.0, clamp(prominence * 0.70 + strength * 0.30, 0, 1))
    }

    private static func robustLineScore(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let median = percentile(values, fraction: 0.50)
        let upper = percentile(values, fraction: 0.75)
        return median * 0.68 + upper * 0.32
    }

    private static func smoothed(_ values: [Double]) -> [Double] {
        guard values.count >= 3 else { return values }
        var output = values
        for index in 1..<(values.count - 1) {
            output[index] = values[index - 1] * 0.25 + values[index] * 0.50 + values[index + 1] * 0.25
        }
        return output
    }

    private static func sampleFilmBase(
        red: [Double],
        green: [Double],
        blue: [Double],
        width: Int,
        height: Int,
        aperture: NormalizedRect
    ) -> (red: [Double], green: [Double], blue: [Double]) {
        var baseRed: [Double] = []
        var baseGreen: [Double] = []
        var baseBlue: [Double] = []
        let horizontalInset = 0.02
        let minFilmX = max(0, aperture.x + horizontalInset)
        let maxFilmX = min(1, aperture.maxX - horizontalInset)
        let topBand = max(0, aperture.y - 0.02)
        let bottomBand = min(1, aperture.maxY + 0.02)

        for y in 0..<height {
            for x in 0..<width {
                let normalizedX = Double(x) / Double(max(width - 1, 1))
                let normalizedY = Double(y) / Double(max(height - 1, 1))
                let isFilmBand = normalizedX > minFilmX && normalizedX < maxFilmX
                    && (normalizedY < topBand || normalizedY > bottomBand)
                guard isFilmBand else { continue }

                let index = y * width + x
                let r = red[index]
                let g = green[index]
                let b = blue[index]
                let maximum = max(r, g, b)
                let minimum = min(r, g, b)
                let saturation = maximum - minimum
                if r > 0.44, maximum < 0.995, saturation > 0.12, r - b > 0.12 {
                    baseRed.append(r)
                    baseGreen.append(g)
                    baseBlue.append(b)
                }
            }
        }
        return (baseRed, baseGreen, baseBlue)
    }

    private static func sRGBEncode(_ linear: Double) -> Double {
        if linear <= 0.003_130_8 { return max(0, linear) * 12.92 }
        return 1.055 * pow(max(0, linear), 1 / 2.4) - 0.055
    }

    private static func perceptual(
        _ value: Double,
        transferFunction: RGBA8TransferFunction
    ) -> Double {
        switch transferFunction {
        case .linearSRGB: sRGBEncode(value)
        case .sRGB: min(1, max(0, value))
        }
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(upper, max(lower, value))
    }

    private static func percentile(_ values: [Double], fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * fraction)))
        return sorted[index]
    }
}
