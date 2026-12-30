#if os(Windows)
import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsCodecs
import Testing

@Suite("Windows soft proof pixels")
struct SoftProofPixelTests {
    @Test func saturatedDisplayP3PreviewUsesItsSourceProfile() throws {
        let pixels = Data([
            255, 64, 0, 255,
            0, 255, 64, 255,
            64, 0, 255, 255,
            220, 110, 70, 255
        ])
        let p3 = RenderedPixels(width: 4, height: 1, colorSpace: .displayP3, bitDepth: .eight, data: pixels)
        let srgb = RenderedPixels(width: 4, height: 1, colorSpace: .sRGB, bitDepth: .eight, data: pixels)
        let proof = ICCProfile.data(for: .sRGB)
        let adapter = LittleCMSSoftProofAdapter()
        let p3Result = try adapter.render(StudioImage(width: 4, height: 1, storage: p3), profile: proof,
                                          intent: .relativeColorimetric, gamutWarning: false)
        let srgbResult = try adapter.render(StudioImage(width: 4, height: 1, storage: srgb), profile: proof,
                                            intent: .relativeColorimetric, gamutWarning: false)
        let p3Bytes = try #require((p3Result.storage as? RenderedPixels)?.data)
        let srgbBytes = try #require((srgbResult.storage as? RenderedPixels)?.data)
        #expect(p3Bytes != srgbBytes,
                "a saturated Display P3 preview must use Display P3 primaries in the proof transform")
    }
}
#endif
