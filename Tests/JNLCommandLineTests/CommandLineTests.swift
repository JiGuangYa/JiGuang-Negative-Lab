import Foundation
import Testing
import JNLCore
@testable import JNLStudio
#if os(macOS)
import ImageIO
@testable import JNLApp
import JNLStudioBridge
#endif

@Suite(.serialized)
struct CommandLineTests {
    private struct Run {
        let status: Int32
        let output: String
        let errors: String

        func objects() throws -> [[String: Any]] {
            try output.split(separator: "\n").map { line in
                try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            }
        }
    }

    private func run(_ root: URL, _ args: [String]) throws -> Run {
        let child = Process()
        #if os(Windows)
        let folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        child.executableURL = folder.appendingPathComponent("jnl.exe")
        #else
        final class TestBundle {}
        let folder = Bundle(for: TestBundle.self).bundleURL.deletingLastPathComponent()
        child.executableURL = folder.appendingPathComponent("jnl")
        #endif
        child.currentDirectoryURL = root
        child.arguments = args
        var env = ProcessInfo.processInfo.environment
        for key in ["LIBRARY", "PRESETS", "FILM_STRIP_TEMPLATES", "SCAN_RIGS", "COLOR_LOOKS",
                    "SMART_ALBUMS", "PHOTO_ALBUMS", "EXPORT_QUEUE", "EXPORT_DESTINATION"] {
            env["JNL_" + key + "_PATH"] = root.appendingPathComponent(key + ".json").path
        }
        env["JNL_DEFAULTS_SUITE"] = UUID().uuidString
        child.environment = env
        let out = Pipe(), err = Pipe()
        child.standardOutput = out
        child.standardError = err
        try child.run()
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let errors = err.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return Run(status: child.terminationStatus, output: String(decoding: output, as: UTF8.self),
                   errors: String(decoding: errors, as: UTF8.self))
    }

    // A 24-bit BMP, generated without platform codecs. Each row is 4-byte aligned.
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("scans", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let w = 384, h = 288
        var bytes = Data([66, 77])
        func word(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { bytes.append(contentsOf: $0) } }
        word(54 + w * h * 3); word(0); word(54); word(40); word(w); word(h); word(24 << 16 | 1)
        word(0); word(w * h * 3); word(0); word(0); word(0); word(0)
        for y in 0..<h {
            for x in 0..<w {
                bytes.append(UInt8(30 + y / 4))
                bytes.append(UInt8(50 + (x + y) / 6))
                bytes.append(UInt8(80 + x / 3))
            }
        }
        try bytes.write(to: folder.appendingPathComponent("frame.bmp"))
        return root
    }

