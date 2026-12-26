import CJNLWindowsImage
import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsImage
import Testing

@Suite("Linear Windows image codecs")
struct LinearCodecTests {
    @Test(arguments: [ExportRecipe.standardJPEG, .archivalTIFF,
                      ExportRecipe(format: .jpeg, grayscale: true),
                      ExportRecipe(format: .tiff, bitDepth: .eight, grayscale: true),
                      ExportRecipe(format: .tiff, bitDepth: .sixteen, grayscale: true)])
    func filmDatesAndGrayProfilesSurviveWIC(_ recipe: ExportRecipe) throws {
        let format = recipe.format
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + format.fileExtension)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try LinearImage(width: 80, height: 64, pixels: Array(repeating: SIMD4(0.2, 0.2, 0.2, 1), count: 80 * 64))
        var request = RenderRequest(source: image, isConverted: false)
        if recipe.grayscale == true { request.adjustments.monochrome = MonochromeSettings() }
        let tags = try JSONDecoder().decode(ExportMetadata.self, from: Data(
            #"{"title":"Film","rating":2,"colorLabel":0,"record":{"exposedAt":"1999-01-02"},"exposureIndex":4,"digitizedAt":"2025:09:08 08:07:06"}"#.utf8))
        let written = try WindowsImageEncoder.export(request, to: url, recipe: recipe, metadata: tags)
        try #require(written)
        let bytes = try Data(contentsOf: url)
        let start = format == .jpeg ? try #require(bytes.range(of: Data("Exif\0\0".utf8))?.upperBound) : 0
        func integer(_ offset: Int, _ length: Int) -> Int {
            (0..<length).reduce(0) { $0 | (Int(bytes[start + offset + $1]) << (8 * $1)) }
        }
        func pointer(_ tag: Int, in directory: Int) throws -> Int {
            let entries = stride(from: directory + 2, to: directory + 2 + 12 * integer(directory, 2), by: 12)
            let offset = try #require(entries.first { integer($0, 2) == tag })
            return integer(offset + 8, 4)
        }
        if recipe.grayscale == true {
            #expect(bytes.range(of: ICCProfile.gray) != nil)
            if format == .jpeg {
                // Start-of-frame header includes the sample precision and channel count.
                let frame = try #require(bytes.range(of: Data([0xff, 0xc0, 0, 11]))?.upperBound)
                #expect(bytes[frame] == 8 && bytes[frame + 5] == 1)
            } else {
                let directory = integer(4, 4)
                #expect(try pointer(258, in: directory) == recipe.bitDepth.rawValue)
                #expect(try pointer(262, in: directory) == 1)
                // SamplesPerPixel defaults to one if the encoder omits it.
                let entries = stride(from: directory + 2, to: directory + 2 + 12 * integer(directory, 2), by: 12)
                if let sample = entries.first(where: { integer($0, 2) == 277 }) {
                    #expect(integer(sample + 8, 2) == 1)
                }
            }
        }
        let exif = try pointer(34665, in: integer(4, 4))
        for (tag, value) in [(36867, "1999:01:02 12:00:04"), (36868, "2025:09:08 08:07:06")] {
            let offset = start + (try pointer(tag, in: exif))
            #expect(String(decoding: bytes[offset..<(offset + 19)], as: UTF8.self) == value)
        }
    }

    @Test(arguments: ExportColorSpace.allCases)
    func roundTrip(_ gamut: ExportColorSpace) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try LinearImage(width: 307, height: 193, pixels: (0..<(307*193)).map { i in
            SIMD4<Float>(0.11 + Float(i % 307) / 900, 0.27, 0.16 + Float(i / 307) / 850, 1)
        })
        let request = RenderRequest(source: input, isConverted: false)
        var metadata = try JSONDecoder().decode(ExportMetadata.self, from: Data(
            #"{"title":"玻璃 & <film>","rating":4,"colorLabel":1,"filmStock":"Gold","rollName":"First"}"#.utf8))
        metadata.filmCamera = "Leica & Co"
        metadata.filmLens = "35 <mm>"
        metadata.ratedISO = 400
        metadata.rollNotes = "A \"test\"\nB & C"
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
            #expect(packet.range(of: Data("Gold · Leica &amp; Co · 35 &lt;mm&gt; · ISO 400 · First · A &quot;test&quot;\nB &amp; C".utf8)) != nil)
            #expect(packet.range(of: Data("<rdf:li>Leica &amp; Co</rdf:li><rdf:li>35 &lt;mm&gt;</rdf:li><rdf:li>ISO 400</rdf:li>".utf8)) != nil)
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

extension LinearCodecTests {
    /// Originals that JNL joined are linear with wide primaries. WIC has to
    /// see the light the shots had, down to the dense parts of a negative.
    @Test func aJoinedOriginalKeepsItsLight() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("拼接-\(UUID().uuidString).tif")
        defer { try? FileManager.default.removeItem(at: url) }
        let width = 96, height = 150
        let lights: [Double] = [0.75, 0.4, 0.12, 0.03, 0.008, 0.6]
        let tints: [SIMD3<Double>] = [SIMD3(1, 1, 1), SIMD3(1, 0.6, 0.35), SIMD3(0.5, 0.8, 1), SIMD3(0.7, 1, 0.6)]
        func wide(_ x: Int, _ y: Int) -> SIMD3<Double> { tints[y / 38] * lights[x / 16] }
        let file = try LinearTIFF(width: width, height: height, file: url, info: .init(model: "Camera", date: "2026:12:26 10:11:12"))
        for y in 0..<height {
            var row: [UInt16] = []
            for x in 0..<width {
                let color = wide(x, y)
                for c in 0..<3 { row.append(UInt16((color[c] * 65535).rounded())) }
            }
            try file.append(row)
        }
        try file.finish()
        let (image, tags) = try WindowsImageDecoder.decode(url: url, maxDimension: nil)
        #expect(image.width == width && image.height == height && tags.pixelWidth == width)
        // From the primaries of the profile to XYZ (D50), then to linear sRGB.
        let toXYZ = [SIMD3(0.673492, 0.279033, -0.001939), SIMD3(0.165665, 0.675354, 0.029984), SIMD3(0.125046, 0.045613, 0.796857)]
        let toRGB = [SIMD3(3.1338561, -0.9787684, 0.0719453), SIMD3(-1.6168667, 1.9161415, -0.2289914), SIMD3(-0.4906146, 0.0334540, 1.4052427)]
        for y in stride(from: 10, to: height, by: 38) {
            for x in stride(from: 8, to: width, by: 16) {
                let color = wide(x, y)
                let first = toXYZ[0] * color.x, second = toXYZ[1] * color.y, third = toXYZ[2] * color.z
                let xyz = first + second + third
                let red = toRGB[0] * xyz.x, green = toRGB[1] * xyz.y, blue = toRGB[2] * xyz.z
                let want = red + green + blue, got = image.pixels[y * width + x]
                for c in 0..<3 {
                    let error = abs(Double(got[c]) - want[c])
                    #expect(error < max(0.0004, want[c] * 0.01), "\(x) \(y) \(c): \(got[c]) \(want[c])")
                }
            }
        }
    }

    @Test func untaggedCurveMatchesDirectColorManagement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // The same row on both sides of the 65536-pixel table threshold.
        // Draw independent R/G/B ramps to expose channel mixing or BGR swaps.
        func decode(height: Int) throws -> LinearImage {
            let url = root.appendingPathComponent("扫描🎞-\(height).bmp")
            var bmp = Data(repeating: 0, count: 54)
            func put(_ offset: Int, _ value: Int) {
                for i in 0..<4 { bmp[offset+i] = UInt8(truncatingIfNeeded: value >> (8*i)) }
            }
            put(0, 0x4d42)
            put(2, 54 + height * 768)
            put(10, 54)
            put(14, 40)
            put(18, 256)
            put(22, height)
            put(26, 1 + (24 << 16))
            var row = Data()
            for x in 0...255 { row.append(contentsOf: [UInt8(x), UInt8(255-x), UInt8((x*71) % 256)]) }
            for _ in 0..<height { bmp.append(row) }
            try bmp.write(to: url)
            return try WindowsImageDecoder.decode(url: url, maxDimension: nil).0
        }
        let direct = try decode(height: 1)
        let table = try decode(height: 257)
        for i in 0..<256 {
            let delta = direct.pixels[i] - table.pixels[i]
            #expect(max(abs(delta.min()), abs(delta.max())) < 0.000001)
        }
    }
}

extension LinearCodecTests {
    @Test(arguments: ExportColorSpace.allCases)
    func rotatedResizedJPEGDescribesOutput(_ gamut: ExportColorSpace) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WindowsServices/Fixtures/photo.jpg")
        // Supply a source containing conflicting dimension and colour tags.
        let source = folder.appendingPathComponent("source.jpg")
        let image = try LinearImage(width: 640, height: 400, pixels: Array(repeating: SIMD4(0.2, 0.3, 0.4, 1), count: 640 * 400))
        var request = RenderRequest(source: image, isConverted: false)
        try WindowsImageEncoder.export(request, to: source, recipe: .standardJPEG, sourceURL: fixture)
        request.adjustments.rotationQuarterTurns = 1
        let out = folder.appendingPathComponent("output.jpg")
        var recipe = ExportRecipe.standardJPEG
        recipe.maxLongEdge = 320
        recipe.colorSpace = gamut
        try WindowsImageEncoder.export(request, to: out, recipe: recipe, sourceURL: source)
        let (raster, _) = try WindowsImageDecoder.decode(url: out, maxDimension: nil)
        #expect(raster.width == 200 && raster.height == 320)
        let bytes = try Data(contentsOf: out)
        #expect(bytes.range(of: ICCProfile.data(for: gamut)) != nil)
        // Read the TIFF directories in the finished JPEG independently of
        // WIC, which can report the SOF dimensions even when EXIF is wrong.
        let start = try #require(bytes.range(of: Data("Exif\0\0".utf8))?.upperBound)
        func integer(_ offset: Int, _ length: Int) -> Int {
            (0..<length).reduce(0) { $0 | (Int(bytes[start + offset + $1]) << (8 * $1)) }
        }
        func field(_ tag: Int, in directory: Int) throws -> Int {
            let entries = stride(from: directory + 2, to: directory + 2 + 12 * integer(directory, 2), by: 12)
            let offset = try #require(entries.first { integer($0, 2) == tag })
            return integer(offset + 8, integer(offset + 2, 2) == 3 ? 2 : 4)
        }
        let ifd = integer(4, 4)
        #expect(try field(274, in: ifd) == 1)
        let exif = try field(34665, in: ifd)
        #expect(try field(40962, in: exif) == raster.width)
        #expect(try field(40963, in: exif) == raster.height)
        #expect(try field(40961, in: exif) == (gamut == .sRGB ? 1 : 65535))
    }

    /// The size in the settings is the size other programs show.
    @Test(arguments: [ExportFileFormat.jpeg, .tiff])
    func aPrintSizeIsWrittenIntoTheFile(_ format: ExportFileFormat) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WindowsServices/Fixtures/photo.jpg")
        let image = try LinearImage(width: 640, height: 400, pixels: Array(repeating: SIMD4(0.2, 0.3, 0.4, 1), count: 640 * 400))
        let request = RenderRequest(source: image, isConverted: false)
        var recipe = ExportRecipe(format: format)
        // 4 × 2.5 inches at 100 dpi, then more than the scan has.
        for (wanted, width, written) in [(100, 400, 100), (300, 640, 160)] {
            recipe.printSize = ExportPrintSize(longSide: 4, shortSide: 2.5, unit: .inches, pixelsPerInch: wanted)
            let out = folder.appendingPathComponent("\(wanted).\(recipe.fileExtension)")
            try WindowsImageEncoder.export(request, to: out, recipe: recipe, sourceURL: fixture)
            let (raster, _) = try WindowsImageDecoder.decode(url: out, maxDimension: nil)
            #expect(raster.width == width)
            let bytes = try Data(contentsOf: out)
            func integer(_ offset: Int, _ length: Int) -> Int {
                (0..<length).reduce(0) { $0 | (Int(bytes[offset + $1]) << (8 * $1)) }
            }
            if format == .jpeg {
                let jfif = try #require(bytes.range(of: Data("JFIF\0".utf8))?.upperBound)
                #expect(bytes[jfif + 2] == 1 && Int(bytes[jfif + 3]) << 8 + Int(bytes[jfif + 4]) == written)
            }
            // Both kinds hold a TIFF directory, the JPEG behind its EXIF mark.
            let start = format == .jpeg ? try #require(bytes.range(of: Data("Exif\0\0".utf8))?.upperBound) : 0
            let directory = start + integer(start + 4, 4)
            for tag in [282, 283] {
                let entry = try #require((0..<integer(directory, 2)).map { directory + 2 + 12 * $0 }.first { integer($0, 2) == tag })
                let place = start + integer(entry + 8, 4)
                #expect(integer(place, 4) == written * integer(place + 4, 4))
            }
        }
    }
}
