import Foundation

public enum NegativeBorderTone: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case warmWhite
    case charcoal
    case transparent

    public var id: String { rawValue }

    /// Core Image kernel arguments are expressed in linear sRGB.
    public var linearBorderColor: RGBValue {
        switch self {
        case .warmWhite: RGBValue(red: 0.016, green: 0.014, blue: 0.012)
        case .charcoal: RGBValue(red: 0.010, green: 0.010, blue: 0.011)
        case .transparent: RGBValue(red: 0.035, green: 0.035, blue: 0.038)
        }
    }

    /// Bright, neutral holes are rendered as paper rather than film-base matte.
    public var linearPaperColor: RGBValue {
        switch self {
        case .warmWhite: RGBValue(red: 0.93, green: 0.90, blue: 0.84)
        case .charcoal: RGBValue(red: 0.76, green: 0.77, blue: 0.78)
        case .transparent: RGBValue(red: 0.90, green: 0.90, blue: 0.90)
        }
    }

    /// The same two colours as an interface shows them, encoded as sRGB.
    public var film: RGBValue { Self.encoded(linearBorderColor) }
    public var paper: RGBValue { Self.encoded(linearPaperColor) }

    private static func encoded(_ color: RGBValue) -> RGBValue {
        func encode(_ value: Double) -> Double { value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055 }
        return RGBValue(red: encode(color.red), green: encode(color.green), blue: encode(color.blue))
    }
}

public struct NegativeDevelopmentSettings: Codable, Hashable, Sendable {
    public static let defaultSaturation = 0.42
    public static let defaultDensitySaturation = 1.0

    public var gammaScale: Double
    public var saturation: Double
    public var preserveSprockets: Bool
    public var borderTone: NegativeBorderTone
    public var colorGrading: ThreeWayColorGrading
    public var colorLUT: CubeLUT?
    public var neutralWhiteBalance: NeutralWhiteBalance?
    public var localAdjustments: [RadialLocalAdjustment]
    public var skinProtection: Double
    public var conversionMethod: NegativeConversionMethod
    public var densityCalibration: DensityCalibration?
    /// Optional so photos developed before colour-paper response was added
    /// retain their established pixels.
    public var paperResponse: ColorPaperResponse?
    public var sourceFlatFieldRevision: UUID?
    /// Automatic roll film base for frames without their own border, so the
    /// CPU reference reproduces renders that use it.
    public var rollDensityReference: RollDensityReference?

    public init(
        gammaScale: Double = 0.88,
        saturation: Double? = nil,
        preserveSprockets: Bool = true,
        borderTone: NegativeBorderTone = .warmWhite,
        colorGrading: ThreeWayColorGrading = .neutral,
        colorLUT: CubeLUT? = nil,
        neutralWhiteBalance: NeutralWhiteBalance? = nil,
        localAdjustments: [RadialLocalAdjustment] = [],
        skinProtection: Double = 0,
        conversionMethod: NegativeConversionMethod = .adaptiveLegacy,
        densityCalibration: DensityCalibration? = nil,
        paperResponse: ColorPaperResponse? = nil,
        sourceFlatFieldRevision: UUID? = nil,
        rollDensityReference: RollDensityReference? = nil
    ) {
        self.gammaScale = gammaScale
        self.saturation = saturation ?? (
            conversionMethod == .densityV1
                ? NegativeDevelopmentSettings.defaultDensitySaturation
                : NegativeDevelopmentSettings.defaultSaturation
        )
        self.preserveSprockets = preserveSprockets
        self.borderTone = borderTone
        self.colorGrading = colorGrading
        self.colorLUT = colorLUT
        self.neutralWhiteBalance = neutralWhiteBalance
        self.localAdjustments = Array(localAdjustments.prefix(RadialLocalAdjustment.maximumCount))
        self.skinProtection = min(1, max(0, skinProtection))
        self.conversionMethod = conversionMethod
        self.densityCalibration = densityCalibration
        self.paperResponse = paperResponse
        self.sourceFlatFieldRevision = sourceFlatFieldRevision
        self.rollDensityReference = rollDensityReference
    }

