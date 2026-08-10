import Foundation
import Testing
import JNLCore

@Suite("JNLCore cross-platform film analysis")
struct FilmFrameAnalyzerTests {
    @Test("Synthetic negative detects aperture and film base")
    func syntheticNegativeDetectsApertureAndFilmBase() {
        let expected = NormalizedRect(x: 0.18, y: 0.14, width: 0.76, height: 0.73)
        let pixels = syntheticNegative(width: 160, height: 120, aperture: expected)
        let analysis = FilmFrameAnalyzer.analyze(rgba8: pixels, width: 160, height: 120)

        #expect(analysis.confidence >= 0.18)
        #expect(abs(analysis.aperture.x - expected.x) < 0.07)
        #expect(abs(analysis.aperture.y - expected.y) < 0.07)
        #expect(abs(analysis.aperture.maxX - expected.maxX) < 0.07)
        #expect(abs(analysis.aperture.maxY - expected.maxY) < 0.07)
        #expect(analysis.apertureSampleCount > 4_000)
        #expect(analysis.filmBaseSampleCount > 16)
    }

    @Test("Flat image uses safe fallback")
    func flatImageUsesSafeFallback() {
        var pixels = [UInt8](repeating: 112, count: 160 * 120 * 4)
        for alpha in stride(from: 3, to: pixels.count, by: 4) {
            pixels[alpha] = 255
        }

        let analysis = FilmFrameAnalyzer.analyze(rgba8: pixels, width: 160, height: 120)
        #expect(analysis.confidence < 0.18)
        #expect(analysis.aperture == .nearlyFullFrame)
    }

    @Test("Invalid buffers use deterministic fallback")
    func invalidBufferUsesDeterministicFallback() {
        #expect(FilmFrameAnalyzer.analyze(rgba8: [], width: 160, height: 120) == .fallback)
        #expect(FilmFrameAnalyzer.analyze(rgba8: [0, 0, 0, 255], width: 1, height: 1) == .fallback)
    }

    @Test("Normalized rectangle orientation round trips")
    func normalizedRectOrientationRoundTrip() {
        let original = NormalizedRect(x: 0.12, y: 0.20, width: 0.70, height: 0.55)
        let rotated = original.oriented(quarterTurns: 1, horizontallyFlipped: false)
        let roundTripped = rotated.oriented(quarterTurns: 3, horizontallyFlipped: false)

        #expect(abs(roundTripped.x - original.x) < 0.000_001)
        #expect(abs(roundTripped.y - original.y) < 0.000_001)
        #expect(abs(roundTripped.width - original.width) < 0.000_001)
        #expect(abs(roundTripped.height - original.height) < 0.000_001)

        let flippedTwice = original
            .oriented(quarterTurns: 0, horizontallyFlipped: true)
            .oriented(quarterTurns: 0, horizontallyFlipped: true)
        #expect(flippedTwice == original)
    }

    @Test("Film analysis survives JSON persistence")
    func filmAnalysisJSONRoundTrip() throws {
        let pixels = syntheticNegative(
            width: 160,
            height: 120,
            aperture: NormalizedRect(x: 0.18, y: 0.14, width: 0.76, height: 0.73)
        )
        let analysis = FilmFrameAnalyzer.analyze(rgba8: pixels, width: 160, height: 120)
        let decoded = try JSONDecoder().decode(
            FilmAnalysis.self,
            from: JSONEncoder().encode(analysis)
        )
        #expect(decoded == analysis)
    }

    @Test("PPM adapter round trips and reads comments")
    func portablePixmapRoundTripAndComments() throws {
        let pixels: [UInt8] = [
            0, 32, 255, 255,
            128, 64, 16, 255
        ]
        let image = try RGBA8Image(width: 2, height: 1, pixels: pixels)
        #expect(try PortablePixmap.decode(PortablePixmap.encode(image)) == image)

        var commented = Data("P6\n# JNL cross-platform fixture\n2 1\n255\n".utf8)
        commented.append(contentsOf: [0, 32, 255, 128, 64, 16])
        #expect(try PortablePixmap.decode(commented) == image)
    }

    @Test("PPM adapter rejects malformed payloads")
    func portablePixmapRejectsMalformedPayload() {
        #expect(throws: PortablePixmapError.self) {
            try PortablePixmap.decode(Data("P3\n1 1\n255\n0 0 0".utf8))
        }
        #expect(throws: PortablePixmapError.self) {
            try PortablePixmap.decode(Data("P6\n1 1\n65535\n".utf8))
        }
        #expect(throws: PortablePixmapError.self) {
            try PortablePixmap.decode(Data("P6\n2 1\n255\n\u{0}\u{0}\u{0}".utf8))
        }
    }

    private func syntheticNegative(
        width: Int,
        height: Int,
        aperture: NormalizedRect
    ) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let minX = Int(aperture.x * Double(width))
        let maxX = Int(aperture.maxX * Double(width))
        let minY = Int(aperture.y * Double(height))
        let maxY = Int(aperture.maxY * Double(height))

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let inAperture = x >= minX && x < maxX && y >= minY && y < maxY
                if inAperture {
                    pixels[offset] = UInt8(75 + (x * 3 + y) % 70)
                    pixels[offset + 1] = UInt8(40 + (x + y * 2) % 58)
                    pixels[offset + 2] = UInt8(62 + (x * 2 + y * 3) % 64)
                } else {
                    let isSprocketBand = y < minY || y >= maxY
                    let isHole = isSprocketBand && x > minX && x < maxX
                        && ((x - minX) / 10) % 2 == 0
                        && (y < max(2, minY - 5) || y > min(height - 3, maxY + 4))
                    if isHole {
                        pixels[offset] = 245
                        pixels[offset + 1] = 245
                        pixels[offset + 2] = 242
                    } else {
                        pixels[offset] = 205
                        pixels[offset + 1] = 112
                        pixels[offset + 2] = 82
                    }
                }
                pixels[offset + 3] = 255
            }
        }
        return pixels
    }
}
