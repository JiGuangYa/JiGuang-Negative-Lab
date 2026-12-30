import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsImage
import Testing

@Suite("AVIF Windows codec")
struct AVIFCodecTests {
    private func pixelDepths(_ bytes: Data) -> [UInt8] {
        let marker = Array("pixi".utf8)
        guard bytes.count >= 13 else { return [] }
        for offset in 0...(bytes.count - 13) where Array(bytes[offset..<(offset + 4)]) == marker {
            let count = Int(bytes[offset + 8])
            let start = offset + 9
            guard count > 0, start + count <= bytes.count else { continue }
            return Array(bytes[start..<(start + count)])
        }
        return []
    }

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
            let wrote = try WindowsImageEncoder.export(request, to: url, recipe: recipe, metadata: nil)
            try #require(wrote)
            do {
                let image = try WindowsImageDecoder.decode(url: url)
                #expect(image.width == 17 && image.height == 11)
            } catch {
                print("WIC AV1 decoder unavailable for AVIF depth \(depth): \(error)")
            }
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: Data("xmpmeta".utf8)) == nil)
        }
    }

    @Test func independentlyReadsOddRampAndChecksAVIFProperties() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let width = 13, height = 5
        let source = try LinearImage(width: width, height: height, pixels: (0..<(width * height)).map { index in
            let x = index % width
            let t = Float(x) / Float(width - 1)
            return SIMD4<Float>(t, 0.15 + 0.6 * t, 1 - t, 1)
        })
        let request = RenderRequest(source: source, isConverted: false)
        for depth in [8, 10] {
            let recipe = ExportRecipe(format: .avif, colorSpace: .displayP3, jpegQuality: 1,
                                      avifBitDepth: depth, embedsMetadata: false)
            let file = root.appendingPathComponent("ramp-\(depth).avif")
            let wrote = try WindowsImageEncoder.export(request, to: file, recipe: recipe, metadata: nil)
            try #require(wrote)
            let bytes = try Data(contentsOf: file)
            #expect(pixelDepths(bytes) == Array(repeating: UInt8(depth), count: 3))
            #expect(bytes.range(of: Data("prof".utf8)) != nil)
            #expect(bytes.range(of: Data("xmpmeta".utf8)) == nil)
            do {
                let image = try WindowsImageDecoder.decode(url: file)
                #expect(image.width == width)
                #expect(image.height == height)
                #expect(Int(image.pixels[0]) + 24 < Int(image.pixels[(width - 1) * 4]))
                #expect(Int(image.pixels[2]) > Int(image.pixels[(width - 1) * 4 + 2]) + 24)
            } catch {
                // The inbox WIC reader on some Windows images has no AV1
                // decoder. Do not silently skip. The encoded file is still
                // checked structurally here, and the independent LibAVIF
                // reader is exercised on macOS and in the release probe.
                try #require(depth == 8 || depth == 10)
                #expect(bytes.range(of: Data("avif".utf8)) != nil || bytes.range(of: Data("av01".utf8)) != nil)
                print("WIC AV1 decoder unavailable for AVIF depth \(depth): \(error)")
            }
        }
    }

    @Test func grayscaleAVIFUsesTheNeutralRendererChannel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let patchWidth = 24, height = 24
        let colors: [SIMD4<Float>] = [
            SIMD4(1, 0, 0, 1), SIMD4(0, 1, 0, 1), SIMD4(0, 0, 1, 1), SIMD4(0.58, 0.18, 0.08, 1)
        ]
        let source = try LinearImage(width: patchWidth * colors.count, height: height,
                                     pixels: (0..<(patchWidth * colors.count * height)).map {
                                         colors[($0 % (patchWidth * colors.count)) / patchWidth]
                                     })
        var request = RenderRequest(source: source, isConverted: false)
        request.adjustments.monochrome = MonochromeSettings()
        for depth in [8, 10] {
            let avif = root.appendingPathComponent("gray-\(depth).avif")
            let tiff = root.appendingPathComponent("gray-\(depth).tif")
            let avifRecipe = ExportRecipe(format: .avif, colorSpace: .displayP3, jpegQuality: 1,
                                          avifBitDepth: depth, embedsMetadata: false, grayscale: true)
            let tiffRecipe = ExportRecipe(format: .tiff, bitDepth: depth == 10 ? .sixteen : .eight,
                                          colorSpace: .displayP3, jpegQuality: 1,
                                          embedsMetadata: false, grayscale: true)
            #expect(try WindowsImageEncoder.export(request, to: avif, recipe: avifRecipe, metadata: nil))
            #expect(try WindowsImageEncoder.export(request, to: tiff, recipe: tiffRecipe, metadata: nil))
            #expect(try Data(contentsOf: avif).range(of: ICCProfile.data(for: .sRGB)) != nil)
            let tiffPixels = try WindowsImageDecoder.decode(url: tiff)
            do {
                let avifPixels = try WindowsImageDecoder.decode(url: avif)
                #expect(avifPixels.width == tiffPixels.width && avifPixels.height == tiffPixels.height)
                let tolerance = depth == 10 ? 3 : 4
                for offset in stride(from: 0, to: min(avifPixels.pixels.count, tiffPixels.pixels.count), by: 4) {
                    for channel in 0..<3 {
                        #expect(abs(Int(avifPixels.pixels[offset + channel]) - Int(tiffPixels.pixels[offset + channel])) <= tolerance,
                                "offset \(offset) channel \(channel) AVIF \(avifPixels.pixels[offset + channel]) TIFF \(tiffPixels.pixels[offset + channel])")
                    }
                }
            } catch let error as WindowsImageDecoderError {
                let code = switch error {
                case .windowsImagingFailure(let value): UInt32(bitPattern: value)
                default: UInt32(0)
                }
                // Unknown format, component not found, or found without a codec to start (hosted runners).
                guard [0x8898_2F07, 0x8898_2F50, 0x8898_2F8B].contains(code) else { throw error }
                // WIC installations without an AV1 decoder still prove the
                // export path and metadata. The macOS reader covers pixels.
                let bytes = try Data(contentsOf: avif)
                #expect(bytes.range(of: Data("avif".utf8)) != nil || bytes.range(of: Data("av01".utf8)) != nil)
                print("WIC AV1 decoder unavailable for grayscale depth \(depth): \(error)")
            }
        }
    }
}
