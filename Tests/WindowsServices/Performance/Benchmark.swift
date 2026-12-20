import Dispatch
import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLStudioBridge
import JNLWindowsCodecs
import JNLWindowsImage

/// One process, cold engine per roll. The fixture setup is outside the
/// timings. Filesystem cache state is deliberately left to Windows.
@main @MainActor
struct Benchmark {
    static let ci = CommandLine.arguments.contains("--ci")
    static var report = [String: Double]()
    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
    static func engine() -> PortableEngine {
        PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: "benchmark"))
    }

    // A 16-bit ramp with an orange mask, written a row at a time. Avoid
    // including a full-frame test fixture allocation in peak working set.
    static func negative(_ url: URL, width: Int, height: Int) throws {
        var header = Data([73, 73, 42, 0, 8, 0, 0, 0])
        func short(_ n: Int) { withUnsafeBytes(of: UInt16(n).littleEndian) { header.append(contentsOf: $0) } }
        func long(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { header.append(contentsOf: $0) } }
        func tag(_ key: Int, _ type: Int, _ value: Int, _ count: Int = 1) {
            short(key); short(type); long(count); long(value)
        }
        short(10)
        tag(256, 4, width)
        tag(257, 4, height)
        tag(258, 3, 134, 3)
        tag(259, 3, 1)
        tag(262, 3, 2)
        tag(273, 4, 140)
        tag(277, 3, 3)
        tag(278, 4, height)
        tag(279, 4, width * height * 6)
        tag(284, 3, 1)
        long(0)
        for _ in 0..<3 { short(16) }
        try header.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var row = [UInt16](repeating: 0, count: width * 3)
        for x in 0..<width {
            let ramp = 4000 + x * 54000 / width
            row[3*x] = UInt16(ramp)
            row[3*x+1] = UInt16(ramp * 2 / 3)
            row[3*x+2] = UInt16(ramp / 2)
        }
        let data = row.withUnsafeBytes { Data($0) }
        for _ in 0..<height { try handle.write(contentsOf: data) }
    }

    static func preview(_ engine: PortableEngine, _ asset: FilmAsset) async throws -> StudioFrame<StudioImage> {
        try await engine.preview(for: asset, colorLook: nil, flatFieldProfile: nil,
                                 rollDensityReference: nil, maxDimension: 1800, forceAnalysis: false)
    }

    static func roll(_ kind: String, source: URL, root: URL) async throws {
        let decoder = engine()
        let files = try (0..<(ci ? 3 : 36)).map { index in
            let file = root.appendingPathComponent("\(kind)-\(index).\(source.pathExtension)")
            try FileManager.default.copyItem(at: source, to: file)
            return file
        }
        let start = now()
        let assets = await decoder.importSources(files)
        report[kind + ".headersMs"] = now() - start
        guard assets.count == files.count, assets.allSatisfy({ $0.originalFileInfo != nil }) else {
            throw RenderError.invalidFile
        }
        let first = now()
        _ = try await preview(decoder, assets[0])
        report[kind + ".previewMs"] = now() - first
        let begin = now()
        for asset in assets {
            let tile = try await decoder.thumbnail(for: asset, colorLook: nil, flatFieldProfile: nil,
                                                   rollDensityReference: nil, maxDimension: 240)
            guard max(tile.width, tile.height) <= 241 else { throw RenderError.invalidImage }
        }
        report[kind + ".thumbnailsMs"] = now() - begin
        for file in files { try FileManager.default.removeItem(at: file) }
    }

    static func edit(_ url: URL, edge: Int) async throws {
        let interactive = engine()
        var asset = FilmAsset(url: url, isConverted: true)
        asset.filmAnalysis = try await preview(interactive, asset).analysis
        guard asset.filmAnalysis != nil else { throw RenderError.invalidImage }
        for spots in [0, 400] {
            asset.adjustments.healSpots = (0..<spots).map { i in
                let x = Double(1 + i % 20) / 22
                let y = Double(1 + i / 20) / 22
                return HealSpot(points: [.init(x: x, y: y)], radius: 0.004, source: .init(x: x + 0.02, y: y))
            }
            var times = [Double]()
            for i in 0..<(ci ? 3 : 20) {
                asset.adjustments.exposure = Double(i) / 20
                _ = try await interactive.interactive(asset, nil, nil, nil)
                let start = now()
                let frame = try await preview(interactive, asset)
                times.append(now() - start)
                guard frame.image.width == 1800 else { throw RenderError.invalidImage }
            }
            report[spots == 0 ? "refineP95Ms" : "heal400P95Ms"] = times.sorted()[Int(ceil(Double(times.count)*0.95))-1]
        }
        asset.adjustments.healSpots = nil
        let detail = engine()
        let start = now()
        let frame = try await detail.detailRegion(for: asset, colorLook: nil, flatFieldProfile: nil,
            rollDensityReference: nil, maxDimension: CGFloat(edge),
            rect: CGRect(origin: CGPoint(x: 0.25, y: 0.25), size: CGSize(width: 0.32, height: 0.27)),
            allowFallback: false)
        report["zoomMs"] = now() - start
        guard frame.fullSize.width == CGFloat(edge) else { throw RenderError.invalidRegion }
    }

    static func export(_ url: URL, width: Int, label: String) async throws {
        let file = url.appendingPathExtension("export.tif")
        try Data().write(to: file)
        let start = now()
        _ = try await engine().export(asset: FilmAsset(url: url, isConverted: true), colorLook: nil,
            flatFieldProfile: nil, rollDensityReference: nil, to: file, recipe: .archivalTIFF, metadata: nil)
        report[label] = now() - start
        guard try WindowsImageDecoder.metadata(for: file).pixelWidth == width else { throw RenderError.invalidImage }
        try FileManager.default.removeItem(at: file)
    }

    static func bridge(_ url: URL, root: URL) async throws {
        let suite = "jnl.benchmark." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw RenderError.invalidSettings }
        defer { defaults.removePersistentDomain(forName: suite) }
        let platform = WebPlatform(environment: [:], root: root, defaults: defaults, choose: { _ in [] },
                                   reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
        var packets = [Data]()
        let host = StudioBridge(platform: platform, version: "1", makeEngine: { engine() },
            post: { packets.append($0) }, pixels: { _, _ in })
        defer { host.disconnect() }
        let request = Data(#"{"v":1,"kind":"request","id":"781a4f9d-70e9-48db-86f2-6a1b2c28d6bf","method":"studio.state","params":{}}"#.utf8)
        await host.receive(request)
        for count in ci ? [100, 1000] : [100, 1000, 5000] {
            let assets = (0..<count).map { FilmAsset(url: url, filename: "Frame-\($0).tif") }
            host.store.rolls = [FilmRoll(name: "Bench", assets: assets)]
            for mode in ["full", "edit"] {
                packets.removeAll()
                if mode == "edit" { host.store.rolls[0].assets[0].rating = 4 }
                let start = now()
                if mode == "full" { await host.receive(request) } else { host.publish() }
                let key = "\(mode).\(count)"
                report[key + ".ms"] = now() - start
                guard let data = packets.first, data.count > 500 else { throw RenderError.invalidSettings }
                report[key + ".bytes"] = Double(data.count)
            }
        }
    }

    static func main() async {
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-perf-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let tiff = root.appendingPathComponent("負片 🎞.tif")
            let width = ci ? 1920 : 6000
            try negative(tiff, width: width, height: width * 2 / 3)
            try await roll("tiff", source: tiff, root: root)
            let raw = ci ? "Tests/WindowsServices/Fixtures/turned.dng" : "Tests/.fixture-cache/e/1971.ARW"
            try await roll("raw", source: URL(fileURLWithPath: raw), root: root)
            try await edit(tiff, edge: width)
            try await export(tiff, width: width, label: ci ? "exportSmallMs" : "export24Ms")
            if !ci {
                let large = root.appendingPathComponent("50mp.tif")
                try negative(large, width: 8688, height: 5792)
                try await export(large, width: 8688, label: "export50Ms")
            }
            try await bridge(tiff, root: root)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            print(String(decoding: try encoder.encode(report), as: UTF8.self))
        } catch {
            print("Benchmark failed:", error)
            exit(1)
        }
    }
}
