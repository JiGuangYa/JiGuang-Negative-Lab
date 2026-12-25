import CoreGraphics
import Foundation
import ImageIO
import JNLCore
import JNLRender
import JNLStudioBridge
import Testing
import UniformTypeIdentifiers
@testable import JNLApp
@testable import JNLStudio
@testable import WindowsImageTags

@Suite(.serialized)
struct ExportWriterTests {
    private let scan = "2026:11:08 09:08:07"
    private func fixture(_ url: URL, withScanDate: Bool = true) throws {
        let context = try #require(CGContext(data: nil, width: 80, height: 64, bitsPerComponent: 8, bytesPerRow: 320,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 64))
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL,
            UTType.jpeg.identifier as CFString, 1, nil))
        let exif = [kCGImagePropertyExifDateTimeOriginal: scan, kCGImagePropertyExifDateTimeDigitized: scan]
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), withScanDate ? [kCGImagePropertyExifDictionary: exif] as CFDictionary : nil)
        try #require(CGImageDestinationFinalize(writer))
    }

    private func check(_ url: URL) throws {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2004:05:01 12:00:02", "\(url.lastPathComponent)")
        #expect(exif[kCGImagePropertyExifDateTimeDigitized] as? String == scan, "\(url.lastPathComponent)")
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
    }

    @Test(arguments: ExportFileFormat.allCases)
    func datesReadBack(_ format: ExportFileFormat) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("scan.jpg")
        try fixture(input)
        var record = FrameRecord()
        record.exposedAt = "2004-05-01"
        var tags = ExportMetadata(title: "Test", rating: 2, colorLabel: 1, record: record, exposureIndex: 2)
        let recipe = ExportRecipe(format: format)
        let mac = root.appendingPathComponent("native." + recipe.fileExtension)
        let written = try await ImagePipeline().export(asset: FilmAsset(url: input), to: mac, recipe: recipe, metadata: tags)
        #expect(written)
        try check(mac)

        let windows = root.appendingPathComponent("windows." + recipe.fileExtension)
        let camera = CameraEXIF(scanTime: scan)
        tags.digitizedAt = camera.scanTime
        let jpeg = format == .jpeg
        if !jpeg {
            let portable = root.appendingPathComponent("portable.tif")
            try Data().write(to: portable)
            let scan = try LinearImage(width: 80, height: 64, pixels: Array(repeating: SIMD4<Float>(0.2, 0.2, 0.2, 1), count: 80 * 64))
            var request = RenderRequest(source: scan, isConverted: false)
            request.target = .export(recipe)
            let success = try PortableTIFF().export(request, to: portable, recipe: recipe, metadata: tags, sourceURL: input)
            #expect(success)
            try check(portable)

            // WIC produces little-endian TIFFs without camera tags. ImageIO
            // emits big-endian TIFFs, so prepare a bare raster with our writer.
            try Data().write(to: windows)
            _ = try PortableTIFF().export(request, to: windows, recipe: recipe, metadata: nil, sourceURL: input)
        } else {
            try fixture(windows, withScanDate: false)
        }
        let exif = jpeg ? camera.segment(width: 80, height: 64, colorSpace: .sRGB, catalog: tags, version: nil) : Data()
        let saved = try XMP.embed(XMP.packet(tags, version: nil), at: windows, kind: jpeg ? 0 : 1, exif: exif, dates: tags)
        #expect(saved)
        try check(windows)
        #expect(try Data(contentsOf: windows).range(of: Data("2004-05-01T12:00:02".utf8)) != nil)

        var privateRecipe = recipe
        privateRecipe.embedsMetadata = false
        tags.creator = "Author"
        let signature = try #require(privateRecipe.embedded(tags))
        #expect(signature.dateDirectory(at: 0) == nil)
        #expect(!signature.xmpPacket(version: nil).contains("2004"))
        let signed = root.appendingPathComponent("signed." + recipe.fileExtension)
        _ = try await ImagePipeline().export(asset: FilmAsset(url: input), to: signed, recipe: privateRecipe, metadata: tags)
        let bytes = try Data(contentsOf: signed)
        #expect(bytes.range(of: Data("2004:05:01".utf8)) == nil)
        #expect(bytes.range(of: Data("2004-05-01".utf8)) == nil)
    }
}
