import Foundation

/// Selects the physical model used to turn a captured negative into a positive.
///
/// `adaptiveLegacy` preserves JNL 0.14 and earlier renders. `densityV1` works in
/// relative optical density using the clear film base as Dmin and either a
/// sampled fully-exposed leader or a robust per-frame estimate as Dmax.
public enum NegativeConversionMethod: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case densityV1
    case adaptiveLegacy

    public var id: String { rawValue }
}

/// A reference sampled from the untouched linear scan before inversion.
/// The optional point is informative and only belongs to `sourceAssetID`; the
/// RGB value itself can be synchronized safely across a roll captured with a
/// fixed camera exposure and light source.
public struct DensityReference: Codable, Hashable, Sendable {
    public var linearRGB: RGBValue
    public var point: NormalizedPoint?
    public var sourceAssetID: UUID?
    /// The exact input correction present when the linear sample was read.
    /// nil means no flat field and remains compatible with v0.15 libraries.
    public var sourceFlatFieldRevision: UUID?
    public var sampledAt: Date

    public init(
        linearRGB: RGBValue,
        point: NormalizedPoint? = nil,
        sourceAssetID: UUID? = nil,
        sourceFlatFieldRevision: UUID? = nil,
        sampledAt: Date = .now
    ) {
        self.linearRGB = linearRGB.sanitizedLinearReference
        self.point = point?.clamped()
        self.sourceAssetID = sourceAssetID
        self.sourceFlatFieldRevision = sourceFlatFieldRevision
        self.sampledAt = sampledAt
    }

    public func withoutSpatialMarker() -> DensityReference {
        var copy = self
        copy.point = nil
        return copy
    }
}

/// Row-major 3×3 transform applied to relative dye densities. Identity leaves
/// camera RGB untouched. The type is public so calibrated camera/light/film
/// profiles can be added without changing the persisted schema again.
public struct DensityCrosstalkMatrix: Codable, Hashable, Sendable {
    public var row0: RGBValue
    public var row1: RGBValue
    public var row2: RGBValue

    public init(row0: RGBValue, row1: RGBValue, row2: RGBValue) {
        self.row0 = row0
        self.row1 = row1
        self.row2 = row2
    }

    public static let identity = DensityCrosstalkMatrix(
        row0: RGBValue(red: 1, green: 0, blue: 0),
        row1: RGBValue(red: 0, green: 1, blue: 0),
        row2: RGBValue(red: 0, green: 0, blue: 1)
    )

    /// Rejects non-finite/singular matrices and normalizes every row so a
    /// neutral density remains neutral. JNL does not ship speculative dye
    /// matrices; this gate protects future measured profiles and imported JSON.
    public var validatedForDensity: DensityCrosstalkMatrix {
        let values = [
            row0.red, row0.green, row0.blue,
            row1.red, row1.green, row1.blue,
            row2.red, row2.green, row2.blue
        ]
        guard values.allSatisfy(\.isFinite) else { return .identity }
        let sum0 = row0.red + row0.green + row0.blue
        let sum1 = row1.red + row1.green + row1.blue
        let sum2 = row2.red + row2.green + row2.blue
        guard abs(sum0) > 1e-6, abs(sum1) > 1e-6, abs(sum2) > 1e-6 else { return .identity }
        let normalized = DensityCrosstalkMatrix(
            row0: RGBValue(red: row0.red / sum0, green: row0.green / sum0, blue: row0.blue / sum0),
            row1: RGBValue(red: row1.red / sum1, green: row1.green / sum1, blue: row1.blue / sum1),
            row2: RGBValue(red: row2.red / sum2, green: row2.green / sum2, blue: row2.blue / sum2)
        )
        let determinant = normalized.row0.red * (
            normalized.row1.green * normalized.row2.blue
                - normalized.row1.blue * normalized.row2.green
        ) - normalized.row0.green * (
            normalized.row1.red * normalized.row2.blue
                - normalized.row1.blue * normalized.row2.red
        ) + normalized.row0.blue * (
            normalized.row1.red * normalized.row2.green
                - normalized.row1.green * normalized.row2.red
        )
        return determinant.isFinite && abs(determinant) >= 1e-6 ? normalized : .identity
    }

    public func applying(to value: RGBValue, strength: Double = 1) -> RGBValue {
        let amount = min(1, max(0, strength.isFinite ? strength : 0))
        let transformed = RGBValue(
            red: row0.red * value.red + row0.green * value.green + row0.blue * value.blue,
            green: row1.red * value.red + row1.green * value.green + row1.blue * value.blue,
            blue: row2.red * value.red + row2.green * value.green + row2.blue * value.blue
        )
        return RGBValue(
            red: value.red + (transformed.red - value.red) * amount,
            green: value.green + (transformed.green - value.green) * amount,
            blue: value.blue + (transformed.blue - value.blue) * amount
        )
    }
}

/// Physical references shared by frames from one fixed-exposure scan session.
/// A base sample alone already improves orange-mask normalization; a maximum-
/// density sample from a fully exposed leader makes the entire roll absolute.
public struct DensityCalibration: Codable, Hashable, Sendable {
    public var filmBase: DensityReference?
    public var maximumDensity: DensityReference?
    public var crosstalkMatrix: DensityCrosstalkMatrix?
    public var crosstalkStrength: Double?
    /// Per-channel density slopes relative to green, fitted from a
    /// ColorChecker together with `crosstalkMatrix`. Present only for a chart
    /// calibration, which switches to the white-anchored normalisation.
    public var channelSlope: RGBValue?
    /// How well the chart calibration fits; informational.
    public var colorChart: ColorChartFit?

