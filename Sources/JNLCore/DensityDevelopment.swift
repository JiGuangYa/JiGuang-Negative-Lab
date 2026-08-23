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

    public init(
        filmBase: DensityReference? = nil,
        maximumDensity: DensityReference? = nil,
        crosstalkMatrix: DensityCrosstalkMatrix? = nil,
        crosstalkStrength: Double? = nil
    ) {
        self.filmBase = filmBase
        self.maximumDensity = maximumDensity
        self.crosstalkMatrix = crosstalkMatrix
        self.crosstalkStrength = crosstalkStrength.map { min(1, max(0, $0.isFinite ? $0 : 0)) }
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
            crosstalkStrength: crosstalkStrength
        )
    }
}

/// Robust automatic anchors measured from Float32 linear scan data. Keeping
/// these separate from legacy perceptual percentiles avoids 8-bit dark-end
/// quantization before the logarithm is evaluated.
public struct DensityStatistics: Codable, Hashable, Sendable {
    public var filmBaseLinear: RGBValue
    public var maximumDensityLinear: RGBValue
    public var apertureSampleCount: Int
    public var filmBaseSampleCount: Int

    public init(
        filmBaseLinear: RGBValue,
        maximumDensityLinear: RGBValue,
        apertureSampleCount: Int,
        filmBaseSampleCount: Int
    ) {
        self.filmBaseLinear = filmBaseLinear.sanitizedLinearReference
        self.maximumDensityLinear = maximumDensityLinear.sanitizedLinearReference
        self.apertureSampleCount = max(0, apertureSampleCount)
        self.filmBaseSampleCount = max(0, filmBaseSampleCount)
    }
}

/// Cross-platform Float32 reference analyzer for density-domain inversion.
/// Pixels are interleaved linear RGBA in source order. Percentiles are robust
/// to individual dust/sprocket pixels and preserve sub-8-bit shadow signals.
public enum LinearDensityAnalyzer {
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

