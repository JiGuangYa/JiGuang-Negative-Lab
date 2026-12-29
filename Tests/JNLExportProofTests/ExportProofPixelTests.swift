import Foundation
import JNLCore
import JNLRender
import JNLStudioBridge
import Testing
@testable import JNLStudio
#if os(macOS)
import CoreGraphics
import ImageIO
@testable import JNLApp
#elseif os(Windows)
import JNLWindowsCodecs
import JNLWindowsImage
#endif

@Suite(.serialized)
struct ExportProofPixelTests {
    /// Deterministic edges, gradients and grain. No fixtures, external tools
    /// or user library are needed on either host.
    private func scan(_ file: URL) throws {
        let width = 960, height = 640
        var pixels = [SIMD4<Float>]()
        pixels.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                let grain = Float((x * 43 + y * 107 + x * y) % 97) / 1500
                let edge: Float = (x / 9 + y / 13).isMultiple(of: 2) ? 0.23 : 0.07
                pixels.append(SIMD4(edge + grain + Float(x) / 1900, edge + grain, Float(y) / 900 + grain, 1))
            }
        }
        let image = try LinearImage(width: width, height: height, pixels: pixels)
        let request = RenderRequest(source: image, isConverted: false)
        try Data().write(to: file)
        _ = try PortableTIFF().export(request, to: file, recipe: .archivalTIFF, metadata: nil, sourceURL: file)
    }

    /// A separate *full* file decode and colour transform, followed by an
    /// integer row copy. Never call the proof reader to compute expectations.
    private func reload(_ file: URL, crop: ExportProofCrop) throws -> [UInt8] {
        #if os(macOS)
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        try #require(image.width == crop.fullWidth && image.height == crop.fullHeight)
        let pixels = try rgb(image)
        return (crop.top..<(crop.top + crop.height)).flatMap { y in
            let first = (y * image.width + crop.left) * 3
            return pixels[first..<(first + crop.width * 3)]
        }
        #elseif os(Windows)
        let (image, _) = try WindowsImageDecoder.decode(url: file, maxDimension: nil)
        try #require(image.width == crop.fullWidth && image.height == crop.fullHeight)
        var bytes: [UInt8] = []
        for y in crop.top..<(crop.top + crop.height) {
            for x in crop.left..<(crop.left + crop.width) {
                let p = image.pixels[y * image.width + x]
                let color = RGBColor.fromLinearSRGB(SIMD3(p.x, p.y, p.z), to: .displayP3)
                for i in 0..<3 {
                    bytes.append(UInt8(clamping: Int((RGBColor.encode(color[i]) * 255).rounded())))
                }
            }
        }
        return bytes
        #endif
    }

    #if os(macOS)
    private func rgb(_ image: CGImage) throws -> [UInt8] {
        let width = image.width, height = image.height
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<(width * height * 3)).map { pixels[$0 + $0 / 3] }
    }
    #endif

    @Test func sameDetailAsIndependentlyExportedJPEG() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original.tif")
        try scan(original)
        var asset = FilmAsset(url: original)
        asset.isSlide = true
        asset.adjustments.rotationQuarterTurns = 1
        asset.adjustments.crop = FrameCrop(rect: NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        #if os(macOS)
        let engine = CoreImageStudioEngine()
        #elseif os(Windows)
        let engine = PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: "proof"))
        #endif
        let tags = ExportMetadata(title: "Detail", rating: 3, colorLabel: 1)
        var details = [[UInt8]](), sizes = [Int]()
        for (index, settings) in [
            ExportRecipe(colorSpace: .displayP3, jpegQuality: 0.33, maxLongEdge: 600),
            ExportRecipe(colorSpace: .displayP3, jpegQuality: 0.94, maxLongEdge: 600),
            ExportRecipe(colorSpace: .displayP3, jpegQuality: 0.94, maxLongEdge: 600,
                         sharpening: ExportSharpening(target: .matte, strength: .high)),
            ExportRecipe(colorSpace: .adobeRGB1998, jpegQuality: 0.77, maxLongEdge: 384, frame: ExportFrame()),
            ExportRecipe(jpegQuality: 0.83),
            ExportRecipe(jpegQuality: 0.9, grayscale: true,
                         printSize: .init(longSide: 3, shortSide: 2, unit: .inches, pixelsPerInch: 200)),
        ].enumerated() {
            if settings.grayscale == true {
                asset.adjustments.monochrome = MonochromeSettings()
                asset.adjustments.preserveSprockets = false
            }
            let file = root.appendingPathComponent("output\(index).jpg")
            let input = ExportProofInput(asset: asset, recipe: settings, metadata: tags)
            let sample = try await ExportProofSample.encode(input, engine: engine, expected: PreviewSourceIdentity(asset), temporary: root)
            let (info, tile) = try await sample.detail(engine, x: 0.73, y: 0.17)
            try Data().write(to: file)
            let written = try await engine.export(asset: asset, colorLook: nil, flatFieldProfile: nil,
                                                 rollDensityReference: nil, to: file, recipe: settings, metadata: tags)
            #expect(written)
            let contents = try Data(contentsOf: file)
            #expect(info.bytes == contents.count)
            #expect(info.crop.fullHeight == (settings.maxLongEdge ?? settings.printSize?.longEdge ?? 768))
            #expect(info.grayscale == (settings.grayscale == true))
            #expect(info.colorSpace == settings.colorSpace)
            if settings.grayscale == true {
                #if os(macOS)
                let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
                let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
                #expect((props[kCGImagePropertyDPIWidth] as? NSNumber)?.intValue == 200)
                #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.colorSpace?.model == .monochrome)
                #elseif os(Windows)
                #expect(contents.range(of: ICCProfile.gray) != nil)
                #endif
            }
            #expect(tile.width == min(320, info.crop.fullWidth) && tile.height == 192)
            let expected = try reload(file, crop: info.crop)
            #if os(macOS)
            let actual = try rgb(tile.cgImage)
            #elseif os(Windows)
            let buffer = try #require(tile.storage as? RenderedPixels)
            let actual = (0..<(buffer.width * buffer.height * 3)).map { buffer.data[$0 + $0 / 3] }
            #endif
            try #require(actual.count == expected.count)
            let delta = zip(actual, expected).map { abs(Int($0) - Int($1)) }
            let mean = Double(delta.reduce(0, +)) / Double(delta.count)
            let peak = delta.max() ?? -1
            print("Proof \(index) \(info.crop.fullWidth)x\(info.crop.fullHeight) \(info.bytes) bytes mean \(mean) peak \(peak)")
            #expect(mean <= 0.01 && peak <= 1)
            details.append(actual)
            sizes.append(info.bytes)
        }
        #expect(sizes[0] < sizes[1])
        for i in 1...2 {
            let changed = zip(details[i - 1], details[i]).count { $0 != $1 }
            print("Changed channels \(i): \(changed)")
            #expect(changed > details[i].count / 20)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == details.count + 1)
    }
}