    public init(
        filmBase: DensityReference? = nil,
        maximumDensity: DensityReference? = nil,
        crosstalkMatrix: DensityCrosstalkMatrix? = nil,
        crosstalkStrength: Double? = nil,
        channelSlope: RGBValue? = nil,
        colorChart: ColorChartFit? = nil
    ) {
        self.filmBase = filmBase
        self.maximumDensity = maximumDensity
        self.crosstalkMatrix = crosstalkMatrix
        self.crosstalkStrength = crosstalkStrength.map { min(1, max(0, $0.isFinite ? $0 : 0)) }
        self.channelSlope = channelSlope
        self.colorChart = colorChart
    }

    public var hasColorChartCalibration: Bool {
        crosstalkMatrix != nil && channelSlope != nil
    }

    /// Replaces only the chart calibration, keeping Dmin/Dmax references.
    public func settingColorChart(
        matrix: DensityCrosstalkMatrix?,
        channelSlope: RGBValue?,
        strength: Double?,
        fit: ColorChartFit?
    ) -> DensityCalibration {
        var copy = self
        copy.crosstalkMatrix = matrix
        copy.channelSlope = channelSlope
        copy.crosstalkStrength = strength.map { min(1, max(0, $0.isFinite ? $0 : 0)) }
        copy.colorChart = fit
        return copy
    }

    /// True when nothing is left to store.
    public var isEmpty: Bool {
        filmBase == nil && maximumDensity == nil && crosstalkMatrix == nil && channelSlope == nil
    }

    public var hasAnyManualReference: Bool {
        filmBase != nil || maximumDensity != nil
    }

    public var hasTwoPointCalibration: Bool {
        filmBase != nil && maximumDensity != nil
    }

    public func filmBaseReference(for flatFieldRevision: UUID?) -> DensityReference? {
        guard filmBase?.sourceFlatFieldRevision == flatFieldRevision else { return nil }
        return filmBase
    }

    public func maximumDensityReference(for flatFieldRevision: UUID?) -> DensityReference? {
        guard maximumDensity?.sourceFlatFieldRevision == flatFieldRevision else { return nil }
        return maximumDensity
    }

    public func hasAnyManualReference(for flatFieldRevision: UUID?) -> Bool {
        filmBaseReference(for: flatFieldRevision) != nil
            || maximumDensityReference(for: flatFieldRevision) != nil
    }

    public func hasTwoPointCalibration(for flatFieldRevision: UUID?) -> Bool {
        filmBaseReference(for: flatFieldRevision) != nil
            && maximumDensityReference(for: flatFieldRevision) != nil
    }

    /// Keeps physical RGB references while removing coordinates belonging to a
    /// different source frame (preset export and virtual-frame creation).
    public var withoutSpatialMarkers: DensityCalibration {
        DensityCalibration(
            filmBase: filmBase?.withoutSpatialMarker(),
            maximumDensity: maximumDensity?.withoutSpatialMarker(),
            crosstalkMatrix: crosstalkMatrix,
            crosstalkStrength: crosstalkStrength,
            channelSlope: channelSlope,
            colorChart: colorChart
        )
    }
}

/// Where a frame's automatic film-base (Dmin) anchor came from.
public enum DensityFilmBaseSource: String, Codable, Hashable, Sendable {
    /// A uniform band outside the picture aperture that touches the image edge
    /// and is brighter than everything inside the picture: unexposed base.
    case filmBorder
    /// No trustworthy border was visible, so the brightest pixels inside the
    /// picture stand in for the base. That is a lower bound on the real base
    /// (the darkest scene tone, not clear film) and is usually too dense.
    case frameHighlight
}

/// How a frame's automatic maximum-density (Dmax) anchor was chosen.
public enum DensityMaximumSource: String, Codable, Hashable, Sendable {
    /// The densest 1% of the picture, already close to the neutral axis.
    case densestRegion
    /// The densest region was coloured (a sunset sky, a lamp shade); a nearly
    /// as dense neutral highlight supplied the channel balance instead.
    case neutralHighlight
    /// The densest region was coloured and no neutral highlight was available;
    /// its tint was limited toward the frame's neutral axis.
    case chromaLimited
}

/// Robust automatic anchors measured from Float32 linear scan data. Keeping
/// these separate from legacy perceptual percentiles avoids 8-bit dark-end
/// quantization before the logarithm is evaluated.
public struct DensityStatistics: Codable, Hashable, Sendable {
    public var filmBaseLinear: RGBValue
    public var maximumDensityLinear: RGBValue
    public var apertureSampleCount: Int
    public var filmBaseSampleCount: Int
    /// nil for analyses written before the border was verified (0.15–0.17
    /// pre-release); such statistics render unchanged but never feed or
    /// receive a roll-level base.
    public var filmBaseSource: DensityFilmBaseSource?
    /// Per-channel 99.5th percentile of the picture, excluding illuminated
    /// holes. Clear base can never be darker than this, so it is the test an
    /// external (roll-level) base must pass for this frame.
    public var apertureHighlightLinear: RGBValue?
    public var maximumDensitySource: DensityMaximumSource?

    public init(
        filmBaseLinear: RGBValue,
        maximumDensityLinear: RGBValue,
        apertureSampleCount: Int,
        filmBaseSampleCount: Int,
        filmBaseSource: DensityFilmBaseSource? = nil,
        apertureHighlightLinear: RGBValue? = nil,
        maximumDensitySource: DensityMaximumSource? = nil
    ) {
        self.filmBaseLinear = filmBaseLinear.sanitizedLinearReference
        self.maximumDensityLinear = maximumDensityLinear.sanitizedLinearReference
        self.apertureSampleCount = max(0, apertureSampleCount)
        self.filmBaseSampleCount = max(0, filmBaseSampleCount)
        self.filmBaseSource = filmBaseSource
        self.apertureHighlightLinear = apertureHighlightLinear?.sanitizedLinearReference
        self.maximumDensitySource = maximumDensitySource
    }