    @Test func strictArguments() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for args in [["--help"], ["develop", "--help"], ["--version"], ["presets", "--json"]] {
            let result = try run(root, args)
            #expect(result.status == 0 && !result.output.isEmpty)
        }
        let develop = ["develop", "scans", "--out", "prints"]
        for args in [["presets", "--bogus"], ["develop"], ["develop", "scans", "--out", "--json"],
                     develop + ["--bogus"], develop + ["--quality"], develop + ["--quality", "101"],
                     develop + ["--format", "tiff", "--quality", "92"], develop + ["--depth", "16"],
                     develop + ["--format", "avif"], develop + ["--format", "tiff", "--depth", "10"],
                     develop + ["--long-edge", "0"], develop + ["--suffix", "../escape"],
                     develop + ["--suffix", "--overwrite"], develop + ["--suffix=", "--suffix", "-second"]] {
            let result = try run(root, args)
            #expect(result.status == 2 && result.output.isEmpty, "\(args)")
            #expect(result.errors.split(separator: "\n").count == 1, "\(args)")
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("prints").path))
    }

    @Test func exportsAndProtectsOriginals() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = ["develop", "scans", "--out", "prints", "--json"]
        let target = root.appendingPathComponent("prints/frame-JNL.jpg")
        let success = try run(root, base)
        try #require(success.status == 0, "\(success.errors)")
        let records = try success.objects()
        try #require(records.count == 2)
        #expect(records[0]["ok"] as? Bool == true)
        #expect(records[1]["succeeded"] as? Int == 1 && records[1]["failed"] as? Int == 0)
        let original = try Data(contentsOf: target)
        #expect(original.starts(with: [0xff, 0xd8]))
        let sentinel = Data("keep".utf8)
        try sentinel.write(to: target)
        let existing = try run(root, base)
        #expect(existing.status == 1)
        #expect(try existing.objects().last?["failed"] as? Int == 1)
        #expect(try Data(contentsOf: target) == sentinel)
        let replaced = try run(root, base + ["--overwrite", "--quality", "85"])
        #expect(replaced.status == 0)
        let jpeg = try Data(contentsOf: target)
        #expect(jpeg.starts(with: [0xff, 0xd8]))
        #if os(Windows)
        // Foundation.Process drops empty arguments on Windows.
        let suffix = ["--suffix="]
        #else
        let suffix = ["--suffix", ""]
        #endif
        let same = try run(root, ["develop", "prints", "--out", "prints"] + suffix + ["--overwrite", "--json"])
        #expect(same.status == 1, "\(same.errors)")
        #expect(try same.objects().first?["ok"] as? Bool == false)
        #expect(try Data(contentsOf: target) == jpeg)
        try sentinel.write(to: root.appendingPathComponent("scans/bad.jpg"))
        let mixed = try run(root, base + ["--roll", "--format", "tiff", "--depth", "16", "--color-space", "displayP3",
                                          "--long-edge", "256", "--suffix", "-test"])
        #expect(mixed.status == 1 && !mixed.errors.isEmpty)
        let results = try mixed.objects()
        #expect(results.count == 3 && results.last?["failed"] as? Int == 1 && results.last?["succeeded"] as? Int == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        #expect(names.sorted() == ["frame-JNL.jpg", "frame-test.tif"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["prints", "scans"])
    }

    @Test func readsPresetByNameAndByFileWithoutWritingSideFiles() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("LIBRARY.json")
        let presets = root.appendingPathComponent("PRESETS.json")
        let sentinel = Data("do not open".utf8)
        try sentinel.write(to: library)
        let preset = DevelopmentPreset(name: "Sample", adjustments: FilmAdjustments(exposure: -0.8))
        let document = try JSONEncoder().encode(DevelopmentPresetDocument(presets: [preset]))
        try document.write(to: presets)
        let listed = try run(root, ["presets", "--json"])
        let items = try #require(JSONSerialization.jsonObject(with: Data(listed.output.utf8)) as? [[String: Any]])
        #expect(items.last?["name"] as? String == preset.name)
        for value in [preset.name, presets.path] {
            let result = try run(root, ["develop", "scans", "--preset", value, "--out", value == preset.name ? "a" : "b"])
            #expect(result.status == 0, "\(result.errors)")
        }
        let a = try Data(contentsOf: root.appendingPathComponent("a/frame-JNL.jpg"))
        #expect(try Data(contentsOf: root.appendingPathComponent("b/frame-JNL.jpg")) == a)
        #expect(try run(root, ["develop", "scans", "--out", "c", "--preset", "missing"]).status == 2)
        #expect(try Data(contentsOf: presets) == document)
        #expect(try Data(contentsOf: library) == sentinel)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["LIBRARY.json", "PRESETS.json", "a", "b", "scans"])
    }

    @Test @MainActor func rollSharesOnlyTheNeededBaseAndWhite() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        func light(_ r: Double, _ g: Double, _ b: Double) -> RGBValue {
            RGBValue(red: 0.5 * pow(10, -r), green: 0.3 * pow(10, -g), blue: 0.2 * pow(10, -b))
        }
        var photos: [FilmAsset] = []
        for index in 0..<6 {
            var analysis = FilmAnalysis.fallback
            analysis.densityStatistics = DensityStatistics(
                filmBaseLinear: light(0, 0, 0), maximumDensityLinear: light(1.2, 1.4, index == 3 ? 0.7 : 1.6),
                apertureSampleCount: 1_000, filmBaseSampleCount: index == 5 ? 0 : 200,
                filmBaseSource: index == 5 ? .frameHighlight : .filmBorder, apertureHighlightLinear: light(0.2, 0.2, 0.2))
            var asset = FilmAsset(url: root.appendingPathComponent("\(index).bmp"), isConverted: true, filmAnalysis: analysis)
            asset.adjustments.negativeConversionMethod = .densityV1
            photos.append(asset)
        }
        let roll = FileDevelopment.finish(photos)
        #expect(roll[3].0.adjustments.densityCalibration?.maximumDensity?.isRollWhite == true)
        #expect(roll[3].1 == nil)
        #expect(roll[5].1?.contributingFrameCount == 5)
        #expect(FileDevelopment.finish([photos[3]])[0].0.adjustments.densityCalibration?.maximumDensity == nil)
        #expect(FileDevelopment.finish([photos[5]])[0].1 == nil)
    }

    #if os(macOS)
    @Test @MainActor func samePixelsAsAppBatchAndExport() async throws {
        let root = try fixture()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let input = root.appendingPathComponent("scans/frame.bmp")
        let cli = try run(root, ["develop", input.path, "--out", "prints", "--format", "tiff", "--long-edge", "256"])
        try #require(cli.status == 0, "\(cli.errors)")
        let platform = WebPlatform(environment: [:], root: root, defaults: defaults,
                                   choose: { _ in [] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
        let store = LibraryStore(platform: platform, makeEngine: CoreImageStudioEngine.init)
        await store.startup?.value
        await store.importURLs([input])
        store.startBatchConversion()
        await store.batchTask?.value
        let asset = try #require(store.rolls.first?.assets.first)
        try #require(asset.isConverted && asset.filmAnalysis != nil)
        var recipe = ExportRecipe.archivalTIFF
        recipe.maxLongEdge = 256
        let expected = root.appendingPathComponent("app.tif")
        try await ImagePipeline().export(asset: asset, rollDensityReference: store.renderedRollDensityReference(for: asset),
                                         to: expected, recipe: recipe, metadata: store.exportMetadata(for: asset))
        #expect(store.flushPendingSave())
        func pixels(_ file: URL) throws -> Data {
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.bitsPerComponent == 16 && max(image.width, image.height) == 256)
            let data = try #require(image.dataProvider?.data)
            return data as Data
        }
        let appPixels = try pixels(expected)
        let cliPixels = try pixels(root.appendingPathComponent("prints/frame-JNL.tif"))
        #expect(appPixels == cliPixels)
    }
    #endif
}
