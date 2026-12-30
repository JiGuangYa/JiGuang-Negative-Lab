import CoreGraphics
import Foundation
import ImageIO
import JNLCore
import JNLStudio
import Testing
@testable import JNLApp

@Suite(.serialized)
struct AVIFWriterTests {
    private func nclxBox(_ bytes: Data) -> (cp: UInt16, tc: UInt16, mc: UInt16, fullRange: Bool)? {
        let marker = Array("colrnclx".utf8)
        guard bytes.count >= 15 else { return nil }
        for offset in 0...(bytes.count - 15) where Array(bytes[offset..<(offset + 8)]) == marker {
            let cp = UInt16(bytes[offset + 8]) << 8 | UInt16(bytes[offset + 9])
            let tc = UInt16(bytes[offset + 10]) << 8 | UInt16(bytes[offset + 11])
            let mc = UInt16(bytes[offset + 12]) << 8 | UInt16(bytes[offset + 13])
            let fullRange = (bytes[offset + 14] & 0x80) != 0
            return (cp, tc, mc, fullRange)
        }
        return nil
    }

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

    private func makeRamp(_ url: URL, width: Int = 13, height: Int = 5) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height,
                                             bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in 0..<width {
            let t = CGFloat(x) / CGFloat(width - 1)
            context.setFillColor(red: t, green: 0.15 + 0.6 * t, blue: 1 - t, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func makeSaturatedPatches(_ url: URL, patchWidth: Int = 24, height: Int = 24) throws {
        let colors: [(CGFloat, CGFloat, CGFloat)] = [
            (1, 0, 0), (0, 1, 0), (0, 0, 1), (0.78, 0.46, 0.32)
        ]
        let context = try #require(CGContext(data: nil, width: patchWidth * colors.count, height: height,
                                             bitsPerComponent: 8, bytesPerRow: patchWidth * colors.count * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (index, color) in colors.enumerated() {
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.fill(CGRect(x: index * patchWidth, y: 0, width: patchWidth, height: height))
        }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()),
                                   [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func rgbSamples(_ url: URL, patchWidth: Int, count: Int) throws -> [(UInt8, UInt8, UInt8)] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
                                             bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<count).map { index in
            let offset = ((patchWidth / 2) + index * patchWidth) * 4
            return (pixels[offset], pixels[offset + 1], pixels[offset + 2])
        }
    }

    @Test func writesEightAndTenBitProfilesAndHonoursMetadataPrivacy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("scan.jpg")
        let context = try #require(CGContext(data: nil, width: 9, height: 7, bitsPerComponent: 8,
                                             bytesPerRow: 36, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 9, height: 7))
        let writer = try #require(CGImageDestinationCreateWithURL(input as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(writer))
        let asset = FilmAsset(url: input)
        let metadata = try JSONDecoder().decode(ExportMetadata.self, from: Data(
            #"{"title":"AVIF","rating":4,"colorLabel":1}"#.utf8))
        for (depth, privateData) in [(nil, false), (10, true)] {
            var recipe = ExportRecipe(format: .avif, jpegQuality: 0.82, avifBitDepth: depth)
            recipe.embedsMetadata = privateData ? false : true
            let file = root.appendingPathComponent("r-\(depth ?? 8).avif")
            #expect(try await ImagePipeline().export(asset: asset, to: file, recipe: recipe, metadata: metadata))
            let bytes = try Data(contentsOf: file)
            #expect(bytes.starts(with: Data([0x00, 0x00, 0x00])))
            #expect(CGImageSourceCreateWithURL(file as CFURL, nil) != nil)
            if privateData {
                #expect(bytes.range(of: Data("xmpmeta".utf8)) == nil)
            } else {
                #expect(bytes.range(of: Data("xmpmeta".utf8)) != nil)
            }
        }
    }

    @Test func independentlyReadsOddRampAndChecksAVIFProperties() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("ramp.jpg")
        try makeRamp(input)
        for depth in [8, 10] {
            let recipe = ExportRecipe(format: .avif, colorSpace: .displayP3, jpegQuality: 1,
                                      avifBitDepth: depth, embedsMetadata: false)
            let file = root.appendingPathComponent("ramp-\(depth).avif")
            #expect(try await ImagePipeline().export(asset: FilmAsset(url: input), to: file, recipe: recipe))
            let bytes = try Data(contentsOf: file)
            #expect(pixelDepths(bytes) == Array(repeating: UInt8(depth), count: 3))
            #expect(bytes.range(of: ICCProfile.data(for: .displayP3)) != nil)
            let nclx = try #require(nclxBox(bytes))
            #expect(nclx.cp == 2 && nclx.tc == 2 && nclx.mc == 6 && nclx.fullRange)
            #expect(bytes.range(of: Data("xmpmeta".utf8)) == nil)

            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 13)
            #expect(image.height == 5)
            let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
                                                 bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            #expect(Int(pixels[0]) + 24 < Int(pixels[(image.width - 1) * 4]))
            #expect(Int(pixels[2]) > Int(pixels[(image.width - 1) * 4 + 2]) + 24)
        }
    }

    @Test func grayscaleAVIFMatchesTIFFForSaturatedPatches() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("patches.jpg")
        let patchWidth = 24
        try makeSaturatedPatches(input, patchWidth: patchWidth)
        var asset = FilmAsset(url: input)
        asset.adjustments.monochrome = MonochromeSettings()
        let pipeline = ImagePipeline()
        for colorSpace in [ExportColorSpace.displayP3, .adobeRGB1998] {
            for depth in [8, 10] {
                let avif = root.appendingPathComponent("gray-\(colorSpace)-\(depth).avif")
                let tiff = root.appendingPathComponent("gray-\(colorSpace)-\(depth).tif")
                let avifRecipe = ExportRecipe(format: .avif, bitDepth: .eight, colorSpace: colorSpace,
                                              jpegQuality: 1, avifBitDepth: depth, embedsMetadata: false, grayscale: true)
                let tiffRecipe = ExportRecipe(format: .tiff,
                                              bitDepth: depth == 10 ? .sixteen : .eight,
                                              colorSpace: colorSpace, jpegQuality: 1,
                                              embedsMetadata: false, grayscale: true)
                #expect(try await pipeline.export(asset: asset, to: avif, recipe: avifRecipe, metadata: nil))
                #expect(try await pipeline.export(asset: asset, to: tiff, recipe: tiffRecipe, metadata: nil))
                let avifBytes = try Data(contentsOf: avif)
                #expect(pixelDepths(avifBytes) == Array(repeating: UInt8(depth), count: 3))
                #expect(avifBytes.range(of: ICCProfile.data(for: .sRGB)) != nil)
                let nclx = try #require(nclxBox(avifBytes))
                #expect(nclx.cp == 2 && nclx.tc == 2 && nclx.mc == 6 && nclx.fullRange)
                let avifValues = try rgbSamples(avif, patchWidth: patchWidth, count: 4)
                let tiffValues = try rgbSamples(tiff, patchWidth: patchWidth, count: 4)
                let tolerance = depth == 10 ? 4 : 3
                for (index, pair) in zip(avifValues, tiffValues).enumerated() {
                    #expect(abs(Int(pair.0.0) - Int(pair.0.1)) <= 1 && abs(Int(pair.0.1) - Int(pair.0.2)) <= 1,
                            "\(colorSpace) depth \(depth) patch \(index) grayscale AVIF must stay neutral: \(pair.0)")
                    #expect(abs(Int(pair.0.0) - Int(pair.1.0)) <= tolerance,
                            "\(colorSpace) depth \(depth) patch \(index) AVIF/TIFF gray mismatch: \(pair.0) vs \(pair.1)")
                }
            }
        }
    }

    @Test func tallAndSequenceAVIFPreserveDimensionsAndColors() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let width = 16, height = 140
        var rgba = Data(count: width * height * 4)
        rgba.withUnsafeMutableBytes { dst in
            for i in 0..<(width * height) {
                dst[i * 4] = 240; dst[i * 4 + 1] = 20; dst[i * 4 + 2] = 20; dst[i * 4 + 3] = 255
            }
        }
        let pixels = try SequencePixels(width: width, height: height, depth: .eight, data: rgba)
        let pipeline = ImagePipeline()
        for depth in [8, 10] {
            let recipe = ExportRecipe(format: .avif, colorSpace: .sRGB, jpegQuality: 1,
                                      avifBitDepth: depth, embedsMetadata: false)
            let url = root.appendingPathComponent("seq-\(depth).avif")
            try await pipeline.writeSequence(pixels, to: url, recipe: recipe)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == width && image.height == height)
            let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let out = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
            #expect(out[0] > 220 && out[1] < 35 && out[2] < 35)
        }
    }
}