    /// The frame measured its own clear base. Legacy statistics without a
    /// source keep their 0.15 meaning: any border sample counted.
    public var hasOwnFilmBorder: Bool {
        filmBaseSource.map { $0 == .filmBorder } ?? (filmBaseSampleCount > 0)
    }
}

/// Automatic film-base anchor shared by the frames of one roll and scan
/// session. Clear base is identical along a roll, so frames scanned without a
/// visible border (tight crops, strip slices) can reuse the base measured on
/// sibling frames that show one. It is derived data, never persisted as a
/// calibration, and it never overrides a frame's own verified border or a
/// manual `DensityCalibration` sample.
public struct RollDensityReference: Codable, Hashable, Sendable {
    /// Sibling bases more than this far from the roll median (≈ ±8%, 0.03 D)
    /// suggest a different exposure or light and are left out.
    static let agreementTolerance = log(1.08)
    /// A frame whose picture is brighter than the roll base by more than this
    /// in any channel was scanned brighter and cannot use it.
    static let frameDominanceTolerance = 1.2

    public var filmBaseLinear: RGBValue
    public var contributingFrameCount: Int
    public var sourceFlatFieldRevision: UUID?

    public init(filmBaseLinear: RGBValue, contributingFrameCount: Int, sourceFlatFieldRevision: UUID?) {
        self.filmBaseLinear = filmBaseLinear.sanitizedLinearReference
        self.contributingFrameCount = max(0, contributingFrameCount)
        self.sourceFlatFieldRevision = sourceFlatFieldRevision
    }

    /// Combines the verified borders of `analyses` (one per frame) that were
    /// measured under `flatFieldRevision`. Returns nil when no frame shows a
    /// border, or when the borders disagree (auto exposure, mixed sessions).
    public static func make(from analyses: [FilmAnalysis], flatFieldRevision: UUID?) -> RollDensityReference? {
        let bases = analyses.compactMap { analysis -> RGBValue? in
            guard analysis.sourceFlatFieldRevision == flatFieldRevision,
                  let statistics = analysis.densityStatistics,
                  statistics.filmBaseSource == .filmBorder else { return nil }
            return statistics.filmBaseLinear
        }
        guard !bases.isEmpty else { return nil }
        let median = RGBValue(
            red: LinearDensityAnalyzer.median(bases.map(\.red)),
            green: LinearDensityAnalyzer.median(bases.map(\.green)),
            blue: LinearDensityAnalyzer.median(bases.map(\.blue))
        )
        let agreeing = bases.filter { base in
            abs(log(base.red / median.red)) <= agreementTolerance
                && abs(log(base.green / median.green)) <= agreementTolerance
                && abs(log(base.blue / median.blue)) <= agreementTolerance
        }
        guard !agreeing.isEmpty, Double(agreeing.count) >= Double(bases.count) * 0.6 else { return nil }
        return RollDensityReference(
            filmBaseLinear: RGBValue(
                red: LinearDensityAnalyzer.median(agreeing.map(\.red)),
                green: LinearDensityAnalyzer.median(agreeing.map(\.green)),
                blue: LinearDensityAnalyzer.median(agreeing.map(\.blue))
            ),
            contributingFrameCount: agreeing.count,
            sourceFlatFieldRevision: flatFieldRevision
        )
    }

    /// True when this frame lacks its own border and nothing inside its
    /// picture is brighter than the roll base (clear film is the brightest
    /// thing a negative can transmit).
    public func applies(to statistics: DensityStatistics, flatFieldRevision: UUID?) -> Bool {
        guard sourceFlatFieldRevision == flatFieldRevision,
              statistics.filmBaseSource == .frameHighlight,
              let highlight = statistics.apertureHighlightLinear else { return false }
        let tolerance = Self.frameDominanceTolerance
        return highlight.red <= filmBaseLinear.red * tolerance
            && highlight.green <= filmBaseLinear.green * tolerance
            && highlight.blue <= filmBaseLinear.blue * tolerance
    }
}

/// Cross-platform Float32 reference analyzer for density-domain inversion.
/// Pixels are interleaved linear RGBA in source order. Percentiles are robust
/// to individual dust/sprocket pixels and preserve sub-8-bit shadow signals.
public enum LinearDensityAnalyzer {
    /// Picture pixels may exceed a border candidate by this factor before it
    /// stops counting as clear base. It absorbs camera-scan vignetting at the
    /// frame edge and toe noise, but not real scene content: the darkest scene
    /// tone of a tight crop is several times brighter than a mid-tone border.
    static let borderDominanceTolerance = 1.2
    /// Unexposed base is flat: at least `borderMinimumPlateauFraction` of a
    /// side's base-like pixels lie within ±8% of its estimate in every channel.
    static let borderPlateauTolerance = log(1.08)
    static let borderMinimumPlateauFraction = 0.2
    static let borderMinimumSideSamples = 24

