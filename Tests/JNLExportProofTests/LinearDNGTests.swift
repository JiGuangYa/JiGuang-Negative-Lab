import Foundation
import JNLCore
import JNLRender
@testable import JNLStudio
import JNLStudioBridge
import Testing
#if os(macOS)
import CoreImage
@testable import JNLApp
#elseif os(Windows)
import JNLWindowsCodecs
import JNLWindowsImage
#endif

@Suite(.serialized)
struct LinearDNGTests {
    private let width = 256, height = 128
    // Linear light at the input, in units of 2/65535. Two rows with the
    // order reversed make any accidental vertical flip observable.
    private let patches = [
        [0, 0, 0], [6554, 6554, 6554], [16384, 8192, 4096], [4096, 12288, 20480],
        [32768, 32768, 32768], [49152, 49152, 49152], [65535, 65535, 65535], [28000, 10000, 28000]
    ]

    private func chart(scale: Float) throws -> LinearImage {
        let colors = patches.map { p in SIMD4<Float>(Float(p[0]) * scale, Float(p[1]) * scale, Float(p[2]) * scale, 1) }
        let pixels = (0..<(width * height)).map { i in
            let col = (i % width) / 32
            return colors[i / width < height / 2 ? col : 7 - col]
        }
        return try LinearImage(width: width, height: height, pixels: pixels)
    }

    private func analysis() -> FilmAnalysis {
        var a = FilmAnalysis.fallback
        a.aperture = .init(x: 0, y: 0, width: 1, height: 1)
        a.densityStatistics = .init(filmBaseLinear: .init(red: 1, green: 1, blue: 1),
            maximumDensityLinear: .init(red: 0.01, green: 0.01, blue: 0.01), apertureSampleCount: 1000, filmBaseSampleCount: 100)
        return a
    }

    /// The reader below checks codes and metadata without using the writer.
    /// Separate RAW decoders must also turn the file into the chart.
    private struct Directory {
        let data: Data
        let entries: [Int: Int]

        init(_ file: URL) throws {
            let bytes = try Data(contentsOf: file)
            try #require(bytes.starts(with: [73, 73, 42, 0]))
            let start = Int(bytes.load32(4))
            let count = Int(bytes.load16(start))
            try #require(start + 6 + 12 * count <= bytes.count)
            var tags = [Int: Int]()
            for i in 0..<count {
                let entry = start + 2 + i * 12
                let tag = Int(bytes.load16(entry))
                try #require(tags[tag] == nil)
                tags[tag] = entry
            }
            #expect(bytes.load32(start + 2 + 12 * count) == 0)
            data = bytes
            entries = tags
        }

        func field(_ tag: Int, _ type: Int, _ n: Int = 1) throws -> [Double] {
            let entry = try #require(entries[tag])
            try #require(data.load16(entry + 2) == type && data.load32(entry + 4) == n)
            let stride = [1: 1, 3: 2, 4: 4, 5: 8, 10: 8][type]!
            let start = n * stride <= 4 ? entry + 8 : Int(data.load32(entry + 8))
            try #require(start + n * stride <= data.count)
            return (0..<n).map { i in
                let p = start + i * stride
                if type == 1 { return Double(data[p]) }
                if type == 3 { return Double(data.load16(p)) }
                let value = data.load32(p)
                if type == 4 { return Double(value) }
                return Double(Int32(bitPattern: value)) / Double(data.load32(p + 4))
            }
        }

        func check(width: Int, height: Int) throws {
            #expect(try field(254, 4) == [0])
            #expect(try field(256, 4) == [Double(width)])
            #expect(try field(257, 4) == [Double(height)])
            #expect(try field(258, 3, 3) == [16, 16, 16])
            #expect(try field(259, 3) == [1])
            #expect(try field(262, 3) == [34892])
            #expect(try field(274, 3) == [1])
            #expect(try field(277, 3) == [3])
            #expect(try field(279, 4) == [Double(width * height * 6)])
            #expect(try field(284, 3) == [1])
            #expect(try field(339, 3, 3) == [1, 1, 1])
            #expect(try field(50706, 1, 4) == [1, 4, 0, 0])
            #expect(try field(50707, 1, 4) == [1, 1, 0, 0])
            #expect(try field(50714, 3, 3) == [0, 0, 0])
            #expect(try field(50717, 4, 3) == [65535, 65535, 65535])
            #expect(try field(50719, 4, 2) == [0, 0])
            #expect(try field(50720, 4, 2) == [Double(width), Double(height)])
            #expect(try field(50728, 5, 3) == [1, 1, 1])
            #expect(try field(50730, 10) == [1])
            #expect(try field(50778, 3) == [21])
            #expect(try field(50829, 4, 4) == [0, 0, Double(height), Double(width)])
            #expect(entries[50708] != nil && entries[33422] == nil && entries[34675] == nil)
            let matrix = try field(50721, 10, 9)
            let primaries = [[0.4124564, 0.2126729, 0.0193339],
                             [0.3575761, 0.7151522, 0.1191920],
                             [0.1804375, 0.0721750, 0.9503041]]
            for r in 0..<3 {
                for c in 0..<3 {
                    let v = (0..<3).reduce(0.0) { $0 + matrix[3 * r + $1] * primaries[c][$1] }
                    #expect(abs(v - (r == c ? 1 : 0)) < 0.000002)
                }
            }
        }

