import Foundation
import Testing
import JNLCore

@Suite("JNLCore deterministic negative development")
struct NegativeDeveloperTests {
    @Test("Neutral curve has stable inversion endpoints and midpoint")
    func neutralCurveGoldenPixels() throws {
        let image = try RGBA8Image(
            width: 3,
            height: 1,
            pixels: [
                51, 51, 51, 17,
                128, 128, 128, 127,
                204, 204, 204, 255
            ]
        )
        let output = try NegativeDeveloper.develop(
            image,
            analysis: analysis(aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1)),
            settings: NegativeDevelopmentSettings(
                gammaScale: 1,
                saturation: 1,
                preserveSprockets: false
            )
        )

        #expect(output.pixels == [
            255, 255, 255, 17,
            126, 126, 126, 127,
            0, 0, 0, 255
        ])
    }

    @Test("Preserved film edge distinguishes matte from neutral sprocket holes")
    func sprocketMatteGoldenPixels() throws {
        var pixels = [UInt8](repeating: 128, count: 4 * 4 * 4)
        for alpha in stride(from: 3, to: pixels.count, by: 4) { pixels[alpha] = 255 }
        setPixel(&pixels, width: 4, x: 0, y: 0, red: 205, green: 112, blue: 82)
        setPixel(&pixels, width: 4, x: 3, y: 0, red: 245, green: 245, blue: 242)

        let output = try NegativeDeveloper.develop(
            RGBA8Image(width: 4, height: 4, pixels: pixels),
            analysis: analysis(aperture: NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)),
            settings: NegativeDevelopmentSettings(gammaScale: 1, borderTone: .warmWhite)
        )

        #expect(pixel(output, x: 0, y: 0) == [34, 31, 29, 255])
        #expect(pixel(output, x: 3, y: 0) == [247, 243, 236, 255])
        #expect(pixel(output, x: 1, y: 1) != [34, 31, 29, 255])
    }

    @Test("Top-first rows map asymmetric sprocket pixels to bottom-left aperture")
    func topFirstSprocketRowsUseImageCoordinates() throws {
        var pixels = [UInt8](repeating: 128, count: 4 * 8 * 4)
        for alpha in stride(from: 3, to: pixels.count, by: 4) { pixels[alpha] = 255 }
        setPixel(&pixels, width: 4, x: 1, y: 0, red: 245, green: 245, blue: 242)
        setPixel(&pixels, width: 4, x: 1, y: 7, red: 205, green: 112, blue: 82)

        let output = try NegativeDeveloper.develop(
            RGBA8Image(width: 4, height: 8, pixels: pixels),
            analysis: analysis(aperture: NormalizedRect(x: 0, y: 0.20, width: 1, height: 0.60)),
            settings: NegativeDevelopmentSettings(gammaScale: 1, borderTone: .warmWhite)
        )

        #expect(pixel(output, x: 1, y: 0) == [247, 243, 236, 255])
        #expect(pixel(output, x: 1, y: 7) == [34, 31, 29, 255])
    }

    @Test("Manual aperture is the effective sprocket boundary")
    func manualApertureControlsBoundary() throws {
        let image = try RGBA8Image(
            width: 4,
            height: 4,
            pixels: [UInt8](repeating: 128, count: 4 * 4 * 4)
        )
        var profile = analysis(aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1))
        profile.setManualAperture(NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let output = try NegativeDeveloper.develop(image, analysis: profile)

        #expect(pixel(output, x: 0, y: 0).prefix(3) == [34, 31, 29])
        #expect(pixel(output, x: 1, y: 1).prefix(3) != [34, 31, 29])
    }

    @Test("Shared developer applies grading and LUT only to the image aperture")
    func sharedColorPipeline() throws {
        let image = try RGBA8Image(
            width: 2,
            height: 1,
            pixels: [128, 128, 128, 255, 128, 128, 128, 255]
        )
        let grading = ThreeWayColorGrading(
            midtones: TonalColorAdjustment(hueDegrees: 0, amount: 0.8)
        )
        let output = try NegativeDeveloper.develop(
            image,
            analysis: analysis(aperture: NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1)),
            settings: NegativeDevelopmentSettings(
                gammaScale: 1,
                saturation: 1,
                preserveSprockets: true,
                colorGrading: grading
            )
        )

        #expect(pixel(output, x: 0, y: 0).prefix(3) == [34, 31, 29])
        #expect(pixel(output, x: 1, y: 0)[0] > pixel(output, x: 1, y: 0)[1])
    }

    @Test("sRGB analysis does not double-encode WIC or PPM bytes")
    func sRGBAnalysisTransferFunction() throws {
        var pixels = [UInt8](repeating: 0, count: 160 * 120 * 4)
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            pixels[offset] = 128
            pixels[offset + 1] = 64
            pixels[offset + 2] = 32
            pixels[offset + 3] = 255
        }
        let image = try RGBA8Image(width: 160, height: 120, pixels: pixels)
        let sRGB = FilmFrameAnalyzer.analyze(image, transferFunction: .sRGB)
        let linear = FilmFrameAnalyzer.analyze(image, transferFunction: .linearSRGB)

        #expect(sRGB.low != linear.low)
        #expect(sRGB.high != linear.high)
    }

    @Test("Portable resize keeps aspect ratio and samples deterministic centers")
    func portableResize() throws {
        let pixels: [UInt8] = [
            1, 2, 3, 4,   5, 6, 7, 8,   9, 10, 11, 12,   13, 14, 15, 16,
            17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32
        ]
        let image = try RGBA8Image(width: 4, height: 2, pixels: pixels)
        let resized = try image.resizedToFit(maxDimension: 2)
        #expect(resized.width == 2)
        #expect(resized.height == 1)
        #expect(resized.pixels == [21, 22, 23, 24, 29, 30, 31, 32])
    }

    private func analysis(aperture: NormalizedRect) -> FilmAnalysis {
        FilmAnalysis(
            aperture: aperture,
            low: RGBValue(red: 0.2, green: 0.2, blue: 0.2),
            high: RGBValue(red: 0.8, green: 0.8, blue: 0.8),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 1,
            filmBaseSampleCount: 1
        )
    }

    private func setPixel(
        _ pixels: inout [UInt8],
        width: Int,
        x: Int,
        y: Int,
        red: UInt8,
        green: UInt8,
        blue: UInt8
    ) {
        let offset = (y * width + x) * 4
        pixels[offset] = red
        pixels[offset + 1] = green
        pixels[offset + 2] = blue
    }

    private func pixel(_ image: RGBA8Image, x: Int, y: Int) -> [UInt8] {
        let offset = (y * image.width + x) * 4
        return Array(image.pixels[offset..<(offset + 4)])
    }
}
