import CJNLWindowsImage
import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsImage
import Testing

@Suite("Linear Windows image codecs")
struct LinearCodecTests {
    @Test(arguments: ExportColorSpace.allCases)
    func roundTrip(_ gamut: ExportColorSpace) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try LinearImage(width: 307, height: 193, pixels: (0..<(307*193)).map { i in
            SIMD4<Float>(0.11 + Float(i % 307) / 900, 0.27, 0.16 + Float(i / 307) / 850, 1)
        })
        let request = RenderRequest(source: input, isConverted: false)
        let metadata = try JSONDecoder().decode(ExportMetadata.self, from: Data(
            #"{"title":"玻璃 & <film>","rating":4,"colorLabel":1,"filmStock":"Gold","rollName":"First"}"#.utf8))
        for (ext, bits) in [("png", 16), ("png", 8), ("tif", 16), ("tif", 8), ("jpg", 8)] {
            let url = folder.appendingPathComponent("底片-\(bits).\(ext)")
            let recipe = ExportRecipe(format: ext == "jpg" ? .jpeg : .tiff,
                                      bitDepth: bits == 16 ? .sixteen : .eight, colorSpace: gamut)
            let written = try ext == "png"
                ? WindowsImageEncoder.png(request, to: url, bitDepth: recipe.bitDepth, colorSpace: gamut, metadata: metadata)
                : WindowsImageEncoder.export(request, to: url, recipe: recipe, metadata: metadata)
            #expect(written)
            let packet = try Data(contentsOf: url)
            #expect(packet.range(of: Data("玻璃 &amp; &lt;film&gt;".utf8)) != nil)
            if ext != "png" {
                var scan = JNLScan()
                defer { jnl_scan_close(&scan) }
                let status = url.path.withCString(encodedAs: UTF16.self) { jnl_scan_open($0, 0, &scan) }
                #expect(status == 0)
                let rating = withUnsafeBytes(of: scan.rating) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                let label = withUnsafeBytes(of: scan.label) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                #expect(rating == "4" && label == "Red", "WIC XMP \(ext) \(rating) \(label)")
            }
            let (decoded, tags) = try WindowsImageDecoder.decode(url: url, maxDimension: nil)
            #expect(tags == (try WindowsImageDecoder.metadata(for: url)))
            #expect(decoded.width == 307 && decoded.height == 193)
            #expect(decoded.infrared == nil)
            // FilmAdjustments applies the default print look even without inversion.
            var reference = request
            reference.target = .export(recipe)
            let raster = try Renderer.render(reference).image
            let rgb = raster.data.withUnsafeBytes { bytes -> SIMD3<Float> in
                func value(_ index: Int) -> Float {
                    let encoded = bits == 16 ? Float(bytes.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)) / 65535
                                             : Float(bytes[index]) / 255
                    return RGBColor.decode(encoded, space: gamut)
                }
                return RGBColor.linearSRGB(SIMD3(value(0), value(1), value(2)), from: gamut)
            }
            let difference = abs(decoded.pixels[0].x - rgb.x)
            #expect(difference < (bits == 16 ? 0.0003 : ext == "jpg" ? 0.02 : 0.005), "\(ext) \(bits) \(gamut)")
            if bits == 16 { #expect(decoded.pixels[0] != decoded.pixels[1]) }
            let (small, native) = try WindowsImageDecoder.decode(url: url, maxDimension: 100)
            #expect(small.width == 100 && small.height == 63)
            #expect(native == tags)
        }
        let url = folder.appendingPathComponent("no-tags.tif")
        var recipe = ExportRecipe.archivalTIFF
        recipe.embedsMetadata = false
        recipe.maxLongEdge = 256
        try WindowsImageEncoder.export(request, to: url, recipe: recipe, metadata: metadata)
        #expect(try WindowsImageDecoder.metadata(for: url).pixelWidth == 256)
        #expect(try Data(contentsOf: url).range(of: Data("xmp:Rating".utf8)) == nil)
    }

    @Test func jpegKeepsCaptureTagsWithoutRotatingTheOutputAgain() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WindowsServices/Fixtures/photo.jpg")
        let (pixels, original) = try WindowsImageDecoder.decode(url: source, maxDimension: nil)
        #expect(original.sourceOrientation == 6)
        let request = RenderRequest(source: pixels, isConverted: false)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: out) }
        var recipe = ExportRecipe.standardJPEG
        recipe.embedsMetadata = false
        try WindowsImageEncoder.export(request, to: out, recipe: recipe, sourceURL: source)
        let result = try WindowsImageDecoder.metadata(for: out)
        #expect(result.sourceOrientation == 1)
        #expect(result.pixelWidth == original.pixelWidth && result.pixelHeight == original.pixelHeight)
        #expect(result.camera == original.camera && result.lens == original.lens)
        #expect(result.lensSerial == original.lensSerial && result.cameraSerial == original.cameraSerial)
        #expect(result.exposureTimeSeconds == original.exposureTimeSeconds && result.capturedAt == original.capturedAt)
        #expect(result.isoSpeed == original.isoSpeed && result.apertureFNumber == original.apertureFNumber)
        #expect(try Data(contentsOf: out).range(of: Data("xmp:Rating".utf8)) == nil)
    }

    @Test func turnedSensorAndLegacyCoordinates() throws {
        // 16-bit RGGB ramp. Non-centered DefaultCropOrigin (4,6) within
        // a 128x96 sensor, turned 90° clockwise in the photo metadata.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WindowsServices/Fixtures/turned.dng")
        let (image, tags) = try WindowsImageDecoder.decode(url: url, maxDimension: nil)
        #expect(tags.sourceOrientation == 6 && tags.pixelWidth == 112 && tags.pixelHeight == 80)
        #expect(image.width == 112 && image.height == 80 && image.infrared == nil)
        #expect(abs(image.pixels[0].y - 6320.0 / 65535) < 0.002)
        let (legacy, _) = try WindowsImageDecoder.decode(url: url, maxDimension: nil, rawSourceOrientation: nil)
        #expect(legacy.pixels.elementsEqual(image.pixels.reversed()))
        let (draft, native) = try WindowsImageDecoder.decode(url: url, maxDimension: 56)
        #expect(native == tags && draft.width == 56 && draft.height == 40)
        var request = RenderRequest(source: draft)
        WindowsImageDecoder.configure(&request, for: url, metadata: tags, rawSourceOrientation: .sensor, preview: true)
        #expect(request.nativePixelWidth == 80 && request.nativePixelHeight == 112 && request.rawOrientationFlag == 6)
        #expect(try request.filmStripCoordinates() == .sensor)
    }

    @Test func invalidRaw() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).CR3")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: CameraDecodeError.self) { try WindowsImageDecoder.decode(url: url, maxDimension: nil) }
    }
}
