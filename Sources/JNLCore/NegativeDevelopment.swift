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
}

public struct NegativeDevelopmentSettings: Codable, Hashable, Sendable {
    public static let defaultSaturation = 0.42

    public var gammaScale: Double
    public var saturation: Double
    public var preserveSprockets: Bool
    public var borderTone: NegativeBorderTone
    public var colorGrading: ThreeWayColorGrading
    public var colorLUT: CubeLUT?
    public var neutralWhiteBalance: NeutralWhiteBalance?
    public var localAdjustments: [RadialLocalAdjustment]
    public var skinProtection: Double

    public init(
        gammaScale: Double = 0.88,
        saturation: Double = NegativeDevelopmentSettings.defaultSaturation,
        preserveSprockets: Bool = true,
        borderTone: NegativeBorderTone = .warmWhite,
        colorGrading: ThreeWayColorGrading = .neutral,
        colorLUT: CubeLUT? = nil,
        neutralWhiteBalance: NeutralWhiteBalance? = nil,
        localAdjustments: [RadialLocalAdjustment] = [],
        skinProtection: Double = 0
    ) {
        self.gammaScale = gammaScale
        self.saturation = saturation
        self.preserveSprockets = preserveSprockets
        self.borderTone = borderTone
        self.colorGrading = colorGrading
        self.colorLUT = colorLUT
        self.neutralWhiteBalance = neutralWhiteBalance
        self.localAdjustments = Array(localAdjustments.prefix(RadialLocalAdjustment.maximumCount))
        self.skinProtection = min(1, max(0, skinProtection))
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
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            gammaScale: try values.decodeIfPresent(Double.self, forKey: .gammaScale) ?? 0.88,
            saturation: try values.decodeIfPresent(Double.self, forKey: .saturation)
                ?? NegativeDevelopmentSettings.defaultSaturation,
            preserveSprockets: try values.decodeIfPresent(Bool.self, forKey: .preserveSprockets) ?? true,
            borderTone: try values.decodeIfPresent(NegativeBorderTone.self, forKey: .borderTone) ?? .warmWhite,
            colorGrading: try values.decodeIfPresent(ThreeWayColorGrading.self, forKey: .colorGrading) ?? .neutral,
            colorLUT: try values.decodeIfPresent(CubeLUT.self, forKey: .colorLUT),
            neutralWhiteBalance: try values.decodeIfPresent(NeutralWhiteBalance.self, forKey: .neutralWhiteBalance),
            localAdjustments: try values.decodeIfPresent([RadialLocalAdjustment].self, forKey: .localAdjustments) ?? [],
            skinProtection: try values.decodeIfPresent(Double.self, forKey: .skinProtection) ?? 0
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
        let border = encoded(settings.borderTone.linearBorderColor)
        let paper = encoded(settings.borderTone.linearPaperColor)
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
                    let luma = source.red * 0.2126 + source.green * 0.7152 + source.blue * 0.0722
                    let chroma = max(source.red, source.green, source.blue)
                        - min(source.red, source.green, source.blue)
                    result = luma > 0.90 && chroma < 0.14 ? paper : border
                } else {
                    let positive = RGBValue(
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
                    let luma = positive.red * 0.2126
                        + positive.green * 0.7152
                        + positive.blue * 0.0722
                    let saturated = RGBValue(
                        red: clamp(luma + saturation * (positive.red - luma)),
                        green: clamp(luma + saturation * (positive.green - luma)),
                        blue: clamp(luma + saturation * (positive.blue - luma))
                    )
                    let whiteBalanced = LocalAdjustmentProcessor.applyNeutralWhiteBalance(
                        to: saturated,
                        correction: settings.neutralWhiteBalance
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