        var apertureChannels = Array(repeating: [Double](), count: 3)
        var apertureSamples: [RGBValue] = []
        var baseChannels = Array(repeating: [Double](), count: 3)
        apertureChannels.indices.forEach {
            apertureChannels[$0].reserveCapacity((maxX - minX) * (maxY - minY))
            baseChannels[$0].reserveCapacity(width * height / 5)
        }
        apertureSamples.reserveCapacity((maxX - minX) * (maxY - minY))

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                guard let red = validSignal(rgba[offset]),
                      let green = validSignal(rgba[offset + 1]),
                      let blue = validSignal(rgba[offset + 2]) else { continue }
                let inside = x >= minX && x < maxX && y >= minY && y < maxY
                if inside {
                    apertureChannels[0].append(red)
                    apertureChannels[1].append(green)
                    apertureChannels[2].append(blue)
                    apertureSamples.append(RGBValue(red: red, green: green, blue: blue))
                } else {
                    // Clear C-41 base is chromatic; near-neutral high values are
                    // usually illuminated sprocket holes and must not become Dmin.
                    let maximum = max(red, green, blue)
                    let minimum = min(red, green, blue)
                    let relativeChroma = (maximum - minimum) / max(maximum, 0.000_001)
                    let looksLikeColorBase = relativeChroma > 0.035
                    let looksLikeNeutralFilmBase = relativeChroma <= 0.035
                        && maximum > 0.08
                        && maximum < 0.90
                    if maximum > 0.002,
                       maximum < 8,
                       looksLikeColorBase || looksLikeNeutralFilmBase {
                        baseChannels[0].append(red)
                        baseChannels[1].append(green)
                        baseChannels[2].append(blue)
                    }
                }
            }
        }

        guard apertureChannels[0].count >= 128 else { return nil }
        let hasBorderBase = baseChannels[0].count >= 32
        let base: RGBValue
        if hasBorderBase {
            base = RGBValue(
                red: percentile(baseChannels[0], fraction: 0.75),
                green: percentile(baseChannels[1], fraction: 0.75),
                blue: percentile(baseChannels[2], fraction: 0.75)
            )
        } else {
            // When a tight crop contains no border, keep the fallback anchor
            // paired to one bright group. Independent 99.5th-percentile
            // channels can otherwise combine three unrelated colored objects.
            let brightCandidateCount = min(
                apertureSamples.count,
                max(8, Int(Double(apertureSamples.count) * 0.005))
            )
            let brightCandidates = apertureSamples.sorted { lhs, rhs in
                lhs.red + lhs.green + lhs.blue > rhs.red + rhs.green + rhs.blue
            }.prefix(brightCandidateCount)
            base = RGBValue(
                red: percentile(brightCandidates.map(\.red), fraction: 0.5),
                green: percentile(brightCandidates.map(\.green), fraction: 0.5),
                blue: percentile(brightCandidates.map(\.blue), fraction: 0.5)
            )
        }
        // Select one joint set of the densest pixels after normalizing by the
        // estimated base. Independent channel percentiles can combine three
        // unrelated colored objects into a physically impossible Dmax.
        let denseCandidateCount = min(
            apertureSamples.count,
            max(8, Int(Double(apertureSamples.count) * 0.01))
        )
        let denseCandidates = apertureSamples.sorted { lhs, rhs in
            normalizedSignal(lhs, base: base) < normalizedSignal(rhs, base: base)
        }.prefix(denseCandidateCount)
        let dense = RGBValue(
            red: percentile(denseCandidates.map(\.red), fraction: 0.5),
            green: percentile(denseCandidates.map(\.green), fraction: 0.5),
            blue: percentile(denseCandidates.map(\.blue), fraction: 0.5)
        )
        return DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: dense,
            apertureSampleCount: apertureChannels[0].count,
            filmBaseSampleCount: hasBorderBase ? baseChannels[0].count : 0
        )
    }

    private static func validSignal(_ value: Float) -> Double? {
        let result = Double(value)
        guard result.isFinite, result >= 0 else { return nil }
        return max(DensityDevelopmentProfile.minimumSignal, result)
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

/// Fully resolved density inputs shared by CPU and GPU implementations.
public struct DensityDevelopmentProfile: Hashable, Sendable {
    public static let minimumSignal = 1e-6
    public static let minimumDensityRange = 0.025

    public var baseLinear: RGBValue
    public var denseLinear: RGBValue
    public var densityRange: RGBValue
    public var crosstalkMatrix: DensityCrosstalkMatrix
    public var crosstalkStrength: Double
    public var usesManualBase: Bool
    public var usesManualMaximumDensity: Bool
    public var isValid: Bool

    public init(
        analysis: FilmAnalysis,
        calibration: DensityCalibration? = nil,
        sourceFlatFieldRevision: UUID? = nil
    ) {
        let automaticBase: RGBValue
        let automaticDense: RGBValue
        if let statistics = analysis.densityStatistics {
            automaticBase = statistics.filmBaseLinear
            automaticDense = statistics.maximumDensityLinear
        } else {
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
        let strength = min(1, max(0, calibration?.crosstalkStrength ?? 0))

        baseLinear = selectedBase.sanitizedLinearReference
        denseLinear = selectedDense.sanitizedLinearReference
        crosstalkMatrix = matrix
        crosstalkStrength = strength
        usesManualBase = manualBase != nil
        usesManualMaximumDensity = manualDense != nil

        let rawRange = RGBValue(
            red: Self.relativeDensity(base: baseLinear.red, signal: denseLinear.red),
            green: Self.relativeDensity(base: baseLinear.green, signal: denseLinear.green),
            blue: Self.relativeDensity(base: baseLinear.blue, signal: denseLinear.blue)
        )
        densityRange = matrix.applying(to: rawRange, strength: strength)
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
        let raw = RGBValue(
            red: Self.relativeDensity(base: baseLinear.red, signal: source.red),
            green: Self.relativeDensity(base: baseLinear.green, signal: source.green),
            blue: Self.relativeDensity(base: baseLinear.blue, signal: source.blue)
        )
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

    private static func relativeDensity(base: Double, signal: Double) -> Double {
        let safeBase = max(minimumSignal, base.isFinite ? base : minimumSignal)
        let safeSignal = max(minimumSignal, signal.isFinite ? signal : minimumSignal)
        return log10(safeBase / safeSignal)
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
