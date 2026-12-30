import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsImage
import Testing

@Suite("AVIF Windows codec")
struct AVIFCodecTests {
    @Test func exportsBothDepthsAndWICReadsTheResult() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try LinearImage(width: 17, height: 11, pixels: (0..<187).map { i in
            SIMD4<Float>(Float(i % 17) / 16, Float(i / 11) / 10, 0.25, 1)
        })
        let request = RenderRequest(source: source, isConverted: false)
        for depth in [8, 10] {
            let recipe = ExportRecipe(format: .avif, jpegQuality: 0.85, avifBitDepth: depth == 10 ? 10 : nil)
            let url = root.appendingPathComponent("r-\(depth).avif")
            #expect(try WindowsImageEncoder.export(request, to: url, recipe: recipe, metadata: nil))
            let image = try WindowsImageDecoder.decode(url: url)
            #expect(image.width == 17 && image.height == 11)
            #expect(Data(contentsOf: url).range(of: Data("xmpmeta".utf8)) == nil)
        }
    }
}
