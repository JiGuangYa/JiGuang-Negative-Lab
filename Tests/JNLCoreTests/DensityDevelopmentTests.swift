import Foundation
import Testing
import JNLCore

@Suite("JNLCore density-domain development")
struct DensityDevelopmentTests {
    @Test("Float analyzer rejects dimensions that overflow its buffer size")
    func floatAnalyzerRejectsOverflowingDimensions() {
        #expect(LinearDensityAnalyzer.analyze(
            rgba: [], width: Int.max, height: Int.max,
            aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        ) == nil)
    }

    @Test("Optical-density anchors and geometric midpoint are exact")
    func densityAnchors() {
        let base = RGBValue(red: 0.80, green: 0.60, blue: 0.40)
        let dense = RGBValue(red: 0.08, green: 0.06, blue: 0.04)
        let profile = DensityDevelopmentProfile(
            analysis: analysis(base: base, dense: dense)
        )

        #expect(profile.isValid)
        expect(profile.normalizedDensity(forLinearRGB: base), equals: RGBValue(red: 0, green: 0, blue: 0))
        expect(profile.normalizedDensity(forLinearRGB: dense), equals: RGBValue(red: 1, green: 1, blue: 1))
        expect(
            profile.normalizedDensity(
                forLinearRGB: RGBValue(
                    red: sqrt(base.red * dense.red),
                    green: sqrt(base.green * dense.green),
                    blue: sqrt(base.blue * dense.blue)
                )
            ),
            equals: RGBValue(red: 0.5, green: 0.5, blue: 0.5)
        )
        #expect(abs(profile.densityRange.red - 1) < 0.000_001)
        #expect(abs(profile.densityRange.green - 1) < 0.000_001)
        #expect(abs(profile.densityRange.blue - 1) < 0.000_001)
    }

    @Test("Density v1 paper curve preserves endpoints")
    func paperCurveEndpoints() {
        for grade in [0.001, 0.5, 1.0, 2.4, 8.0] {
            #expect(abs(DensityDevelopmentProfile.paperCurve(0, grade: grade)) < 0.000_001)
            #expect(abs(DensityDevelopmentProfile.paperCurve(1, grade: grade) - 1) < 0.000_001)
        }
    }

    @Test("Crosstalk strength has stable identity and full-transform endpoints")
    func crosstalkStrengthEndpoints() {
        let matrix = DensityCrosstalkMatrix(
            row0: RGBValue(red: 0, green: 1, blue: 0),
            row1: RGBValue(red: 0, green: 0, blue: 1),
            row2: RGBValue(red: 1, green: 0, blue: 0)
        )
        let value = RGBValue(red: 0.2, green: 0.5, blue: 0.9)
        #expect(matrix.applying(to: value, strength: 0) == value)
        expect(
            matrix.applying(to: value, strength: 1),
            equals: RGBValue(red: 0.5, green: 0.9, blue: 0.2)
        )
    }

    @Test("Float analyzer preserves sub-8-bit shadows and rejects neutral holes")
    func floatAnalyzerPrecisionAndSprockets() throws {
        let width = 40
        let height = 30
        let aperture = NormalizedRect(x: 0.20, y: 0.20, width: 0.60, height: 0.60)
        var pixels = linearFixture(
            width: width,
            height: height,
            aperture: aperture,
            rowOrder: .bottomToTop
        )

        // Neutral bright holes outside the aperture must not replace the
        // chromatic orange film-base estimate.
        for y in 0..<5 {
            for x in 0..<width / 2 {
                setLinearPixel(&pixels, width: width, x: x, y: y, rgb: [1, 1, 1])
            }
        }
        // Non-finite samples inside the aperture are ignored rather than
        // becoming artificial Dmax values.
        setLinearPixel(&pixels, width: width, x: 20, y: 15, rgb: [.nan, .infinity, -.infinity])

        let statistics = try #require(
            LinearDensityAnalyzer.analyze(
                rgba: pixels,
                width: width,
                height: height,
                aperture: aperture,
                rowOrder: .bottomToTop
            )
        )
        #expect(abs(statistics.filmBaseLinear.red - 0.80) < 0.001)
        #expect(abs(statistics.filmBaseLinear.green - 0.45) < 0.001)
        #expect(abs(statistics.filmBaseLinear.blue - 0.25) < 0.001)
        #expect(statistics.maximumDensityLinear.red < 1.0 / 255.0)
        #expect(abs(statistics.maximumDensityLinear.red - 0.000_7) < 0.000_01)
    }

    @Test("Float analyzer recognizes a neutral black-and-white film base")
    func neutralBlackAndWhiteFilmBase() throws {
        let width = 40
        let height = 30
        let aperture = NormalizedRect(x: 0.20, y: 0.20, width: 0.60, height: 0.60)
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let normalizedX = (Double(x) + 0.5) / Double(width)
                let normalizedY = (Double(y) + 0.5) / Double(height)
                let inside = normalizedX >= aperture.x && normalizedX <= aperture.maxX
                    && normalizedY >= aperture.y && normalizedY <= aperture.maxY
                setLinearPixel(
                    &pixels,
                    width: width,
                    x: x,
                    y: y,
                    rgb: inside ? [0.025, 0.025, 0.025] : [0.62, 0.62, 0.62]
                )
            }
        }
        // Illuminated sprocket holes remain excluded from the base anchor.
        for x in 0..<width / 2 {
            setLinearPixel(&pixels, width: width, x: x, y: 0, rgb: [1, 1, 1])
        }

        let statistics = try #require(
            LinearDensityAnalyzer.analyze(
                rgba: pixels,
                width: width,
                height: height,
                aperture: aperture
            )
        )
        #expect(abs(statistics.filmBaseLinear.red - 0.62) < 0.001)
        #expect(abs(statistics.filmBaseLinear.green - 0.62) < 0.001)
        #expect(abs(statistics.filmBaseLinear.blue - 0.62) < 0.001)
    }

    @Test("Near-light neutral border is not mistaken for a film base")
    func nearLightNeutralBorderFallsBack() throws {
        let width = 64
        let height = 48
        let aperture = NormalizedRect(x: 0.20, y: 0.20, width: 0.60, height: 0.60)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width)
                let v = (Double(y) + 0.5) / Double(height)
                let inside = u >= aperture.x && u <= aperture.maxX && v >= aperture.y && v <= aperture.maxY
                let rgb: [Float] = inside ? [0.08, 0.04, 0.02] : [0.875, 0.914, 0.963]
                let offset = (y * width + x) * 4
                pixels[offset] = rgb[0]
                pixels[offset + 1] = rgb[1]
                pixels[offset + 2] = rgb[2]
                pixels[offset + 3] = 1
            }
        }
        let statistics = try #require(
            LinearDensityAnalyzer.analyze(rgba: pixels, width: width, height: height, aperture: aperture)
        )
        #expect(statistics.filmBaseSource == .frameHighlight)
        #expect(statistics.filmBaseSampleCount == 0)
    }

    @Test("A slide-like positive frame keeps a near-light neutral rebate out of Dmin")
    func slideLikePositiveBorderFallsBack() throws {
        let width = 64
        let height = 48
        let aperture = NormalizedRect(x: 0.20, y: 0.20, width: 0.60, height: 0.60)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width)
                let v = (Double(y) + 0.5) / Double(height)
                let inside = u >= aperture.x && u <= aperture.maxX && v >= aperture.y && v <= aperture.maxY
                let rgb: [Float] = inside ? [0.42, 0.39, 0.34] : [0.875, 0.914, 0.963]
                let offset = (y * width + x) * 4
                pixels[offset] = rgb[0]
                pixels[offset + 1] = rgb[1]
                pixels[offset + 2] = rgb[2]
                pixels[offset + 3] = 1
            }
        }
        let statistics = try #require(
            LinearDensityAnalyzer.analyze(rgba: pixels, width: width, height: height, aperture: aperture)
        )
        #expect(statistics.filmBaseSource == .frameHighlight)
    }

    @Test("Float analyzer maps top-first and bottom-first rasters identically")
    func floatAnalyzerRowOrder() throws {
        let width = 44
        let height = 32
        let aperture = NormalizedRect(x: 0.18, y: 0.12, width: 0.64, height: 0.52)
        let bottom = try #require(
            LinearDensityAnalyzer.analyze(
                rgba: linearFixture(
                    width: width,
                    height: height,
                    aperture: aperture,
                    rowOrder: .bottomToTop
                ),
                width: width,
                height: height,
                aperture: aperture,
                rowOrder: .bottomToTop
            )
        )
        let top = try #require(
            LinearDensityAnalyzer.analyze(
                rgba: linearFixture(
                    width: width,
                    height: height,
                    aperture: aperture,
                    rowOrder: .topToBottom
                ),
                width: width,
                height: height,
                aperture: aperture,
                rowOrder: .topToBottom
            )
        )
        expect(bottom.filmBaseLinear, equals: top.filmBaseLinear)
        expect(bottom.maximumDensityLinear, equals: top.maximumDensityLinear)
    }

    @Test("Invalid density profile falls back to legacy pixels")
    func invalidDensityFallsBack() throws {
        let invalid = analysis(
            base: RGBValue(red: 0.1, green: 0.1, blue: 0.1),
            dense: RGBValue(red: 0.2, green: 0.2, blue: 0.2)
        )
        let image = try RGBA8Image(
            width: 2,
            height: 1,
            pixels: [64, 92, 128, 255, 190, 150, 120, 255]
        )
        let legacy = try NegativeDeveloper.develop(
            image,
            analysis: invalid,
            settings: NegativeDevelopmentSettings(
                gammaScale: 1,
                saturation: 1,
                preserveSprockets: false,
                conversionMethod: .adaptiveLegacy
            )
        )
        let requestedDensity = try NegativeDeveloper.develop(
            image,
            analysis: invalid,
            settings: NegativeDevelopmentSettings(
                gammaScale: 1,
                saturation: 1,
                preserveSprockets: false,
                conversionMethod: .densityV1
            )
        )
        #expect(requestedDensity == legacy)
    }

    @Test("Density and legacy defaults resolve independently")
    func methodDefaultsAndLegacyJSON() throws {
        #expect(
            NegativeDevelopmentSettings(conversionMethod: .densityV1).saturation
                == NegativeDevelopmentSettings.defaultDensitySaturation
        )
        #expect(
            NegativeDevelopmentSettings(conversionMethod: .adaptiveLegacy).saturation
                == NegativeDevelopmentSettings.defaultSaturation
        )

        let legacyJSON = """
        {
          "exposure": 0.25,
          "contrast": 0.08,
          "highlights": -0.2,
          "shadows": 0.15,
          "whites": 0.08,
          "blacks": -0.06,
          "temperature": 200,
          "tint": 5,
          "saturation": 0,
          "gamma": 0.88,
          "preserveSprockets": true,
          "borderTone": "warmWhite"
        }
        """
        let decoded = try JSONDecoder().decode(
            FilmAdjustments.self,
            from: Data(legacyJSON.utf8)
        )
        #expect(decoded.negativeConversionMethod == nil)
        #expect(decoded.resolvedNegativeConversionMethod == .adaptiveLegacy)
        #expect(FilmAdjustments().resolvedNegativeConversionMethod == .densityV1)
    }

    private func analysis(base: RGBValue, dense: RGBValue) -> FilmAnalysis {
        FilmAnalysis(
            aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1),
            low: RGBValue(red: 0.2, green: 0.2, blue: 0.2),
            high: RGBValue(red: 0.8, green: 0.8, blue: 0.8),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 1_000,
            filmBaseSampleCount: 100,
            densityStatistics: DensityStatistics(
                filmBaseLinear: base,
                maximumDensityLinear: dense,
                apertureSampleCount: 1_000,
                filmBaseSampleCount: 100
            )
        )
    }

    private func linearFixture(
        width: Int,
        height: Int,
        aperture: NormalizedRect,
        rowOrder: RGBA8RowOrder
    ) -> [Float] {
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let normalizedX = (Double(x) + 0.5) / Double(width)
                let memoryY = (Double(y) + 0.5) / Double(height)
                let sourceY = rowOrder == .topToBottom ? 1 - memoryY : memoryY
                let inside = normalizedX >= aperture.x && normalizedX <= aperture.maxX
                    && sourceY >= aperture.y && sourceY <= aperture.maxY
                setLinearPixel(
                    &pixels,
                    width: width,
                    x: x,
                    y: y,
                    rgb: inside ? [0.000_7, 0.000_6, 0.000_5] : [0.80, 0.45, 0.25]
                )
            }
        }
        return pixels
    }

    private func setLinearPixel(
        _ pixels: inout [Float],
        width: Int,
        x: Int,
        y: Int,
        rgb: [Float]
    ) {
        let offset = (y * width + x) * 4
        pixels[offset] = rgb[0]
        pixels[offset + 1] = rgb[1]
        pixels[offset + 2] = rgb[2]
        pixels[offset + 3] = 1
    }

    private func expect(_ value: RGBValue, equals expected: RGBValue, tolerance: Double = 0.000_001) {
        #expect(abs(value.red - expected.red) < tolerance)
        #expect(abs(value.green - expected.green) < tolerance)
        #expect(abs(value.blue - expected.blue) < tolerance)
    }
}