    /// Chroma is compared as normalized density ratios (d / mean d, ≈ 1 per
    /// channel). A ratio difference of 0.05 already reads as a strong cast.
    static let maximumDensitySeparation = 0.03
    static let maximumDensityNeutralTolerance = 0.03
    static let maximumDensityCapDeviation = 0.02
    /// A competing chroma must be supported by at least this many density
    /// levels, and by this many more than the densest region's own chroma.
    static let maximumDensityMinimumSupport = 3
    static let maximumDensitySupportMargin = 2
    /// A neutral replacement must be nearly as dense as the densest region.
    static let maximumDensityReplacementLevel = 0.85

    public static func analyze(
        rgba: [Float],
        width: Int,
        height: Int,
        aperture: NormalizedRect,
        rowOrder: RGBA8RowOrder = .bottomToTop
    ) -> DensityStatistics? {
        guard width >= 16, height >= 12, rgba.count >= width * height * 4 else { return nil }
        let memoryAperture = rowOrder == .topToBottom
            ? aperture.verticallyFlipped().clamped()
            : aperture.clamped()
        let insetX = max(1, Int(Double(width) * 0.01))
        let insetY = max(1, Int(Double(height) * 0.01))
        let minX = min(width - 2, max(1, Int(memoryAperture.x * Double(width)) + insetX))
        let maxX = max(minX + 1, min(width - 1, Int(memoryAperture.maxX * Double(width)) - insetX))
        let minY = min(height - 2, max(1, Int(memoryAperture.y * Double(height)) + insetY))
        let maxY = max(minY + 1, min(height - 1, Int(memoryAperture.maxY * Double(height)) - insetY))

        var apertureSamples: [RGBValue] = []
        apertureSamples.reserveCapacity((maxX - minX) * (maxY - minY))
        // Base candidates per image side (memory order: first rows, last rows,
        // left columns, right columns). Corners belong to the row bands.
        var sideSamples = Array(repeating: [RGBValue](), count: 4)

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                guard let red = validSignal(rgba[offset]),
                      let green = validSignal(rgba[offset + 1]),
                      let blue = validSignal(rgba[offset + 2]) else { continue }
                let sample = RGBValue(red: red, green: green, blue: blue)
                let inside = x >= minX && x < maxX && y >= minY && y < maxY
                if inside {
                    apertureSamples.append(sample)
                } else if looksLikeFilmBase(sample) {
                    let side = y < minY ? 0 : (y >= maxY ? 1 : (x < minX ? 2 : 3))
                    sideSamples[side].append(sample)
                }
            }
        }

        guard apertureSamples.count >= 128 else { return nil }
        // Illuminated holes inside a loose aperture are not picture content.
        let pictureSamples = apertureSamples.filter { !looksLikeIlluminatedHole($0) }
        let pictureForHighlight = pictureSamples.count >= 128 ? pictureSamples : apertureSamples
        let highlight = RGBValue(
            red: percentile(pictureForHighlight.map(\.red), fraction: 0.995),
            green: percentile(pictureForHighlight.map(\.green), fraction: 0.995),
            blue: percentile(pictureForHighlight.map(\.blue), fraction: 0.995)
        )

        // Out-of-aperture pixels are clear base only when they look like it:
        // a flat band at the image edge that nothing in the picture outshines.
        // On a tight crop they are scene content, typically several times
        // denser than the real base.
        let borderSamples = sideSamples
            .filter { isUnexposedBorder($0, pictureHighlight: highlight) }
            .flatMap { $0 }
        let hasBorderBase = borderSamples.count >= 32
        let base: RGBValue
        if hasBorderBase {
            base = RGBValue(
                red: percentile(borderSamples.map(\.red), fraction: 0.75),
                green: percentile(borderSamples.map(\.green), fraction: 0.75),
                blue: percentile(borderSamples.map(\.blue), fraction: 0.75)
            )
        } else {
            // When a tight crop contains no border, keep the fallback anchor
            // paired to one bright group. Independent 99.5th-percentile
            // channels can otherwise combine three unrelated colored objects.
            let brightCandidateCount = min(
                pictureForHighlight.count,
                max(8, Int(Double(pictureForHighlight.count) * 0.005))
            )
            let brightCandidates = pictureForHighlight.sorted { lhs, rhs in
                lhs.red + lhs.green + lhs.blue > rhs.red + rhs.green + rhs.blue
            }.prefix(brightCandidateCount)
            base = RGBValue(
                red: percentile(brightCandidates.map(\.red), fraction: 0.5),
                green: percentile(brightCandidates.map(\.green), fraction: 0.5),
                blue: percentile(brightCandidates.map(\.blue), fraction: 0.5)
            )
        }
        let maximum = maximumDensity(samples: apertureSamples, base: base)
        return DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: maximum.linear,
            apertureSampleCount: apertureSamples.count,
            filmBaseSampleCount: hasBorderBase ? borderSamples.count : 0,
            filmBaseSource: hasBorderBase ? .filmBorder : .frameHighlight,
            apertureHighlightLinear: highlight,
            maximumDensitySource: maximum.source
        )
    }

    // MARK: Film base

    private static func looksLikeFilmBase(_ sample: RGBValue) -> Bool {
        // Clear C-41 base is chromatic; near-neutral high values are usually
        // illuminated sprocket holes and must not become Dmin.
        let maximum = max(sample.red, sample.green, sample.blue)
        let minimum = min(sample.red, sample.green, sample.blue)
        let relativeChroma = (maximum - minimum) / max(maximum, 0.000_001)
        let looksLikeColorBase = relativeChroma > 0.035
        let looksLikeNeutralFilmBase = relativeChroma <= 0.035
            && maximum > 0.08
            && maximum < 0.90
        return maximum > 0.002 && maximum < 8 && (looksLikeColorBase || looksLikeNeutralFilmBase)
    }

    private static func looksLikeIlluminatedHole(_ sample: RGBValue) -> Bool {
        let maximum = max(sample.red, sample.green, sample.blue)
        let minimum = min(sample.red, sample.green, sample.blue)
        return maximum >= 0.90 && (maximum - minimum) / maximum <= 0.035
    }

    private static func isUnexposedBorder(_ samples: [RGBValue], pictureHighlight: RGBValue) -> Bool {
        guard samples.count >= borderMinimumSideSamples else { return false }
        let estimate = RGBValue(
            red: percentile(samples.map(\.red), fraction: 0.75),
            green: percentile(samples.map(\.green), fraction: 0.75),
            blue: percentile(samples.map(\.blue), fraction: 0.75)
        )
        let tolerance = borderDominanceTolerance
        guard pictureHighlight.red <= estimate.red * tolerance,
              pictureHighlight.green <= estimate.green * tolerance,
              pictureHighlight.blue <= estimate.blue * tolerance else { return false }
        let plateau = samples.reduce(0) { count, sample in
            let flat = abs(log(sample.red / estimate.red)) <= borderPlateauTolerance
                && abs(log(sample.green / estimate.green)) <= borderPlateauTolerance
                && abs(log(sample.blue / estimate.blue)) <= borderPlateauTolerance
            return flat ? count + 1 : count
        }
        return Double(plateau) >= Double(samples.count) * borderMinimumPlateauFraction
    }

    // MARK: Maximum density

    /// Selects one joint set of the densest pixels after normalizing by the
    /// estimated base. Independent channel percentiles can combine three
    /// unrelated colored objects into a physically impossible Dmax.
    ///
    /// Per-channel normalization renders Dmax neutral, so a coloured densest
    /// region (a sunset sky brighter than any white) would tint every neutral.
    /// Neutral tones share one density ratio at every exposure level (whites,
    /// greys and shadows line up), while a coloured object occupies only its
    /// own level. The densest region is replaced only when a competing chroma
    /// is supported by clearly more density levels than its own.
    private static func maximumDensity(
        samples: [RGBValue],
        base: RGBValue
    ) -> (linear: RGBValue, source: DensityMaximumSource) {
        let denseCandidateCount = min(samples.count, max(8, Int(Double(samples.count) * 0.01)))
        let ranked = samples
            .map { (sample: $0, key: normalizedSignal($0, base: base)) }
            .sorted { $0.key < $1.key }
            .map(\.sample)
        let dense = channelMedian(ranked.prefix(denseCandidateCount))
        let topDensity = density(of: dense, base: base)
        let topLevel = topDensity.average
        guard topLevel >= 0.15, min(topDensity.red, topDensity.green, topDensity.blue) > 0.02 else {
            return (dense, .densestRegion)
        }
        let topRatio = densityRatio(topDensity)

        // Density ratios (d / mean d) of every usable pixel, densest first.
        let points = ranked.compactMap { sample -> ChromaPoint? in
            let value = density(of: sample, base: base)
            let level = value.average
            guard level > 0, min(value.red, value.green, value.blue) > 0.02 else { return nil }
            return ChromaPoint(sample: sample, level: level, ratio: densityRatio(value))
        }
        let support = ChromaSupport(points: points, topLevel: topLevel)
        guard support.isUsable else { return (dense, .densestRegion) }

        // Competing chromas: the dominant chroma of every level, plus a nearly
        // as dense group that differs from the densest region.
        let minimumGroup = max(8, denseCandidateCount / 3)
        let nearTop = points.filter { $0.level >= topLevel * maximumDensityReplacementLevel }
        var candidates = support.levelModes
        let alternative = nearTop.filter {
            chromaDistance($0.ratio, topRatio) > maximumDensitySeparation
        }
        if alternative.count >= minimumGroup {
            candidates.append(ratioMedian(alternative))
        }
        let topSupport = support.levels(supporting: topRatio)
        let scored = candidates.map { (ratio: $0, levels: support.levels(supporting: $0)) }
        guard let best = scored.max(by: { $0.levels < $1.levels }),
              best.levels >= max(maximumDensityMinimumSupport, topSupport + maximumDensitySupportMargin),
              chromaDistance(best.ratio, topRatio) > maximumDensitySeparation else {
            return (dense, .densestRegion)
        }

        // Prefer a measured neutral highlight, densest first.
        let neutral = nearTop
            .filter { chromaDistance($0.ratio, best.ratio) <= maximumDensityNeutralTolerance }
            .prefix(denseCandidateCount)
        if neutral.count >= minimumGroup {
            let neutralDensity = density(of: channelMedian(ArraySlice(neutral.map(\.sample))), base: base)
            // Keep the white point at the densest level (no extra clipping)
            // and borrow only the neutral group's channel balance.
            return (linear(ratio: densityRatio(neutralDensity), level: topLevel, base: base), .neutralHighlight)
        }

        // No neutral highlight: limit how far the densest region may tint the
        // channels, measured from the best-supported chroma.
        let distance = chromaDistance(topRatio, best.ratio)
        let keep = min(1, maximumDensityCapDeviation / distance)
        let limited = RGBValue(
            red: best.ratio.red + (topRatio.red - best.ratio.red) * keep,
            green: best.ratio.green + (topRatio.green - best.ratio.green) * keep,
            blue: best.ratio.blue + (topRatio.blue - best.ratio.blue) * keep
        )
        return (linear(ratio: limited, level: topLevel, base: base), .chromaLimited)
    }

    private struct ChromaPoint {
        var sample: RGBValue
        var level: Double
        var ratio: RGBValue
    }

    /// Counts the density levels (bins between 45% and 97% of the densest
    /// level) that contain a real population of a given chroma.
    private struct ChromaSupport {
        static let binCount = 8
        static let tolerance = 0.025
        static let modeCell = 0.01

        var bins: [[RGBValue]]
        var minimumCount: Int

        init(points: [ChromaPoint], topLevel: Double) {
            let lower = topLevel * 0.45
            let width = (topLevel * 0.97 - lower) / Double(Self.binCount)
            var bins = Array(repeating: [RGBValue](), count: Self.binCount)
            for point in points where point.level >= lower {
                let index = Int((point.level - lower) / width)
                guard index < Self.binCount else { continue }
                bins[index].append(point.ratio)
            }
            self.bins = bins
            minimumCount = max(8, points.count / 500)
        }

        var isUsable: Bool {
            bins.filter { $0.count >= minimumCount }.count >= 3
        }

        func levels(supporting ratio: RGBValue) -> Int {
            bins.reduce(0) { total, bin in
                guard bin.count >= minimumCount else { return total }
                var matches = 0
                for value in bin where chromaDistance(value, ratio) <= Self.tolerance {
                    matches += 1
                    if matches >= minimumCount { return total + 1 }
                }
                return total
            }
        }

        /// The most populated chroma of each level (a coarse 2D histogram of
        /// the red and blue ratios, refined by the median of its members).
        var levelModes: [RGBValue] {
            bins.compactMap { bin in
                guard bin.count >= minimumCount else { return nil }
                var cells: [Int: Int] = [:]
                for value in bin {
                    cells[Self.cellKey(value), default: 0] += 1
                }
                var bestKey = 0
                var bestCount = -1
                for (key, _) in cells {
                    let red = key >> 16
                    let blue = key & 0xFFFF
                    var count = 0
                    for dr in -1...1 {
                        for db in -1...1 {
                            count += cells[((red + dr) << 16) | (blue + db)] ?? 0
                        }
                    }
                    if count > bestCount || (count == bestCount && key < bestKey) {
                        bestCount = count
                        bestKey = key
                    }
                }
                let center = RGBValue(
                    red: Double(bestKey >> 16) * Self.modeCell,
                    green: 0,
                    blue: Double(bestKey & 0xFFFF) * Self.modeCell
                )
                let members = bin.filter {
                    abs($0.red - center.red) <= Self.modeCell * 1.5
                        && abs($0.blue - center.blue) <= Self.modeCell * 1.5
                }
                guard !members.isEmpty else { return nil }
                return LinearDensityAnalyzer.ratioMedian(members)
            }
        }

        private static func cellKey(_ ratio: RGBValue) -> Int {
            let red = min(0xFFFF, max(0, Int((ratio.red / modeCell).rounded())))
            let blue = min(0xFFFF, max(0, Int((ratio.blue / modeCell).rounded())))
            return (red << 16) | blue
        }
    }

    private static func ratioMedian(_ points: [ChromaPoint]) -> RGBValue {
        ratioMedian(points.map(\.ratio))
    }

    private static func ratioMedian(_ ratios: [RGBValue]) -> RGBValue {
        densityRatio(RGBValue(
            red: median(ratios.map(\.red)),
            green: median(ratios.map(\.green)),
            blue: median(ratios.map(\.blue))
        ))
    }

    /// Normalized density ratios (each channel over the mean, ≈ 1).
    private static func densityRatio(_ value: RGBValue) -> RGBValue {
        let level = max(value.average, 0.000_001)
        return RGBValue(red: value.red / level, green: value.green / level, blue: value.blue / level)
    }

    private static func chromaDistance(_ lhs: RGBValue, _ rhs: RGBValue) -> Double {
        max(abs(lhs.red - rhs.red), abs(lhs.green - rhs.green), abs(lhs.blue - rhs.blue))
    }

    private static func density(of sample: RGBValue, base: RGBValue) -> RGBValue {
        let floor = DensityDevelopmentProfile.minimumSignal
        return RGBValue(
            red: log10(max(base.red, floor) / max(sample.red, floor)),
            green: log10(max(base.green, floor) / max(sample.green, floor)),
            blue: log10(max(base.blue, floor) / max(sample.blue, floor))
        )
    }

    private static func linear(ratio: RGBValue, level: Double, base: RGBValue) -> RGBValue {
        RGBValue(
            red: base.red * pow(10, -ratio.red * level),
            green: base.green * pow(10, -ratio.green * level),
            blue: base.blue * pow(10, -ratio.blue * level)
        )
    }

    private static func channelMedian(_ samples: ArraySlice<RGBValue>) -> RGBValue {
        RGBValue(
            red: percentile(samples.map(\.red), fraction: 0.5),
            green: percentile(samples.map(\.green), fraction: 0.5),
            blue: percentile(samples.map(\.blue), fraction: 0.5)
        )
    }

    // MARK: Shared helpers

    private static func validSignal(_ value: Float) -> Double? {
        let result = Double(value)
        guard result.isFinite, result >= 0 else { return nil }
        return max(DensityDevelopmentProfile.minimumSignal, result)
    }

    static func median(_ values: [Double]) -> Double {
        percentile(values, fraction: 0.5)
    }

    private static func percentile(_ values: [Double], fraction: Double) -> Double {
        guard !values.isEmpty else { return DensityDevelopmentProfile.minimumSignal }
        let sorted = values.sorted()
        let position = min(1, max(0, fraction)) * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = Int(position.rounded(.up))
        guard lower != upper else { return sorted[lower] }
        let amount = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * amount
    }

    private static func normalizedSignal(_ value: RGBValue, base: RGBValue) -> Double {
        value.red / max(base.red, DensityDevelopmentProfile.minimumSignal)
            + value.green / max(base.green, DensityDevelopmentProfile.minimumSignal)
            + value.blue / max(base.blue, DensityDevelopmentProfile.minimumSignal)
    }
}

