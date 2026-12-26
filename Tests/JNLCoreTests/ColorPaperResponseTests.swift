import Foundation
import JNLCore
import Testing

@Suite("JNLCore colour paper response")
struct ColorPaperResponseTests {
    @Test("Neutral paper response is pixel-identical and new conversions seed the model")
    func neutralAndAutomaticSeed() throws {
        var adjustments = FilmAdjustments()
        #expect(adjustments.paperResponse == nil)
        #expect(adjustments.densityCalibration == nil)
        adjustments.enableAutomaticColourResponse()
        #expect(adjustments.paperResponse == .neutral)
        #expect(adjustments.densityCalibration?.hasAutomaticCrosstalk == true)
        #expect(adjustments.densityCalibration?.hasColorChartCalibration == false)
        #expect(DensityCalibration.automaticCrosstalk.crosstalkStrength == 0.70)
    }

    @Test("Soft and contrasty curves preserve endpoints and separate the midpoint")
    func paperCurves() {
        for response in ColorPaperResponse.allCases {
            #expect(abs(response.applying(to: 0, baseGrade: 0.88)) < 0.000_001)
            #expect(abs(response.applying(to: 1, baseGrade: 0.88) - 1) < 0.000_001)
        }
        let soft = ColorPaperResponse.soft.applying(to: 0.5, baseGrade: 0.88)
        let neutral = ColorPaperResponse.neutral.applying(to: 0.5, baseGrade: 0.88)
        let contrasty = ColorPaperResponse.contrasty.applying(to: 0.5, baseGrade: 0.88)
        #expect(soft > neutral)
        #expect(contrasty < neutral)
    }

    @Test("Missing response keeps the historic density pixels")
    func missingIsHistoric() throws {
        let stats = DensityStatistics(
            filmBaseLinear: RGBValue(red: 0.8, green: 0.6, blue: 0.4),
            maximumDensityLinear: RGBValue(red: 0.08, green: 0.06, blue: 0.04),
            apertureSampleCount: 8,
            filmBaseSampleCount: 16,
            filmBaseSource: .filmBorder
        )
        let analysis = FilmAnalysis(
            aperture: .nearlyFullFrame,
            low: RGBValue(red: 0.1, green: 0.1, blue: 0.1),
            high: RGBValue(red: 0.8, green: 0.8, blue: 0.8),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 8,
            filmBaseSampleCount: 16,
            densityStatistics: stats
        )
        let image = try RGBA8Image(width: 1, height: 1, pixels: [128, 128, 128, 255])
        let base = NegativeDevelopmentSettings(
            gammaScale: 0.88,
            saturation: 1,
            preserveSprockets: false,
            conversionMethod: .densityV1
        )
        var explicit = base
        explicit.paperResponse = .neutral
        let missing = try NegativeDeveloper.develop(image, analysis: analysis, settings: base)
        let historic = try NegativeDeveloper.develop(image, analysis: analysis, settings: explicit)
        #expect(missing == historic)
    }

    @Test("Legacy adjustment JSON has no paper response and stays untouched")
    func legacyJSON() throws {
        let data = Data("{\"exposure\":0.25,\"contrast\":0.08,\"highlights\":-0.2,\"shadows\":0.15,\"whites\":0.08,\"blacks\":-0.06,\"temperature\":200,\"tint\":5,\"saturation\":0,\"gamma\":0.88,\"preserveSprockets\":true,\"borderTone\":\"warmWhite\"}".utf8)
        let decoded = try JSONDecoder().decode(FilmAdjustments.self, from: data)
        #expect(decoded.paperResponse == nil)
        #expect(decoded.densityCalibration == nil)
        #expect(decoded.resolvedNegativeConversionMethod == .adaptiveLegacy)
    }
}
