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
        #expect(FilmFrameAnalyzer.analyze(rgba8: [], width: Int.max, height: 24) == .fallback)
    }

    @Test("Top-first decoder rows produce bottom-left aperture coordinates")
    func topFirstRowsNormalizeToImageCoordinates() throws {
        let memoryAperture = NormalizedRect(x: 0.18, y: 0.08, width: 0.76, height: 0.66)
        let pixels = syntheticNegative(width: 200, height: 150, aperture: memoryAperture)
        let image = try RGBA8Image(width: 200, height: 150, pixels: pixels)

        let topFirst = FilmFrameAnalyzer.analyze(image, transferFunction: .sRGB)
        let bottomFirst = FilmFrameAnalyzer.analyze(
            rgba8: pixels,
            width: image.width,
            height: image.height,
            transferFunction: .sRGB,
            rowOrder: .bottomToTop
        )
        let expectedImageAperture = memoryAperture.verticallyFlipped()

        #expect(topFirst.confidence >= 0.18)
        #expect(bottomFirst.confidence >= 0.18)
        #expect(abs(topFirst.aperture.y - expectedImageAperture.y) < 0.07)
        #expect(abs(topFirst.aperture.maxY - expectedImageAperture.maxY) < 0.07)
        #expect(abs(bottomFirst.aperture.y - memoryAperture.y) < 0.07)
        #expect(abs(bottomFirst.aperture.maxY - memoryAperture.maxY) < 0.07)
        #expect(abs(topFirst.aperture.y - bottomFirst.aperture.y) > 0.10)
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

        for turns in 0..<4 {
            for flipped in [false, true] {
                let displayed = original.oriented(
                    quarterTurns: turns,
                    horizontallyFlipped: flipped
                )
                let source = displayed.unoriented(
                    quarterTurns: turns,
                    horizontallyFlipped: flipped
                )
                #expect(abs(source.x - original.x) < 0.000_001)
                #expect(abs(source.y - original.y) < 0.000_001)
                #expect(abs(source.width - original.width) < 0.000_001)
                #expect(abs(source.height - original.height) < 0.000_001)

                let displayedFromImageSpace = original
                    .verticallyFlipped()
                    .oriented(
                        quarterTurns: turns,
                        horizontallyFlipped: flipped
                    )
                let imageSpace = displayedFromImageSpace
                    .unoriented(
                        quarterTurns: turns,
                        horizontallyFlipped: flipped
                    )
                    .verticallyFlipped()
                #expect(abs(imageSpace.x - original.x) < 0.000_001)
                #expect(abs(imageSpace.y - original.y) < 0.000_001)
                #expect(abs(imageSpace.width - original.width) < 0.000_001)
                #expect(abs(imageSpace.height - original.height) < 0.000_001)
            }
        }
    }

    @Test("Manual aperture insets preserve a safe image extent")
    func manualApertureInsetsPreserveSafeExtent() {
        let automatic = NormalizedRect(x: 0.18, y: 0.14, width: 0.76, height: 0.73)
        let originalInsets = FilmApertureInsets(aperture: automatic)
        let roundTripped = originalInsets.aperture()
        #expect(abs(roundTripped.x - automatic.x) < 0.000_001)
        #expect(abs(roundTripped.y - automatic.y) < 0.000_001)
        #expect(abs(roundTripped.width - automatic.width) < 0.000_001)
        #expect(abs(roundTripped.height - automatic.height) < 0.000_001)

        let narrowed = originalInsets
            .setting(.left, to: 0.94)
            .aperture()
        #expect(narrowed.width >= 0.06)
        #expect(narrowed.x >= 0)
        #expect(narrowed.maxX <= 1)

        let topAdjusted = originalInsets
            .setting(.top, to: 0.22)
            .aperture()
        #expect(abs((1 - topAdjusted.maxY) - 0.22) < 0.000_001)
    }

    @Test("Film analysis retains automatic aperture under manual override")
    func manualApertureOverrideIsReversible() throws {
        var analysis = FilmAnalysis.fallback
        let automatic = analysis.aperture
        let manual = NormalizedRect(x: 0.12, y: 0.16, width: 0.72, height: 0.68)

        analysis.setManualAperture(manual)
        #expect(analysis.isManuallyAdjusted)
        #expect(analysis.aperture == automatic)
        #expect(analysis.effectiveAperture == manual)

        let decoded = try JSONDecoder().decode(
            FilmAnalysis.self,
            from: JSONEncoder().encode(analysis)
        )
        #expect(decoded == analysis)

        analysis.setManualAperture(nil)
        #expect(!analysis.isManuallyAdjusted)
        #expect(analysis.effectiveAperture == automatic)
    }

    @Test("Older film analysis JSON decodes without a manual override")
    func legacyFilmAnalysisDecodesWithoutManualAperture() throws {
        let encoded = try JSONEncoder().encode(FilmAnalysis.fallback)
        var object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "manualAperture")

        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(FilmAnalysis.self, from: legacyData)
        #expect(!decoded.isManuallyAdjusted)
        #expect(decoded.effectiveAperture == decoded.aperture)
    }

    @Test("RAW decode revision round trips and old JSON means legacy")
    func rawDecodeRevisionRoundTrip() throws {
        var analysis = FilmAnalysis.fallback
        analysis.rawDecodeRevision = .extendedHighlights
        let decoded = try JSONDecoder().decode(FilmAnalysis.self, from: JSONEncoder().encode(analysis))
        #expect(decoded.rawDecodeRevision == .extendedHighlights)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(analysis)) as? [String: Any])
        object.removeValue(forKey: "rawDecodeRevision")
        let old = try JSONDecoder().decode(FilmAnalysis.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.rawDecodeRevision == nil && old.effectiveRawDecodeRevision == .legacy)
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

        // A sample above the declared maximum is clipped, not a crash.
        var overRange = Data("P6\n1 1\n100\n".utf8)
        overRange.append(contentsOf: [101, 50, 0])
        let decoded = try PortablePixmap.decode(overRange)
        #expect(Array(decoded.pixels.prefix(3)) == [255, 128, 0])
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