/// Which film-base (Dmin) anchor a resolved profile uses, in priority order.
public enum DensityFilmBaseOrigin: String, Codable, Hashable, Sendable {
    /// A Dmin sample the user picked (`DensityCalibration`).
    case manual
    /// This frame's own verified unexposed border.
    case filmBorder
    /// Verified borders of sibling frames on the same roll.
    case roll
    /// The brightest picture pixels; no border was available. The real base
    /// is brighter, so shadows clip and the mask can leave a cast.
    case frameHighlight
}

/// Fully resolved density inputs shared by CPU and GPU implementations.
public struct DensityDevelopmentProfile: Hashable, Sendable {
    public static let minimumSignal = 1e-6
    public static let minimumDensityRange = 0.025

    public var baseLinear: RGBValue
    public var denseLinear: RGBValue
    public var densityRange: RGBValue
    public var crosstalkMatrix: DensityCrosstalkMatrix
    public var crosstalkStrength: Double
    /// Set when a ColorChecker calibration applies; `densityRange` is then
    /// the plain Dmin→Dmax range and the matrix acts on (Dmax − density).
    public var channelSlope: RGBValue?
    public var usesManualBase: Bool
    public var usesManualMaximumDensity: Bool
    public var filmBaseOrigin: DensityFilmBaseOrigin
    public var isValid: Bool

