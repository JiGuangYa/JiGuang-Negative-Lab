#if os(macOS)
import CoreGraphics
import Foundation
import JNLCore
import JNLStudio
import Testing
@testable import JNLApp

@Suite("macOS soft proof pixels")
struct MacSoftProofPixelTests {
    private func genericCMYKProfile() throws -> Data {
        let candidates = [
            URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc"),
            URL(fileURLWithPath: "/Library/ColorSync/Profiles/Generic CMYK Profile.icc")
        ]
        let url = try #require(candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }))
        return try SoftProofProfile.read(url)
    }

    private func makeImage(width: Int, height: Int, space: CGColorSpace, rgba: [UInt8]) throws -> StudioImage {
        let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
        let cg = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        return StudioImage(cg)
    }

    private func readPixels(_ image: StudioImage, space: CGColorSpace) throws -> [UInt8] {
        let cg = image.cgImage
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = try #require(CGContext(
            data: &bytes, width: cg.width, height: cg.height, bitsPerComponent: 8,
            bytesPerRow: cg.width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return bytes
    }

    @Test func gamutWarningComesStrictlyFromProfileWithoutEndpointFallback() throws {
        let profile = try genericCMYKProfile()
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let engine = CoreImageStudioEngine()

        // Pure in-gamut neutrals including near-black (2,2,2), black (0,0,0), mid-gray, and white (255,255,255).
        let inGamutRGBA: [UInt8] = [
            0, 0, 0, 255,
            2, 2, 2, 255,
            128, 128, 128, 255,
            255, 255, 255, 255
        ]
        let inGamutImage = try makeImage(width: 4, height: 1, space: p3, rgba: inGamutRGBA)
        let plain = try engine.softProof(inGamutImage, profile: profile, intent: .relativeColorimetric, gamutWarning: false)
        let warned = try engine.softProof(inGamutImage, profile: profile, intent: .relativeColorimetric, gamutWarning: true)
        #expect(try readPixels(plain, space: p3) == readPixels(warned, space: p3),
                "in-gamut darks and whites must never be flagged by an invented endpoint fallback")

        // Mix in-gamut neutrals with out-of-gamut P3 saturated primaries on an odd multi-row raster.
        let width = 17, height = 13
        var mixed = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                if x == 0 {
                    mixed[i] = 0; mixed[i + 1] = 255; mixed[i + 2] = 0; mixed[i + 3] = 255
                } else {
                    mixed[i] = 128; mixed[i + 1] = 128; mixed[i + 2] = 128; mixed[i + 3] = 255
                }
            }
        }
        let mixedImage = try makeImage(width: width, height: height, space: p3, rgba: mixed)
        let mixedPlain = try readPixels(
            try engine.softProof(mixedImage, profile: profile, intent: .relativeColorimetric, gamutWarning: false), space: p3)
        let mixedWarned = try readPixels(
            try engine.softProof(mixedImage, profile: profile, intent: .relativeColorimetric, gamutWarning: true), space: p3)
        for y in 0..<height {
            let oog = (y * width) * 4
            #expect(mixedWarned[oog] == 255 && mixedWarned[oog + 1] <= 64 && mixedWarned[oog + 2] <= 64,
                    "saturated Display P3 green must be flagged out-of-gamut by Generic CMYK profile")
            let neutral = (y * width + 1) * 4
            #expect(Array(mixedWarned[neutral..<(neutral + 3)]) == Array(mixedPlain[neutral..<(neutral + 3)]),
                    "in-gamut neutral gray must remain unchanged when gamut warning is enabled")
        }
    }

    @Test func softProofHonoursICCBackedSourceColorSpace() throws {
        let profile = try genericCMYKProfile()
        let p3ICC = try #require(CGColorSpace(iccData: ICCProfile.data(for: .displayP3) as CFData))
        let srgbICC = try #require(CGColorSpace(iccData: ICCProfile.data(for: .sRGB) as CFData))
        let pixels: [UInt8] = [255, 64, 0, 255, 0, 255, 64, 255]
        let engine = CoreImageStudioEngine()
        let p3Out = try readPixels(
            try engine.softProof(try makeImage(width: 2, height: 1, space: p3ICC, rgba: pixels),
                                 profile: profile, intent: .relativeColorimetric, gamutWarning: false),
            space: p3ICC)
        let srgbOut = try readPixels(
            try engine.softProof(try makeImage(width: 2, height: 1, space: srgbICC, rgba: pixels),
                                 profile: profile, intent: .relativeColorimetric, gamutWarning: false),
            space: srgbICC)
        #expect(p3Out != srgbOut, "ICC-backed Display P3 source must not silently fall back to sRGB")
    }
}
#endif