        func codes() throws -> [UInt16] {
            let start = try Int(field(273, 4)[0]), count = try Int(field(279, 4)[0])
            try #require(start + count <= data.count)
            return stride(from: start, to: start + count, by: 2).map { data.load16($0) }
        }
    }
    private func decode(_ file: URL, w: Int, h: Int) throws -> [SIMD4<Float>] {
        #if os(macOS)
        let raw = try #require(CIRAWFilter(imageURL: file))
        raw.shadowBias = 0
        raw.boostAmount = 0
        raw.localToneMapAmount = 0
        raw.isGamutMappingEnabled = false
        raw.extendedDynamicRangeAmount = 1
        let raster = try #require(raw.outputImage)
        try #require(raster.extent.size == CGSize(width: w, height: h))
        var pixels = [SIMD4<Float>](repeating: .zero, count: w * h)
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAf])
        context.render(raster, toBitmap: &pixels, rowBytes: w * 16, bounds: raster.extent,
                       format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        return pixels
        #elseif os(Windows)
        let (image, tags) = try WindowsImageDecoder.decode(url: file, maxDimension: nil)
        try #require(tags.sourceOrientation == 1 && image.width == w && image.height == h)
        return image.pixels
        #endif
    }

    @Test func independentRawDevelopmentAndHeadroom() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dng")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data().write(to: file, options: .withoutOverwriting)
        let input = try chart(scale: 2 / 65535)
        let request = RenderRequest(source: input, adjustments: .init(preserveSprockets: false), analysis: analysis())
        let recipe = ExportRecipe(embedsMetadata: false, linearDNG: true)
        #if os(macOS)
        let written = try PortableTIFF().export(request, to: file, recipe: recipe, metadata: nil,
                                            sourceURL: file.appendingPathExtension("input"))
        #elseif os(Windows)
        let written = try WindowsImageEncoder.export(request, to: file, recipe: recipe)
        #endif
        try #require(written)
        let dng = try Directory(file)
        try dng.check(width: width, height: height)
        #if os(macOS)
        // Optional local proof for an independent command-line RAW developer.
        if let path = ProcessInfo.processInfo.environment["JNL_DNG_PROOF_PATH"] {
            try dng.data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        #endif
        #expect(dng.entries[700] == nil && dng.entries[34665] == nil)
        let codes = try dng.codes()
        let raw = try decode(file, w: width, h: height)
        var worst: Float = 0
        for j in 0..<2 {
            for i in 0..<8 {
                let sample = (32 + 64 * j) * width + 16 + 32 * i
                for c in 0..<3 {
                    #expect(Int(codes[3 * sample + c]) == patches[j == 0 ? i : 7 - i][c])
                    worst = max(worst, abs(raw[sample][c] - input.pixels[sample][c]))
                }
            }
        }
        print("Linear DNG RAW developer maximum absolute error \(worst)")
        #expect(worst < 0.005)
    }

    @Test func cannotOverwriteOriginalOrFinishCancelledBands() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dng")
        defer { try? FileManager.default.removeItem(at: file) }
        let recipe = ExportRecipe(linearDNG: true)
        let original = Data("original".utf8)
        try original.write(to: file, options: .withoutOverwriting)
        #expect(throws: CocoaError.self) {
            _ = try LinearDNG.write(to: file, source: file, recipe: recipe, metadata: nil) { _ in }
        }
        #expect(try Data(contentsOf: file) == original)
        let task = Task.detached {
            try LinearDNG.write(to: file, recipe: recipe, metadata: nil) { append in
                try append(0, 96, 32, Data(count: 96 * 32 * 8))
                withUnsafeCurrentTask { $0?.cancel() }
                try append(32, 96, 32, Data(count: 96 * 32 * 8))
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let staging = try Data(contentsOf: file)
        #expect(staging.count == 8 + 96 * 32 * 6 && staging.load32(4) == 0)
    }

    @Test func precisionClampAndPrintSizing() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dng")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data().write(to: file)
        let row = (0..<512).map { x in SIMD4(Float(x + 8000) * 2 / 65535, -0.1, 2.1, 1) }
        let image = try LinearImage(width: 512, height: 256, pixels: Array(repeating: row, count: 256).flatMap { $0 })
        let request = RenderRequest(source: image, adjustments: .init(preserveSprockets: false), analysis: analysis())
        func write(_ recipe: ExportRecipe) throws -> Directory {
            _ = try PortableTIFF().export(request, to: file, recipe: recipe, metadata: nil,
                                            sourceURL: file.appendingPathExtension("input"))
            return try Directory(file)
        }
        let codes = try write(.init(linearDNG: true)).codes()
        for x in 0..<512 {
            #expect(codes[3 * x] == x + 8000)
            #expect(codes[3 * x + 1] == 0 && codes[3 * x + 2] == 65535)
        }
        try write(.init(maxLongEdge: 256, linearDNG: true)).check(width: 256, height: 128)
        try write(.init(maxLongEdge: 2048, linearDNG: true)).check(width: 512, height: 256)
        let print = try write(.init(printSize: .init(longSide: 2, shortSide: 1, unit: .inches, pixelsPerInch: 200), linearDNG: true))
        try print.check(width: 400, height: 200)
        #expect(try print.field(282, 5) == [200])
        #expect(try print.field(283, 5) == [200])
    }

    @Test func nativeExportPreservesLightGeometryAndPrivacy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("scan.tif"), file = root.appendingPathComponent("output.dng")
        try Data().write(to: source)
        try Data().write(to: file)
        let input = try chart(scale: 1 / 65535)
        let original = RenderRequest(source: input, adjustments: .neutral, isConverted: false)
        let tiff = ExportRecipe(format: .tiff, bitDepth: .sixteen)
        _ = try PortableTIFF().export(original, to: source, recipe: tiff, metadata: nil, sourceURL: source)
        let unchanged = try Data(contentsOf: source)
        var asset = FilmAsset(url: source, isConverted: true, adjustments: .init(preserveSprockets: false), filmAnalysis: analysis())
        asset.adjustments.exposure = 2
        asset.adjustments.temperature = 1500
        asset.adjustments.colorLookID = UUID()
        asset.adjustments.rotationQuarterTurns = 1
        asset.adjustments.isHorizontallyFlipped = true
        var record = FrameRecord()
        record.exposedAt = "2004-05-01"
        let metadata = ExportMetadata(title: "Private title", rating: 4, colorLabel: 1, photoKeywords: ["Private keyword"],
                                      caption: "Private caption", record: record, creator: "Signed Test", rights: "Signed rights")
        #if os(macOS)
        let engine = CoreImageStudioEngine()
        #elseif os(Windows)
        let engine = PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: "proof"))
        #endif
        var first: [UInt16]?
        for catalog in [false, true] {
            let recipe = ExportRecipe(embedsMetadata: catalog, grayscale: true, frame: .init(), sharpening: .init(), linearDNG: true)
            let result = try await engine.export(asset: asset, colorLook: nil, flatFieldProfile: nil, rollDensityReference: nil,
                                                 to: file, recipe: recipe, metadata: metadata)
            try #require(result)
            let dng = try Directory(file)
            try dng.check(width: height, height: width)
            let bytes = dng.data
            for privateTag in ["Private title", "Private caption", "Private keyword", "2004:05:01 12:00:00"] {
                #expect((bytes.range(of: Data(privateTag.utf8)) != nil) == catalog)
            }
            #expect(bytes.range(of: Data("Signed Test".utf8)) != nil && bytes.range(of: Data("Signed rights".utf8)) != nil)
            #expect((dng.entries[34665] != nil) == catalog)
            let codes = try dng.codes()
            if let first { #expect(codes == first) }
            first = codes
            let raw = try decode(file, w: height, h: width)
            var worst: Float = 0
            var errors = [Double]()
            for y in 0..<height {
                for x in 0..<width {
                    let decoded = raw[x * height + y]
                    let expected = input.pixels[y * width + x]
                    func lab(_ pixel: SIMD4<Float>) -> ColorScience.Lab {
                        ColorScience.lab(fromLinearSRGB: .init(red: Double(pixel.x), green: Double(pixel.y), blue: Double(pixel.z)))
                    }
                    if x % 32 == 16, y % 64 == 32 { errors.append(ColorScience.deltaE2000(lab(decoded), lab(expected))) }
                    for c in 0..<3 {
                        let sample = Float(codes[3 * (x * height + y) + c]) * 2 / 65535
                        worst = max(worst, abs(sample - input.pixels[y * width + x][c]))
                    }
                }
            }
            print("Linear DNG native transposed scan maximum absolute error \(worst)")
            #expect(worst < 0.002)
            let mean = errors.reduce(0, +) / Double(errors.count), peak = errors.max() ?? .infinity
            print("Linear DNG native RAW developer ΔE00 mean \(mean), max \(peak)")
            #expect(mean <= 1 && peak <= 3)
        }
        #expect(try Data(contentsOf: source) == unchanged)
    }
}

private extension Data {
    func load16(_ i: Int) -> UInt16 { UInt16(self[i]) | (UInt16(self[i + 1]) << 8) }
    func load32(_ i: Int) -> UInt32 { UInt32(load16(i)) | (UInt32(load16(i + 2)) << 16) }
}