    /// `rollReference` supplies the base only for a frame without its own
    /// verified border or manual Dmin sample, and only when the frame passes
    /// `RollDensityReference.applies(to:flatFieldRevision:)`.
    public init(
        analysis: FilmAnalysis,
        calibration: DensityCalibration? = nil,
        sourceFlatFieldRevision: UUID? = nil,
        rollReference: RollDensityReference? = nil
    ) {
        var automaticBase: RGBValue
        let automaticDense: RGBValue
        var automaticOrigin: DensityFilmBaseOrigin
        if let statistics = analysis.densityStatistics {
            automaticBase = statistics.filmBaseLinear
            automaticDense = statistics.maximumDensityLinear
            automaticOrigin = statistics.hasOwnFilmBorder ? .filmBorder : .frameHighlight
            if let rollReference,
               rollReference.applies(to: statistics, flatFieldRevision: sourceFlatFieldRevision),
               Self.isValidPair(base: rollReference.filmBaseLinear, dense: automaticDense) {
                automaticBase = rollReference.filmBaseLinear
                automaticOrigin = .roll
            }
        } else {
            automaticOrigin = analysis.filmBaseSampleCount >= 16 ? .filmBorder : .frameHighlight
            // Transitional fallback for callers that opt an old in-memory
            // analysis into density mode before a full reanalysis is available.
            let perceptual = analysis.filmBaseSampleCount >= 16
                ? RGBValue(
                    red: analysis.filmBase.red,
                    green: analysis.filmBase.green,
                    blue: analysis.filmBase.blue
                )
                : analysis.high
            automaticBase = perceptual.decodedSRGB
            automaticDense = analysis.low.decodedSRGB
        }
        let manualBase = calibration?.filmBaseReference(for: sourceFlatFieldRevision)
        let manualDense = calibration?.maximumDensityReference(for: sourceFlatFieldRevision)
        let selectedBase = manualBase?.linearRGB ?? automaticBase
        let selectedDense = manualDense?.linearRGB ?? automaticDense
        let matrix = (calibration?.crosstalkMatrix ?? .identity).validatedForDensity
        // A chart calibration without an explicit strength applies fully.
        let strength = min(1, max(0, calibration?.crosstalkStrength ?? (calibration?.channelSlope != nil ? 1 : 0)))

        baseLinear = selectedBase.sanitizedLinearReference
        denseLinear = selectedDense.sanitizedLinearReference
        crosstalkMatrix = matrix
        crosstalkStrength = strength
        usesManualBase = manualBase != nil
        usesManualMaximumDensity = manualDense != nil
        filmBaseOrigin = manualBase != nil ? .manual : automaticOrigin

        let rawRange = RGBValue(
            red: Self.relativeDensity(base: baseLinear.red, signal: denseLinear.red),
            green: Self.relativeDensity(base: baseLinear.green, signal: denseLinear.green),
            blue: Self.relativeDensity(base: baseLinear.blue, signal: denseLinear.blue)
        )
        let slope = calibration?.channelSlope.flatMap { slope -> RGBValue? in
            guard calibration?.crosstalkMatrix != nil,
                  [slope.red, slope.green, slope.blue].allSatisfy({ $0.isFinite && $0 > 0.05 }),
                  matrix.applying(to: rawRange).green >= Self.minimumDensityRange
            else { return nil }
            return slope
        }
        channelSlope = slope
        densityRange = slope == nil ? matrix.applying(to: rawRange, strength: strength) : rawRange
        isValid = Self.validChannel(base: baseLinear.red, dense: denseLinear.red, range: densityRange.red)
            && Self.validChannel(base: baseLinear.green, dense: denseLinear.green, range: densityRange.green)
            && Self.validChannel(base: baseLinear.blue, dense: denseLinear.blue, range: densityRange.blue)
    }