    private enum CodingKeys: String, CodingKey {
        case gammaScale
        case saturation
        case preserveSprockets
        case borderTone
        case colorGrading
        case colorLUT
        case neutralWhiteBalance
        case localAdjustments
        case skinProtection
        case conversionMethod
        case densityCalibration
        case paperResponse
        case sourceFlatFieldRevision
        case rollDensityReference
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let method = try values.decodeIfPresent(NegativeConversionMethod.self, forKey: .conversionMethod)
            ?? .adaptiveLegacy
        self.init(
            gammaScale: try values.decodeIfPresent(Double.self, forKey: .gammaScale) ?? 0.88,
            saturation: try values.decodeIfPresent(Double.self, forKey: .saturation),
            preserveSprockets: try values.decodeIfPresent(Bool.self, forKey: .preserveSprockets) ?? true,
            borderTone: try values.decodeIfPresent(NegativeBorderTone.self, forKey: .borderTone) ?? .warmWhite,
            colorGrading: try values.decodeIfPresent(ThreeWayColorGrading.self, forKey: .colorGrading) ?? .neutral,
            colorLUT: try values.decodeIfPresent(CubeLUT.self, forKey: .colorLUT),
            neutralWhiteBalance: try values.decodeIfPresent(NeutralWhiteBalance.self, forKey: .neutralWhiteBalance),
            localAdjustments: try values.decodeIfPresent([RadialLocalAdjustment].self, forKey: .localAdjustments) ?? [],
            skinProtection: try values.decodeIfPresent(Double.self, forKey: .skinProtection) ?? 0,
            conversionMethod: method,
            densityCalibration: try values.decodeIfPresent(DensityCalibration.self, forKey: .densityCalibration),
            paperResponse: try values.decodeIfPresent(ColorPaperResponse.self, forKey: .paperResponse),
            sourceFlatFieldRevision: try values.decodeIfPresent(UUID.self, forKey: .sourceFlatFieldRevision),
            rollDensityReference: try values.decodeIfPresent(RollDensityReference.self, forKey: .rollDensityReference)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(gammaScale, forKey: .gammaScale)
        try values.encode(saturation, forKey: .saturation)
        try values.encode(preserveSprockets, forKey: .preserveSprockets)
        try values.encode(borderTone, forKey: .borderTone)
        try values.encode(colorGrading, forKey: .colorGrading)
        try values.encodeIfPresent(colorLUT, forKey: .colorLUT)
        try values.encodeIfPresent(neutralWhiteBalance, forKey: .neutralWhiteBalance)
        try values.encode(localAdjustments, forKey: .localAdjustments)
        try values.encode(skinProtection, forKey: .skinProtection)
        try values.encode(conversionMethod, forKey: .conversionMethod)
        try values.encodeIfPresent(densityCalibration, forKey: .densityCalibration)
        try values.encodeIfPresent(paperResponse, forKey: .paperResponse)
        try values.encodeIfPresent(sourceFlatFieldRevision, forKey: .sourceFlatFieldRevision)
        try values.encodeIfPresent(rollDensityReference, forKey: .rollDensityReference)
    }
}

/// A deterministic CPU reference for JNL's negative kernel.
///
/// Input and output pixels are encoded sRGB in top-left row order. Film-analysis
/// low/high values are perceptual sRGB, matching the macOS Core Image kernel.
/// The implementation intentionally mirrors that kernel so Windows, exports and
/// future GPU implementations can be checked against one stable reference.
public enum NegativeDeveloper {
    public static func develop(
        _ image: RGBA8Image,
        analysis: FilmAnalysis,
        settings: NegativeDevelopmentSettings = NegativeDevelopmentSettings()
    ) throws -> RGBA8Image {
        let aperture = analysis.effectiveAperture.clamped()
        let gamma = RGBValue(
            red: clampedGamma(analysis.channelGamma.red * settings.gammaScale),
            green: clampedGamma(analysis.channelGamma.green * settings.gammaScale),
            blue: clampedGamma(analysis.channelGamma.blue * settings.gammaScale)
        )
        let saturation = min(2, max(0, settings.saturation))
        let densityProfile = DensityDevelopmentProfile(
            analysis: analysis,
            calibration: settings.densityCalibration,
            sourceFlatFieldRevision: settings.sourceFlatFieldRevision,
            rollReference: settings.rollDensityReference
        )
        let useDensity = settings.conversionMethod == .densityV1 && densityProfile.isValid
        let border = encoded(settings.borderTone.linearBorderColor)
        let paper = encoded(settings.borderTone.linearPaperColor)
        // Matte classification is done in source linear light, before any
        // white balance or density matrix can give each channel a new ceiling.
        // Prefer a verified border from the full-precision analysis and keep
        // the encoded legacy anchor as the fallback for older libraries.
        let clearFilm = analysis.densityStatistics.flatMap { statistics in
            statistics.hasOwnFilmBorder ? statistics.filmBaseLinear : nil
        } ?? RGBValue(
            red: sRGBDecode(analysis.filmBase.red),
            green: sRGBDecode(analysis.filmBase.green),
            blue: sRGBDecode(analysis.filmBase.blue)
        )
        var output = image.pixels

        for y in 0..<image.height {
            // NormalizedRect follows Core Image's bottom-left coordinates;
            // RGBA8 storage uses the conventional top-left first row.
            let normalizedY = 1 - (Double(y) + 0.5) / Double(image.height)
            for x in 0..<image.width {
                let normalizedX = (Double(x) + 0.5) / Double(image.width)
                let offset = (y * image.width + x) * 4
                let source = RGBValue(
                    red: Double(image.pixels[offset]) / 255,
                    green: Double(image.pixels[offset + 1]) / 255,
                    blue: Double(image.pixels[offset + 2]) / 255
                )

                let isOutsideAperture = normalizedX < aperture.x
                    || normalizedX > aperture.maxX
                    || normalizedY < aperture.y
                    || normalizedY > aperture.maxY
                let result: RGBValue
                if settings.preserveSprockets && isOutsideAperture {
                    result = FilmHole.isIlluminated(decoded(source), above: clearFilm) ? paper : border
                } else {
                    let positive: RGBValue
                    if useDensity {
                        let normalized = densityProfile.normalizedDensity(
                            forLinearRGB: decoded(source)
                        )
                        let linearPositive = RGBValue(
                            red: (settings.paperResponse ?? .neutral).applying(to: normalized.red, baseGrade: settings.gammaScale),
                            green: (settings.paperResponse ?? .neutral).applying(to: normalized.green, baseGrade: settings.gammaScale),
                            blue: (settings.paperResponse ?? .neutral).applying(to: normalized.blue, baseGrade: settings.gammaScale)
                        )
                        let luma = linearPositive.red * 0.2126
                            + linearPositive.green * 0.7152
                            + linearPositive.blue * 0.0722
                        positive = encoded(RGBValue(
                            red: clamp(luma + saturation * (linearPositive.red - luma)),
                            green: clamp(luma + saturation * (linearPositive.green - luma)),
                            blue: clamp(luma + saturation * (linearPositive.blue - luma))
                        ))
                    } else {
                        positive = RGBValue(
                            red: developedChannel(
                                source.red,
                                low: analysis.low.red,
                                high: analysis.high.red,
                                gamma: gamma.red
                            ),
                            green: developedChannel(
                                source.green,
                                low: analysis.low.green,
                                high: analysis.high.green,
                                gamma: gamma.green
                            ),
                            blue: developedChannel(
                                source.blue,
                                low: analysis.low.blue,
                                high: analysis.high.blue,
                                gamma: gamma.blue
                            )
                        )
                    }
                    let saturated: RGBValue
                    if useDensity {
                        saturated = positive
                    } else {
                        let luma = positive.red * 0.2126
                            + positive.green * 0.7152
                            + positive.blue * 0.0722
                        saturated = RGBValue(
                            red: clamp(luma + saturation * (positive.red - luma)),
                            green: clamp(luma + saturation * (positive.green - luma)),
                            blue: clamp(luma + saturation * (positive.blue - luma))
                        )
                    }
                    // As on macOS: a sample taken under another flat field
                    // (or none) is not applied.
                    let whiteBalanced = LocalAdjustmentProcessor.applyNeutralWhiteBalance(
                        to: saturated,
                        correction: settings.neutralWhiteBalance.flatMap {
                            $0.sourceFlatFieldRevision == settings.sourceFlatFieldRevision ? $0 : nil
                        }
                    )
                    let locallyAdjusted = LocalAdjustmentProcessor.apply(
                        to: whiteBalanced,
                        at: NormalizedPoint(x: normalizedX, y: normalizedY),
                        adjustments: settings.localAdjustments,
                        skinProtection: settings.skinProtection
                    )
                    let graded = ThreeWayColorGrader.grade(
                        locallyAdjusted,
                        grading: settings.colorGrading
                    )
                    let transformed = settings.colorLUT?.sample(graded) ?? graded
                    result = LocalAdjustmentProcessor.blendCreativeEffect(
                        original: locallyAdjusted,
                        transformed: transformed,
                        skinProtection: settings.skinProtection
                    )
                }

                output[offset] = byte(result.red)
                output[offset + 1] = byte(result.green)
                output[offset + 2] = byte(result.blue)
                // Preserve source alpha exactly.
                output[offset + 3] = image.pixels[offset + 3]
            }
        }
        return try RGBA8Image(width: image.width, height: image.height, pixels: output)
    }

