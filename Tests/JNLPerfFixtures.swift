@testable import JNLStudio
import Foundation
import ImageIO
import JNLCore
import UniformTypeIdentifiers

struct BenchmarkError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct FrameSize: Hashable, CustomStringConvertible {
    let width: Int
    let height: Int

    init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
    }

    var description: String { "\(width)×\(height)" }
}

enum DustCase: String, CaseIterable {
    case scattered, distant, dense

    var name: String {
        switch self {
        case .scattered: "20 个分散点"
        case .distant: "远距离仿制"
        case .dense: "密集笔迹 50%"
        }
    }

    var spots: [HealSpot] {
        switch self {
        case .scattered:
            return (0..<20).map { index in
                let x = 0.1 + 0.2 * Double(index % 5)
                let y = 0.125 + 0.25 * Double(index / 5)
                return HealSpot(points: [.init(x: x, y: y)], radius: 0.005,
                                source: .init(x: x + 0.02, y: y + 0.03), isSourceManual: true)
            }
        case .distant:
            return [HealSpot(points: [.init(x: 0.08, y: 0.1), .init(x: 0.14, y: 0.16)],
                             source: .init(x: 0.86, y: 0.84), isSourceManual: true, mode: .clone)]
        case .dense:
            // Twenty adjacent full-width strokes span the middle half of the short side.
            return (0..<20).map { index in
                let y = 0.25 + (Double(index) + 0.5) / 40
                return HealSpot(points: [.init(x: 0, y: y), .init(x: 1, y: y)], radius: 1.0 / 80,
                                source: .init(x: 0, y: y - 0.16), isSourceManual: true)
            }
        }
    }
}

struct BenchmarkPlan {
    let root: URL
    let quick: Bool
    let items: Set<String>
    let count: Int
    let requestedLibraryCount: Int?

