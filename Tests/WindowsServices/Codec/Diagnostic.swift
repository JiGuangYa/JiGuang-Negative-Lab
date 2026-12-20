import Foundation
import JNLCore
import JNLRender
import JNLStudio
#if os(Windows)
import JNLWindowsImage
#else
import CoreImage
import ImageIO
import UniformTypeIdentifiers
#endif

@main struct CodecDiagnostic {
    static let inputs = ["rgb8.tif", "rgb16.tif", "ir8.tif", "ir16.tif", "multi.tif", "rgb8.png", "rgb16.png",
                         "ir16.png", "photo.jpg", "photo.heic", "photo.avif", "photo.webp"]
    static func rawFiles() throws -> [String] {
        struct Sample: Decodable { let name: String }
        let manifest = URL(fileURLWithPath: "Tests/WindowsServices/raw.json")
        return try JSONDecoder().decode([Sample].self, from: Data(contentsOf: manifest)).map(\.name)
    }

    static let metadata = try! JSONDecoder().decode(ExportMetadata.self, from: Data(
        #"{"title":"底片 & test","rating":4,"colorLabel":1,"filmStock":"Gold","rollName":"First"}"#.utf8))

    @MainActor static func recipes(_ run: (String, ExportRecipe, Bool) async throws -> Void) async throws {
        for space in ExportColorSpace.allCases {
            for (ext, depth) in [("png", 16), ("png", 8), ("tif", 16), ("tif", 8), ("jpg", 8)] {
                let recipe = ExportRecipe(format: ext == "jpg" ? .jpeg : .tiff, bitDepth: depth == 16 ? .sixteen : .eight,
                                          colorSpace: space, jpegQuality: 0.95)
                try await run("\(space)-\(depth).\(ext)", recipe, ext == "png")
            }
        }
    }

    // Compare native RAW decodes on the same 128 x 96 linear patch grid.
    // The area averages suppress individual Bayer interpolation differences.
    static func patches(_ image: LinearImage) -> [SIMD4<Float>] {
        var result = [SIMD4<Float>]()
        for y in 0..<96 {
            for x in 0..<128 {
                var sum = SIMD4<Double>.zero
                for j in (y*image.height/96)..<((y+1)*image.height/96) {
                    for i in (x*image.width/128)..<((x+1)*image.width/128) {
                        sum += SIMD4<Double>(image.pixels[j*image.width+i])
                    }
                }
                result.append(SIMD4<Float>(sum/sum.w))
            }
        }
        return result
    }

    // Run the same default density development after each platform decode.
    // Average the resulting positive, not the negative, to avoid bias from
    // the log-density curve and to keep native-resolution analysis intact.
    static func developed(_ image: LinearImage) throws -> [SIMD4<Float>] {
        var request = RenderRequest(source: image, target: .export(.archivalTIFF))
        request.healInput = .raw(lensCorrection: false, preview: false)
        request.rawSourceOrientation = .sensor
        let curve = (0..<65536).map { RGBColor.decode(Float($0) / 65535) }
        var result = Array(repeating: SIMD4<Float>.zero, count: 128*96)
        try Renderer.streamExport(request) { first, band in
            band.data.withUnsafeBytes { bytes in
                let rgb = bytes.bindMemory(to: UInt16.self)
                for y in 0..<band.height {
                    let row = ((first+y+1)*96-1)/image.height
                    for x in 0..<band.width {
                        let i = (y*band.width+x)*4
                        let linear = RGBColor.linearSRGB(SIMD3(curve[Int(rgb[i])], curve[Int(rgb[i+1])],
                                                              curve[Int(rgb[i+2])]), from: .displayP3)
                        result[row*128 + ((x+1)*128-1)/band.width] += SIMD4(linear, 1)
                    }
                }
            }
        }
        return result.map { $0 / $0.w }
    }

    static func save(_ pixels: [SIMD4<Float>], _ url: URL) throws {
        try pixels.withUnsafeBytes { try Data($0).write(to: url) }
    }

    #if os(Windows)
    static func main() async throws {
        let args = CommandLine.arguments
        let dir = URL(fileURLWithPath: args[1], isDirectory: true)
        let out = URL(fileURLWithPath: args[2], isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if args.contains("--large") {
            let scan = try LinearImage(width: 6000, height: 4000,
                pixels: Array(repeating: SIMD4(0.28, 0.21, 0.16, 1), count: 24_000_000))
            let request = RenderRequest(source: scan, isConverted: false)
            let dest = out.appendingPathComponent("large.tif")
            try WindowsImageEncoder.export(request, to: dest, recipe: .archivalTIFF)
            print("24MP", try WindowsImageDecoder.metadata(for: dest))
            try FileManager.default.removeItem(at: dest)
            return
        }
        if args.contains("--raw") {
            var failures = 0
            for file in try rawFiles() {
                do {
                    let url = dir.appendingPathComponent(file)
                    let (image, tags) = try WindowsImageDecoder.decode(url: url, maxDimension: nil)
                    print(file, tags)
                    let grid = patches(image)
                    guard grid.contains(where: { max($0.x, $0.y, $0.z) > 0.01 }) else {
                        throw RenderError.invalidImage
                    }
                    try save(grid, out.appendingPathComponent(file + ".bin"))
                    try save(developed(image), out.appendingPathComponent(file + ".positive"))
                    let (draft, _) = try WindowsImageDecoder.decode(url: url, maxDimension: 800)
                    guard max(draft.width, draft.height) == 800,
                          draft.pixels.contains(where: { max($0.x, $0.y, $0.z) > 0.01 }) else { throw RenderError.invalidImage }
                } catch {
                    print(file, "FAIL", error)
                    failures += 1
                }
            }
            if failures > 0 { exit(1) }
            return
        }
        for file in inputs {
            let url = dir.appendingPathComponent(file)
            do {
                let (image, tags) = try WindowsImageDecoder.decode(url: url, maxDimension: nil)
                print(file, tags)
                if !file.hasSuffix("webp") && !file.hasSuffix("avif") {
                    guard tags.camera == "JNL Test", tags.lens == "Prime", tags.cameraSerial == "Body1",
                          tags.lensSerial == "Lens1", tags.isoSpeed == 100, tags.focalLengthMM == 50,
                          tags.apertureFNumber == 5.6, tags.exposureTimeSeconds == 0.008, tags.capturedAt != nil
                    else { throw RenderError.invalidFile }
                }
                try save(image.pixels, out.appendingPathComponent(file + ".bin"))
                if file.hasPrefix("ir") {
                    guard let ir = image.infrared else { throw RenderError.invalidImage }
                    let error = ir.enumerated().map { abs($0.element - Float(120 + ($0.offset % 96))/255) }.max()!
                    guard error < 0.005 else { throw RenderError.invalidImage }
                }
            } catch let error as WindowsImageDecoderError {
                if !["photo.heic","photo.avif","photo.webp"].contains(file) { throw error }
                print("Optional codec", file, error)
            }
        }
        let source = dir.appendingPathComponent("rgb16.tif")
        let (image, _) = try WindowsImageDecoder.decode(url: source, maxDimension: nil)
        let request = RenderRequest(source: image, isConverted: false)
        try await recipes { file, recipe, png in
            let url = out.appendingPathComponent(file)
            let ok = try png ? WindowsImageEncoder.png(request, to: url, bitDepth: recipe.bitDepth,
                                                       colorSpace: recipe.colorSpace, metadata: metadata)
                             : WindowsImageEncoder.export(request, to: url, recipe: recipe, metadata: metadata, sourceURL: source)
            guard ok else { throw RenderError.invalidFile }
        }
    }
    #else
    static func fixtures(_ dir: URL) throws {
        for file in inputs where !file.hasSuffix("webp") && !file.hasSuffix("avif") {
            let url = dir.appendingPathComponent(file)
            let bits = file.contains("16") ? 16 : 8
            let ir = file.hasPrefix("ir")
            let turns = file == "photo.jpg" ? 6 : 1
            var data = Data()
            for y in 0..<64 {
                for x in 0..<96 {
                    var values = [70+x, 55+y, 30+x/3+y]
                    if ir { values.append(120+x) }
                    for v in values {
                        if bits == 16 { data.append(UInt8((y+x)%255)) }
                        data.append(UInt8(v))
                    }
                }
            }
            let space = CGColorSpace(name: file == "rgb16.tif" ? CGColorSpace.displayP3 :
                                      file == "rgb16.png" ? CGColorSpace.adobeRGB1998 : CGColorSpace.sRGB)!
            let info = CGBitmapInfo(rawValue: ir ? CGImageAlphaInfo.last.rawValue : CGImageAlphaInfo.none.rawValue)
            let bpp = bits * (ir ? 4 : 3)
            let cg = CGImage(width: 96, height: 64, bitsPerComponent: bits, bitsPerPixel: bpp,
                bytesPerRow: 96*bpp/8, space: space, bitmapInfo: bits == 16 ? info.union(.byteOrder16Little) : info,
                provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent)!
            let count = file == "multi.tif" ? 2 : 1
            let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType(filenameExtension: url.pathExtension)!.identifier as CFString, count, nil)!
            let properties: [CFString: Any] = [
                kCGImagePropertyOrientation: turns,
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake:"JNL", kCGImagePropertyTIFFModel:"Test"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel:"Prime", kCGImagePropertyExifFocalLength:50,
                    kCGImagePropertyExifBodySerialNumber:"Body1", kCGImagePropertyExifLensSerialNumber:"Lens1",
                    kCGImagePropertyExifDateTimeOriginal:"2021:01:02 13:44:56", kCGImagePropertyExifFNumber:5.6,
                    kCGImagePropertyExifExposureTime:0.008, kCGImagePropertyExifISOSpeedRatings:[100]]
            ]
            CGImageDestinationAddImage(writer, cg, properties as CFDictionary)
            if count == 2 { CGImageDestinationAddImage(writer, cg.cropping(to: CGRect(x: 1,y: 1,width: 16,height: 16))!, nil) }
            guard CGImageDestinationFinalize(writer) else { throw RenderError.invalidFile }
        }
    }

    static func compare(_ name: String, _ a: [SIMD4<Float>], _ b: [SIMD4<Float>], raw: Bool = false) throws -> Bool {
        guard a.count == b.count, !a.isEmpty else { throw RenderError.invalidImage }
        func lab(_ p: SIMD4<Float>) -> ColorScience.Lab {
            ColorScience.lab(fromLinearSRGB: RGBValue(red: Double(p.x), green: Double(p.y), blue: Double(p.z)))
        }
        let errors = zip(a,b).map { ColorScience.deltaE2000(lab($0), lab($1)) }.sorted()
        let mean = errors.reduce(0, +)/Double(errors.count)
        let p99 = errors[Int(ceil(Double(errors.count)*0.99))-1]
        let pass = mean <= (raw ? 2 : 1) && p99 <= (raw ? 6 : 3)
        print(name, String(format: "%.4f %.4f", mean, p99), pass ? "pass" : "FAIL")
        return pass
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let dir = URL(fileURLWithPath: args[2], isDirectory: true)
        let output = URL(fileURLWithPath: args[3], isDirectory: true)
        let pipeline = ImagePipeline()
        var failures = 0
        switch args[1] {
        case "fixtures": try fixtures(dir)
        case "raw", "compare":
            for file in try args[1] == "raw" ? rawFiles() : inputs {
                do {
                    let path = output.appendingPathComponent(file + ".bin")
                    if !FileManager.default.fileExists(atPath: path.path) && ["photo.heic","photo.avif","photo.webp"].contains(file) { continue }
                    let url = dir.appendingPathComponent(file)
                    let image = try await pipeline.decodeFixture(FilmAsset(url: url, rawSourceOrientation: .sensor))
                    var reference = args[1] == "raw" ? patches(image) : image.pixels
                    if file.hasSuffix(".avif") {
                        // macOS 27.3's Metal-backed CIImage(contentsOf:) interprets
                        // identity-matrix GBR planes as YUV. Use ImageIO's decoded
                        // CGImage, which honours the matrix in this AVIF.
                        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
                        let frame = CIImage(cgImage: CGImageSourceCreateImageAtIndex(source, 0, nil)!)
                        CIContext().render(frame, toBitmap: &reference, rowBytes: image.width * 16, bounds: frame.extent,
                            format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)
                    }
                    let actual = try Data(contentsOf: path).withUnsafeBytes { Array($0.bindMemory(to: SIMD4<Float>.self)) }
                    if try !compare(file, reference, actual, raw: args[1] == "raw") { failures += 1 }
                    if args[1] == "raw" {
                        let developedPath = output.appendingPathComponent(file + ".positive")
                        let positive = try Data(contentsOf: developedPath).withUnsafeBytes { Array($0.bindMemory(to: SIMD4<Float>.self)) }
                        if try !compare(file + " developed", developed(image), positive, raw: true) { failures += 1 }
                        print("native", image.width, image.height)
                    }
                } catch {
                    print(file, "FAIL", error)
                    failures += 1
                }
            }
            if args[1] == "raw" { break }
            let asset = FilmAsset(url: dir.appendingPathComponent("rgb16.tif"))
            try await recipes { file, recipe, png in
                let reference = output.appendingPathComponent(file + ".mac." + recipe.fileExtension)
                guard try await pipeline.export(asset: asset, to: reference, recipe: recipe, metadata: metadata) else {
                    throw RenderError.invalidFile
                }
                let url = output.appendingPathComponent(file)
                let windows = try await pipeline.decodeFixture(FilmAsset(url: url))
                let mac = try await pipeline.decodeFixture(FilmAsset(url: reference))
                if try !compare(file, mac.pixels, windows.pixels) { failures += 1 }
                let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
                let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)!
                let profile = cg.colorSpace?.copyICCData() as Data?
                let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString:Any]
                let macSource = CGImageSourceCreateWithURL(reference as CFURL, nil)!
                let native = CGImageSourceCopyPropertiesAtIndex(macSource, 0, nil) as! [CFString:Any]
                let exif = props[kCGImagePropertyExifDictionary] as? NSDictionary ?? [:]
                let macEXIF = native[kCGImagePropertyExifDictionary] as? NSDictionary ?? [:]
                if exif != macEXIF {
                    print("EXIF FAIL", file, exif, macEXIF)
                    failures += 1
                }
                let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
                let compression = tiff?[kCGImagePropertyTIFFCompression] as? Int
                let packet = CGImageSourceCopyMetadataAtIndex(src, 0, nil)
                let rating = packet.flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, "xmp:Rating" as CFString) as String? }
                let label = packet.flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, "xmp:Label" as CFString) as String? }
                if cg.bitsPerComponent != recipe.bitDepth.rawValue || profile != ICCProfile.data(for: recipe.colorSpace)
                    || (recipe.format == .tiff && !png && compression != (recipe.bitDepth == .sixteen ? 1 : 5))
                    || rating != "4" || label != "Red" {
                    print("METADATA FAIL", file, cg.bitsPerComponent, profile?.count ?? -1, compression ?? -1, rating ?? "-", label ?? "-")
                    failures += 1
                }
            }
        default: throw RenderError.invalidSettings
        }
        if failures > 0 { exit(1) }
    }
    #endif
}