    public func normalizedDensity(forLinearRGB source: RGBValue) -> RGBValue {
        guard isValid else { return .init(red: 0, green: 0, blue: 0) }
        let unbounded = unboundedNormalizedDensity(forLinearRGB: source)
        return RGBValue(
            red: Self.clamp(unbounded.red),
            green: Self.clamp(unbounded.green),
            blue: Self.clamp(unbounded.blue)
        )
    }

    /// Retains over/under-range density for future versioned toe/shoulder
    /// curves. `densityV1` deliberately clamps only when applying its paper
    /// curve so the underlying optical-density measurement is not destroyed.
    public func unboundedNormalizedDensity(forLinearRGB source: RGBValue) -> RGBValue {
        guard isValid else { return .init(red: 0, green: 0, blue: 0) }
        let raw = Self.rawDensity(base: baseLinear, signal: source)
        if let channelSlope {
            let plain = RGBValue(
                red: raw.red / densityRange.red,
                green: raw.green / densityRange.green,
                blue: raw.blue / densityRange.blue
            )
            let calibrated = Self.calibratedNormalizedDensity(
                raw: raw,
                rawRange: densityRange,
                matrix: crosstalkMatrix,
                channelSlope: channelSlope
            )
            return RGBValue(
                red: plain.red + (calibrated.red - plain.red) * crosstalkStrength,
                green: plain.green + (calibrated.green - plain.green) * crosstalkStrength,
                blue: plain.blue + (calibrated.blue - plain.blue) * crosstalkStrength
            )
        }
        let unmixed = crosstalkMatrix.applying(to: raw, strength: crosstalkStrength)
        return RGBValue(
            red: unmixed.red / densityRange.red,
            green: unmixed.green / densityRange.green,
            blue: unmixed.blue / densityRange.blue
        )
    }