    private static func developedChannel(
        _ source: Double,
        low: Double,
        high: Double,
        gamma: Double
    ) -> Double {
        let span = max(high - low, 0.001)
        let normalized = clamp((high - source) / span)
        let curved = pow(normalized, gamma)
        return curved * curved * (3 - 2 * curved)
    }

    private static func encoded(_ linear: RGBValue) -> RGBValue {
        RGBValue(
            red: sRGBEncode(linear.red),
            green: sRGBEncode(linear.green),
            blue: sRGBEncode(linear.blue)
        )
    }

    private static func decoded(_ encoded: RGBValue) -> RGBValue {
        RGBValue(
            red: sRGBDecode(encoded.red),
            green: sRGBDecode(encoded.green),
            blue: sRGBDecode(encoded.blue)
        )
    }

    private static func sRGBDecode(_ encoded: Double) -> Double {
        let value = max(0, encoded.isFinite ? encoded : 0)
        if value <= 0.04045 { return value / 12.92 }
        return pow((value + 0.055) / 1.055, 2.4)
    }

    private static func sRGBEncode(_ linear: Double) -> Double {
        if linear <= 0.003_130_8 { return max(0, linear) * 12.92 }
        return 1.055 * pow(max(0, linear), 1 / 2.4) - 0.055
    }

    private static func clampedGamma(_ value: Double) -> Double {
        min(8, max(0.05, value.isFinite ? value : 1))
    }

    private static func clamp(_ value: Double) -> Double {
        min(1, max(0, value))
    }

    private static func byte(_ value: Double) -> UInt8 {
        UInt8((clamp(value) * 255).rounded())
    }
}
