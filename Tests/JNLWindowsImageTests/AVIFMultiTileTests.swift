import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsImage
import Testing

@Suite("AVIF Windows multi-tile and sequence")
struct AVIFMultiTileTests {
    @Test func exportsTallImageSpanningMultipleStreamTiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Height 140 spans three 64-row streamExport bands (64 + 64 + 12).
        let width = 16, height = 140
        let source = try LinearImage(width: width, height: height, pixels: (0..<(width * height)).map { index in
            let y = Float(index / width) / Float(height - 1)
            return SIMD4<Float>(y, 0.25, 1 - y, 1)
        })
        let request = RenderRequest(source: source, isConverted: false)
        for depth in [8, 10] {
            let recipe = ExportRecipe(format: .avif, colorSpace: .displayP3, jpegQuality: 0.95,
                                      avifBitDepth: depth, embedsMetadata: false)
            let url = root.appendingPathComponent("tall-\(depth).avif")
            let wrote = try WindowsImageEncoder.export(request, to: url, recipe: recipe, metadata: nil)
            try #require(wrote)
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: ICCProfile.data(for: .displayP3)) != nil)
            if let decoded = try? WindowsImageDecoder.decode(url: url) {
                #expect(decoded.width == width && decoded.height == height)
            }
        }
    }

    @Test func sequenceAVIFWritesEncodedPixelsWithoutInverting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let width = 16, height = 80
        var rgba = Data(count: width * height * 4)
        rgba.withUnsafeMutableBytes { dst in
            for i in 0..<(width * height) {
                dst[i * 4] = 240; dst[i * 4 + 1] = 20; dst[i * 4 + 2] = 20; dst[i * 4 + 3] = 255
            }
        }
        let pixels = try SequencePixels(width: width, height: height, depth: .eight, data: rgba)
        for depth in [8, 10] {
            let recipe = ExportRecipe(format: .avif, colorSpace: .sRGB, jpegQuality: 1,
                                      avifBitDepth: depth, embedsMetadata: false)
            let url = root.appendingPathComponent("seq-\(depth).avif")
            try WindowsImageEncoder.writeSequence(pixels, to: url, recipe: recipe)
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: ICCProfile.data(for: .sRGB)) != nil)
            if let decoded = try? WindowsImageDecoder.decode(url: url) {
                #expect(decoded.width == width && decoded.height == height)
                // Must stay bright red (not inverted to cyan/dark).
                let first = decoded.pixels[0]
                #expect(first.x > 0.7 && first.y < 0.25 && first.z < 0.25)
            }
        }
    }
}
