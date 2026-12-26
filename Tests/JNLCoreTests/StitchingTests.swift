import Foundation
import Testing
import JNLCore

@Suite("JNLCore multi-exposure capture")
struct StitchingTests {
    @Test("Registration recovers a shifted and rotated synthetic shot")
    func registrationQuality() throws {
        let truth = try synthetic(width: 128, height: 72)
        let expected = StitchTransform(translationX: -11.5, translationY: 4.25)
        let shot = try transformed(truth, by: expected, vignette: true, noise: 0.0007)
        let registration = try FilmCaptureEngine.register(shot, to: truth, previewDimension: 80, minimumOverlap: 0.08)
        print("REG", registration)

        #expect(abs(registration.transform.translationX - expected.translationX) < 0.3)
        #expect(abs(registration.transform.translationY - expected.translationY) < 0.3)
        #expect(abs(registration.transform.rotationDegrees - expected.rotationDegrees) < 0.3)
        #expect(abs(registration.transform.scale - expected.scale) < 0.01)
        #expect(registration.overlapFraction > 0.7)
    }

    @Test("Stitch equalises shading and keeps the overlap seam within noise")
    func stitchSeam() throws {
        let truth = try synthetic(width: 96, height: 56)
        let expected = StitchTransform(translationX: -14, translationY: 0)
        let first = try transformed(truth, by: .identity, vignette: true, noise: 0.0004)
        let second = try transformed(truth, by: expected, vignette: true, noise: 0.0004)
        let result = try FilmCaptureEngine.stitch([
            StitchPart(identifier: "A.dng", image: first),
            StitchPart(identifier: "B.dng", image: second),
        ], options: StitchOptions(registrationPreviewDimension: 80, tileSize: 32))

        #expect(result.image.width >= truth.width + 10)
        #expect(result.image.height == truth.height)
        #expect(result.registrations.count == 2)
        #expect(result.metadata.partIdentifiers == ["A.dng", "B.dng"])

        // Compare the centre band, away from canvas edges and the vignette.
        var error = 0.0
        var count = 0
        for y in 8..<(truth.height - 8) {
            for x in 8..<(truth.width - 8) {
                guard let actual = result.image.sampled(x: Double(x) + 14, y: Double(y)),
                      let expected = truth.sampled(x: Double(x), y: Double(y)) else { continue }
                error += Double(abs(actual.x - expected.x) + abs(actual.y - expected.y) + abs(actual.z - expected.z)) / 3
                count += 1
            }
        }
        #expect(count > 100)
        #expect(error / Double(count) < 0.015)
    }

    @Test("Bracket merge rejects clipped values and preserves linear radiance")
    func exposureMerge() throws {
        let truth = try synthetic(width: 64, height: 40)
        let dark = try scaled(truth, by: 0.5)
        let bright = try scaled(truth, by: 2)
        let result = try FilmCaptureEngine.merge([
            ExposureBracket(identifier: "-1.dng", image: dark, exposureEV: -1),
            ExposureBracket(identifier: "0.dng", image: truth, exposureEV: 0),
            ExposureBracket(identifier: "+1.dng", image: bright, exposureEV: 1),
        ])
        #expect(result.image.width == truth.width && result.image.height == truth.height)
        #expect(result.contributingSamples == truth.width * truth.height)
        let centre = try #require(result.image.sampled(x: 32.5, y: 20.5))
        let expected = try #require(truth.sampled(x: 32.5, y: 20.5))
        #expect(abs(centre.x - expected.x) < 0.01)
        #expect(abs(centre.y - expected.y) < 0.01)
        #expect(abs(centre.z - expected.z) < 0.01)
    }

    @Test("Suggestions remain proposals and distinguish brackets from stitch shots")
    func grouping() throws {
        let image = try synthetic(width: 32, height: 20)
        let now = Date(timeIntervalSince1970: 1_000)
        let bracket = (0..<3).map { index in
            CaptureCandidate(identifier: "bracket\(index)", capturedAt: now.addingTimeInterval(Double(index)),
                             exposureEV: Double(index - 1), image: image)
        }
        let stitch = (0..<3).map { index in
            CaptureCandidate(identifier: "stitch\(index)", capturedAt: now.addingTimeInterval(30 + Double(index)),
                             image: image)
        }
        let suggestions = FilmCaptureEngine.suggestGroups(bracket + stitch)
        #expect(suggestions.contains { $0.kind == .exposureMerge && $0.identifiers.count == 3 })
        #expect(suggestions.allSatisfy { $0.identifiers.allSatisfy { $0 != "merged" } })
    }

    private func synthetic(width: Int, height: Int) throws -> LinearRGBImage {
        var pixels = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let fx = Double(x) / Double(width - 1)
                let fy = Double(y) / Double(height - 1)
                let detail = 0.06 * sin(Double(x) * 0.37) * cos(Double(y) * 0.23)
                let offset = (y * width + x) * 3
                pixels[offset] = Float(0.20 + fx * 0.62 + detail)
                pixels[offset + 1] = Float(0.14 + fy * 0.56 + detail * 0.7)
                pixels[offset + 2] = Float(0.12 + (fx + fy) * 0.26 + detail * 0.4)
            }
        }
        return try LinearRGBImage(width: width, height: height, pixels: pixels)
    }

    /// Generates a shot whose source-to-reference transform is `transform`.
    private func transformed(_ reference: LinearRGBImage, by transform: StitchTransform,
                             vignette: Bool, noise: Double) throws -> LinearRGBImage {
        var pixels = [Float](repeating: 0, count: reference.width * reference.height * 3)
        var state: UInt64 = 0x1234_5678
        for y in 0..<reference.height {
            for x in 0..<reference.width {
                let source = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                let referencePoint = transform.applying(to: source, width: reference.width, height: reference.height)
                var value = reference.sampled(x: referencePoint.x, y: referencePoint.y) ?? .zero
                let dx = (Double(x) - Double(reference.width) / 2) / Double(reference.width)
                let dy = (Double(y) - Double(reference.height) / 2) / Double(reference.height)
                let shade = vignette ? Float(1 - 0.14 * (dx * dx + dy * dy)) : 1
                state = state &* 2862933555777941757 &+ 3037000493
                let random = Double(state & 0xffff) / 65535 - 0.5
                value = value * shade + Float(random * noise)
                let offset = (y * reference.width + x) * 3
                pixels[offset] = max(0, value.x)
                pixels[offset + 1] = max(0, value.y)
                pixels[offset + 2] = max(0, value.z)
            }
        }
        return try LinearRGBImage(width: reference.width, height: reference.height, pixels: pixels)
    }

    private func scaled(_ image: LinearRGBImage, by factor: Float) throws -> LinearRGBImage {
        try LinearRGBImage(width: image.width, height: image.height,
                           pixels: image.pixels.map { min(1, max(0, $0 * factor)) })
    }
}