    /// Exponential paper curve used by the MIT-licensed simple-inversion
    /// reference. It preserves exact endpoints and approaches linear as grade
    /// approaches zero.
    public static func paperCurve(_ value: Double, grade: Double) -> Double {
        let x = clamp(value)
        let g = min(8, max(0.001, grade.isFinite ? grade : 1))
        if g < 0.002 { return x }
        let denominator = pow(10, g) - 1
        guard denominator.isFinite, denominator > 1e-9 else { return x }
        return clamp((pow(10, x * g) - 1) / denominator)
    }

    /// log10(base / signal) per channel.
    public static func rawDensity(base: RGBValue, signal: RGBValue) -> RGBValue {
        RGBValue(
            red: relativeDensity(base: base.red, signal: signal.red),
            green: relativeDensity(base: base.green, signal: signal.green),
            blue: relativeDensity(base: base.blue, signal: signal.blue)
        )
    }

    /// Chart-calibrated normalisation, anchored at Dmax (1) with each
    /// channel's contrast fixed by its calibrated slope. A different light
    /// or exposure then only shifts the channels, which Dmax and the
    /// neutral picker absorb, instead of bending their contrast. The film
    /// base only sets green's overall scale.
    public static func calibratedNormalizedDensity(
        raw: RGBValue,
        rawRange: RGBValue,
        matrix: DensityCrosstalkMatrix,
        channelSlope: RGBValue
    ) -> RGBValue {
        let gap = matrix.applying(to: RGBValue(
            red: rawRange.red - raw.red,
            green: rawRange.green - raw.green,
            blue: rawRange.blue - raw.blue
        ))
        let scale = max(minimumSignal, matrix.applying(to: rawRange).green)
        return RGBValue(
            red: 1 - gap.red / (scale * max(0.05, channelSlope.red)),
            green: 1 - gap.green / (scale * max(0.05, channelSlope.green)),
            blue: 1 - gap.blue / (scale * max(0.05, channelSlope.blue))
        )
    }

    private static func relativeDensity(base: Double, signal: Double) -> Double {
        let safeBase = max(minimumSignal, base.isFinite ? base : minimumSignal)
        let safeSignal = max(minimumSignal, signal.isFinite ? signal : minimumSignal)
        return log10(safeBase / safeSignal)
    }

    private static func isValidPair(base: RGBValue, dense: RGBValue) -> Bool {
        validChannel(base: base.red, dense: dense.red, range: relativeDensity(base: base.red, signal: dense.red))
            && validChannel(base: base.green, dense: dense.green, range: relativeDensity(base: base.green, signal: dense.green))
            && validChannel(base: base.blue, dense: dense.blue, range: relativeDensity(base: base.blue, signal: dense.blue))
    }

    private static func validChannel(base: Double, dense: Double, range: Double) -> Bool {
        base.isFinite && dense.isFinite && range.isFinite
            && base > dense * 1.01
            && range >= minimumDensityRange
    }

    private static func clamp(_ value: Double) -> Double {
        min(1, max(0, value.isFinite ? value : 0))
    }
}

private extension RGBValue {
    var sanitizedLinearReference: RGBValue {
        RGBValue(
            red: max(DensityDevelopmentProfile.minimumSignal, red.isFinite ? red : DensityDevelopmentProfile.minimumSignal),
            green: max(DensityDevelopmentProfile.minimumSignal, green.isFinite ? green : DensityDevelopmentProfile.minimumSignal),
            blue: max(DensityDevelopmentProfile.minimumSignal, blue.isFinite ? blue : DensityDevelopmentProfile.minimumSignal)
        )
    }

    var decodedSRGB: RGBValue {
        RGBValue(red: Self.decode(red), green: Self.decode(green), blue: Self.decode(blue))
    }

    static func decode(_ encoded: Double) -> Double {
        let value = max(0, encoded.isFinite ? encoded : 0)
        if value <= 0.04045 { return value / 12.92 }
        return pow((value + 0.055) / 1.055, 2.4)
    }
}
