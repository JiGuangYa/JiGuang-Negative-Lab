import Foundation
import JNLWindowsImage
import Testing

@Suite("JNL Windows Imaging Component adapter")
struct WindowsImageDecoderTests {
    @Test("WIC decodes a 24-bit BMP into exact straight RGBA pixels")
    func decodesBMPIntoExactRGBA() throws {
        let fixture = Data([
            0x42, 0x4D, 0x3E, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x36, 0x00, 0x00, 0x00, 0x28, 0x00,
            0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01, 0x00,
            0x00, 0x00, 0x01, 0x00, 0x18, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x13, 0x0B,
            0x00, 0x00, 0x13, 0x0B, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xFF, 0x00, 0xFF, 0x00, 0x00, 0x00
        ])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jnl-wic-\(UUID().uuidString).bmp")
        // No other reader sees this fresh fixture until the write completes.
        // Avoid a staging rename that can fail with ERROR_SHARING_VIOLATION.
        try fixture.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }

        let image = try WindowsImageDecoder.decode(url: url)
        #expect(image.width == 2)
        #expect(image.height == 1)
        #expect(image.pixels == [
            255, 0, 0, 255,
            0, 255, 0, 255
        ])
    }

    @Test("Decoder reports missing files as a WIC failure")
    func reportsMissingFiles() {
        #expect(throws: WindowsImageDecoderError.self) {
            try WindowsImageDecoder.decode(path: "Z:\\jnl-does-not-exist\\missing.tif")
        }
    }

    @Test("Built-in and optional codec extensions stay distinguishable")
    func separatesBuiltInAndExtensionCodecs() {
        #expect(WindowsImageDecoder.builtInExtensions.contains("tiff"))
        #expect(WindowsImageDecoder.builtInExtensions.contains("jpeg"))
        #expect(WindowsImageDecoder.extensionCodecCandidates.contains("nef"))
        #expect(!WindowsImageDecoder.builtInExtensions.contains("nef"))
    }
}