    init() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["JNL_PERF_ROOT"], path.hasPrefix("/"),
              let only = env["JNL_PERF_ONLY"] else { throw BenchmarkError("请用 perf-benchmark.sh 启动") }
        root = URL(fileURLWithPath: path, isDirectory: true)
        quick = env["JNL_PERF_QUICK"] == "1"
        items = Set(only.components(separatedBy: ","))
        let requested = env["JNL_PERF_COUNT"] ?? ""
        guard let n = Int(requested.isEmpty ? (quick ? "2" : "24") : requested), n > 0 else {
            throw BenchmarkError("胶卷张数无效")
        }
        count = n
        if let raw = env["JNL_PERF_LIBRARY_COUNT"], let value = Int(raw), value > 0 {
            requestedLibraryCount = value
        } else {
            requestedLibraryCount = nil
        }
    }

    var rollSize: FrameSize { quick ? FrameSize(900, 600) : FrameSize(6000, 4000) }
    var stripSize: FrameSize { quick ? FrameSize(1700, 120) : FrameSize(17000, 1200) }
    var largeSize: FrameSize { quick ? FrameSize(1200, 800) : FrameSize(12000, 8000) }
    var detailEdge: Int { quick ? 768 : 4096 }
    var previews: Int { quick ? 30 : 300 }
    var libraryCount: Int { requestedLibraryCount ?? (quick ? 400 : 20_000) }
    var needsRoll: Bool { items.contains("export") || items.contains("preview") }

    struct Render {
        let size: FrameSize
        let dust: DustCase?
        var id: String { "\(dust?.rawValue ?? "detail")-\(size.width)" }
    }

    var renders: [Render] {
        var result: [Render] = []
        if items.contains("dust") {
            for size in [stripSize, largeSize] {
                result += DustCase.allCases.map { Render(size: size, dust: $0) }
            }
        }
        if items.contains("detail") {
            result += [rollSize, largeSize].map { Render(size: $0, dust: nil) }
        }
        return result
    }

    struct Region {
        let size: FrameSize
        let dense: Bool
        let zoom: Int
        var id: String { "region-\(size.width)-\(dense ? "dense" : "plain")-\(zoom)x" }
        var name: String { "区域 \(size)\(dense ? " 密集笔迹" : "") \(zoom == 1 ? "1:1" : "200%")" }
    }

    var regions: [Region] {
        guard items.contains("region") else { return [] }
        // Even the smoke test must exceed the store's 4096 px base.
        let small = quick ? FrameSize(4608, 768) : rollSize
        let large = quick ? FrameSize(5120, 960) : largeSize
        return [(small, false), (large, false), (large, true)].flatMap { size, dense in
            [1, 2].map { Region(size: size, dense: dense, zoom: $0) }
        }
    }

    var scenarios: [String] {
        (needsRoll ? ["roll"] : []) + (items.contains("library") ? ["library"] : [])
            + renders.map(\.id) + regions.map(\.id)
    }

    func prepare() async throws {
        let pipeline = ImagePipeline()
        if needsRoll {
            let folder = root.appendingPathComponent("roll")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let look = try Self.look()
            var assets: [FilmAsset] = []
            for index in 0..<count {
                var frame = try await negative(rollSize, index: index, pipeline: pipeline)
                frame.isEdited = true
                frame.adjustments.exposure = 0.35
                frame.adjustments.temperature = 450
                frame.adjustments.tint = -7
                frame.adjustments.neutralWhiteBalance = NeutralWhiteBalance(
                    point: .center, sampledColor: RGBValue(red: 0.52, green: 0.46, blue: 0.40),
                    gains: RGBValue(red: 0.88, green: 1, blue: 1.17)
                )
                frame.adjustments.healSpots = [
                    HealSpot(points: [.init(x: 0.28, y: 0.72)], source: .init(x: 0.30, y: 0.75)),
                    HealSpot(points: [.init(x: 0.62, y: 0.34), .init(x: 0.63, y: 0.36), .init(x: 0.65, y: 0.38)],
                             radius: 0.006, source: .init(x: 0.64, y: 0.31))
                ]
                frame.adjustments.localAdjustments = [RadialLocalAdjustment()]
                if index % 2 == 1 { frame.adjustments.colorLookID = look.id }
                assets.append(frame)
            }
            try JSONEncoder().encode([FilmRoll(name: "基准胶卷", sourceFolder: root, assets: assets)])
                .write(to: folder.appendingPathComponent("library.json"))
            try JSONEncoder().encode(ColorLookDocument(looks: [look]))
                .write(to: folder.appendingPathComponent("looks.json"))
        }
        if items.contains("library") {
            // Keep a real analysis on every offline record, as in checkLargeLibrarySaving.
            let sample = try await negative(FrameSize(480, 320), index: 0, pipeline: pipeline)
            let folder = root.appendingPathComponent("library")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let rolls = (0..<(libraryCount / 40)).map { roll in
                let assets = (0..<40).map { index in
                    FilmAsset(url: folder.appendingPathComponent("offline-\(roll)-\(index).tif"),
                              isConverted: true, filmAnalysis: sample.filmAnalysis)
                }
                return FilmRoll(name: "胶卷 \(roll)", assets: assets)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rolls).write(to: folder.appendingPathComponent("library.json"))
        }
        for size in Set(renders.map(\.size) + regions.map(\.size)).sorted(by: { $0.width < $1.width }) {
            if needsRoll && size == rollSize { continue }
            _ = try await negative(size, index: 0, pipeline: pipeline)
        }
        for region in regions {
            var asset = try renderAsset(region.size)
            if region.dense { asset.adjustments.healSpots = DustCase.dense.spots }
            let folder = root.appendingPathComponent(region.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode([FilmRoll(name: "区域细节", sourceFolder: root, assets: [asset])])
                .write(to: folder.appendingPathComponent("library.json"))
        }
        try (scenarios.joined(separator: "\n") + "\n")
            .write(to: root.appendingPathComponent("scenarios"), atomically: true, encoding: .utf8)
    }

    func renderAsset(_ size: FrameSize) throws -> FilmAsset {
        try JSONDecoder().decode(FilmAsset.self, from: Data(contentsOf: root.appendingPathComponent("\(size).json")))
    }

    private func negative(_ size: FrameSize, index: Int, pipeline: ImagePipeline) async throws -> FilmAsset {
        let url = root.appendingPathComponent("\(size)-\(index).tif")
        try autoreleasepool {
            try Self.writeTIFF(size, index: index, to: url)
            try checkTIFF(url, size: size)
        }
        var asset = FilmAsset(url: url, isConverted: true)
        asset.filmAnalysis = try await pipeline.densityAnalysis(for: asset)
        if index == 0 {
            try JSONEncoder().encode(asset).write(to: root.appendingPathComponent("\(size).json"))
        }
        return asset
    }

    private static func look() throws -> ColorLook {
        var values: [RGBValue] = []
        for b in 0...32 {
            for g in 0...32 {
                for r in 0...32 {
                    values.append(RGBValue(red: (0.95 * Double(r) + 0.05 * Double(g)) / 32,
                                           green: Double(g) / 32, blue: 0.96 * Double(b) / 32))
                }
            }
        }
        let cube = try CubeLUT(title: "Warm", size: 33, values: values)
        return ColorLook(name: "暖调", sourceFilename: "warm.cube", cube: cube)
    }

    // JNLRenderDigest.chartNegative's C-41 layers. Tabulate exposures so the
    // 96 MP case needs neither per-pixel logarithms nor a float image copy.
    private static func scan(_ scene: RGBValue, gain: Double) -> SIMD3<UInt16> {
        func density(_ value: Double, _ gamma: Double) -> Double {
            gamma * max(0, log10(max(gain * value, 1e-6) / 0.18) + 1.5)
        }
        let r = density(scene.red, 0.58)
        let g = density(scene.green, 0.64)
        let b = density(scene.blue, 0.70)
        func signal(_ base: Double, _ d: Double) -> UInt16 {
            UInt16((65535 * base * pow(10, -d)).rounded())
        }
        return SIMD3(signal(0.85, r + 0.10 * g + 0.03 * b),
                     signal(0.55, 0.08 * r + g + 0.14 * b),
                     signal(0.35, 0.02 * r + 0.12 * g + b))
    }

    private static func writeTIFF(_ size: FrameSize, index: Int, to url: URL) throws {
        let w = size.width, h = size.height
        let table = ColorChecker.referenceLinear.flatMap { color in
            (0..<256).map { scan(color, gain: 0.35 + Double($0) / 200) }
        }
        let base = scan(ColorChecker.referenceLinear[0], gain: 0)
        var data = Data(count: w * h * 6)
        data.withUnsafeMutableBytes { buffer in
            let rgb = buffer.bindMemory(to: UInt16.self)
            var seed = UInt32(truncatingIfNeeded: index + 1)
            for y in 0..<h {
                let row = y * 4 / h
                for x in 0..<w {
                    let patch = (row * 6 + x * 6 / w + index) % 24
                    seed = 1664525 &* seed &+ 1013904223
                    let level = x * 240 / w + Int(seed >> 28)
                    let border = x < w / 20 || x >= w - w / 20 || y < h / 20 || y >= h - h / 20
                    let pixel = border ? base : table[patch * 256 + level]
                    let i = (y * w + x) * 3
                    rgb[i] = pixel.x
                    rgb[i + 1] = pixel.y
                    rgb[i + 2] = pixel.z
                }
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.linearSRGB),
              let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 48,
                                  bytesPerRow: w * 6, space: space, bitmapInfo: .byteOrder16Little,
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw BenchmarkError("无法创建合成图 \(size)") }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw BenchmarkError("无法写入 \(url.path)") }
    }
}
