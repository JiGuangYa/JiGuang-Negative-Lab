import Foundation
import Testing
import JNLCore

struct FlatFieldHealthTests {
    private func field(bands: Double = 0, vertical: Bool = false, noise: Bool = false) throws -> FlatFieldProfile {
        var pixels = [Float]()
        var seed: UInt32 = 31
        for y in 0..<144 {
            for x in 0..<224 {
                let u = Double(x) / 223 - 0.5, v = Double(y) / 143 - 0.5
                seed = 1664525 &* seed &+ 1013904223
                let jitter = noise ? (Double(seed) / Double(UInt32.max) - 0.5) * 0.06 : 0
                let pattern = bands * sin(2 * .pi * Double(vertical ? x : y) / 8)
                let level = 0.5 * exp2(-(u * u + v * v)) * (1 + pattern + jitter)
                pixels += [Float(level * (1 + 0.12 * u)), Float(level), Float(0.7 * level), 1]
            }
        }
        return try FlatFieldCalibrator.build(
            linearRGBA: pixels, width: 224, height: 144, sourceFilename: "blank.tif",
            sourcePixelWidth: 224, sourcePixelHeight: 144, targetLongEdge: 32
        )
    }

    @Test func tintFalloffAndFlicker() throws {
        for vertical in [false, true] {
            let h = try #require(FlatFieldHealth(field(bands: 0.01, vertical: vertical)))
            #expect((0.43...0.55).contains(h.cornersEV))
            #expect((0.2...0.32).contains(h.edgesEV))
            #expect((5...7).contains(h.redGreenPercent))
            #expect(h.blueGreenPercent < 0.1)
            let band = try #require(h.bandingPercent)
            #expect((0.95...1.05).contains(band))
        }
        let noisy = try #require(FlatFieldHealth(field(noise: true)))
        let peak = try #require(noisy.bandingPercent)
        #expect(peak < 0.5)
    }

    @Test func oldChecksumsAndCorrectionBytesSurvive() throws {
        let profile = try field()
        var legacy = profile
        legacy.diagnostics.bandingPercent = nil
        let encoded = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("bandingPercent"))
        let restored = try JSONDecoder().decode(FlatFieldProfile.self, from: encoded)
        #expect(restored.isValid)
        #expect(FlatFieldHealth(restored)?.bandingPercent == nil)
        #expect(restored.log2GainData == profile.log2GainData)
        #expect(restored.payloadCRC32 == profile.payloadCRC32)
        let h = try #require(FlatFieldHealth(profile))
        #expect(h.changes(from: h) == [0, 0, 0])
    }
}
