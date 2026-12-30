import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsImage
import Testing

@Suite("AVIF Windows multi-tile")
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
            let reference = root.appendingPathComponent("tall-\(depth).tif")
            let tiff = ExportRecipe(format: .tiff, bitDepth: depth == 10 ? .sixteen : .eight, colorSpace: .displayP3,
                                    embedsMetadata: false)
            try #require(try WindowsImageEncoder.export(request, to: reference, recipe: tiff, metadata: nil))
            let expected = try WindowsImageDecoder.decode(url: reference)
            // Hosts without the AV1 extension cannot read the file back.
            if let decoded = try? WindowsImageDecoder.decode(url: url) {
                #expect(decoded.width == width && decoded.height == height)
                let worst = zip(decoded.pixels, expected.pixels).map { abs(Int($0) - Int($1)) }.max() ?? 255
                #expect(worst <= 12, "depth \(depth) differs from the TIFF by \(worst)")
                print("AVIF depth \(depth) against TIFF: worst channel difference \(worst) of 255")
            } else {
                print("AVIF depth \(depth): no AV1 decoder on this host, pixels not compared")
            }
        }
    }

    @Test func sequencesRefuseAVIFAndLeaveNoFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".avif")
        let pixels = try SequencePixels(width: 16, height: 80, depth: .eight, data: Data(count: 16 * 80 * 4))
        #expect(throws: (any Error).self) {
            try WindowsImageEncoder.writeSequence(pixels, to: url, recipe: ExportRecipe(format: .avif))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
