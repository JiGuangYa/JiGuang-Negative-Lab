#if canImport(JNLStudio)
import JNLStudio
#endif
import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import JNLCore

/// Renders a fixed set of scenarios through the full `ImagePipeline` and
/// records a pixel digest for each output, so a GPU kernel change can be
/// compared with the build before it. `scripts/gpu-render-parity.sh` compiles
/// this file against a baseline tree and the working tree and runs:
///
///     jnl-render-digest render <output-dir>
///     jnl-render-digest compare <baseline-dir> <candidate-dir>
///
/// Every output (the RGBA8 Display P3 preview and the 16-bit Display P3 TIFF
/// export) is normalised to little-endian RGBA16. An 8-bit value v is stored
/// as v * 257, so one 8-bit step and 1/255 in 16 bits are both 257 units.
#if !JNL_PORTABLE_PARITY
@main
#endif
struct JNLRenderDigest {
    static func main() async {
        let arguments = CommandLine.arguments
        do {
            switch (arguments.count, arguments.dropFirst().first) {
            case (3, "render"):
                try await render(to: URL(fileURLWithPath: arguments[2], isDirectory: true))
            case (4, "compare"):
                let passed = try compare(
                    baseline: URL(fileURLWithPath: arguments[2], isDirectory: true),
                    candidate: URL(fileURLWithPath: arguments[3], isDirectory: true)
                )
                exit(passed ? 0 : 1)
            default:
                FileHandle.standardError.write(Data("""
                Usage: jnl-render-digest render <output-dir>
                       jnl-render-digest compare <baseline-dir> <candidate-dir>

                """.utf8))
                exit(2)
            }
        } catch {
            FileHandle.standardError.write(Data("jnl-render-digest: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    // MARK: - Scenarios

    struct Scenario {
        var name: String
        var asset: FilmAsset
        var colorLook: ColorLook?
        var flatFieldProfile: FlatFieldProfile?
        var filmEdgeSource: FilmEdgeSourceSnapshot?
        var previewSize: CGFloat = 900

        init(name: String, asset: FilmAsset, colorLook: ColorLook? = nil,
             flatFieldProfile: FlatFieldProfile? = nil,
             filmEdgeSource: FilmEdgeSourceSnapshot? = nil, previewSize: CGFloat = 900) {
            self.name = name
            self.asset = asset
            self.colorLook = colorLook
            self.flatFieldProfile = flatFieldProfile
            self.filmEdgeSource = filmEdgeSource
            self.previewSize = previewSize
        }
    }

    private static func render(to output: URL) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: output, withIntermediateDirectories: true)
        let inputs = output.appendingPathComponent("inputs", isDirectory: true)
        try fileManager.createDirectory(at: inputs, withIntermediateDirectories: true)

        let scenarios = try await scenarios(writingInputsTo: inputs)
        let pipeline = ImagePipeline()
        var manifest = "# name\twidth\theight\tsha256(rgba16le)\n"
        for scenario in scenarios {
            let preview = try await pipeline.preview(
                for: scenario.asset,
                colorLook: scenario.colorLook,
                flatFieldProfile: scenario.flatFieldProfile,
                maxDimension: scenario.previewSize
            )
            manifest += try record(preview.image, as: "\(scenario.name).preview8", in: output)

            let exportURL = output.appendingPathComponent("\(scenario.name).export.tif")
            _ = try await pipeline.export(
                asset: scenario.asset,
                colorLook: scenario.colorLook,
                flatFieldProfile: scenario.flatFieldProfile,
                to: exportURL,
                recipe: .archivalTIFF
            )
            guard let source = CGImageSourceCreateWithURL(exportURL as CFURL, nil),
                  let exported = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw DigestFailure.failed("无法读取导出文件 \(exportURL.lastPathComponent)")
            }
            manifest += try record(exported, as: "\(scenario.name).tiff16", in: output)
            try fileManager.removeItem(at: exportURL)
        }
        try fileManager.removeItem(at: inputs)
        try manifest.write(
            to: output.appendingPathComponent("manifest.tsv"),
            atomically: true,
            encoding: .utf8
        )
        print("✓ 已渲染 \(scenarios.count) 个场景（预览 + 16-bit TIFF）到 \(output.path)")
    }

    static func scenarios(writingInputsTo folder: URL) async throws -> [Scenario] {
        var scenarios: [Scenario] = []
        let look = ColorLook(
            name: "Digest LUT",
            sourceFilename: "digest.cube",
            cube: try RenderFixtures.creativeCube()
        )

        // Synthetic strip with sprocket holes: a hue/saturation/value sweep
        // inside the aperture, orange mask and paper-white holes outside it.
        let sweepURL = folder.appendingPathComponent("sweep-negative.tif")
        let sweepSize = RenderFixtures.sweepSize
        try RenderFixtures.writeSweepNegative(to: sweepURL)

        var sweep = FilmAsset(url: sweepURL)
        sweep.isConverted = true
        sweep.adjustments.negativeConversionMethod = .densityV1
        scenarios.append(Scenario(name: "sweep-density-edge", asset: sweep))

        var sweepCharcoal = sweep
        sweepCharcoal.adjustments.borderTone = .charcoal
        scenarios.append(Scenario(name: "sweep-density-charcoal-edge", asset: sweepCharcoal))

        var sweepLegacy = sweep
        sweepLegacy.adjustments.negativeConversionMethod = .adaptiveLegacy
        scenarios.append(Scenario(name: "sweep-legacy-edge", asset: sweepLegacy))

        var sweepCreative = sweep
        try RenderFixtures.applyCreativeEdits(to: &sweepCreative)
        scenarios.append(Scenario(name: "sweep-creative", asset: sweepCreative, colorLook: look))

        var sweepLegacyCreative = sweepLegacy
        try RenderFixtures.applyCreativeEdits(to: &sweepLegacyCreative)
        scenarios.append(Scenario(name: "sweep-legacy-creative", asset: sweepLegacyCreative, colorLook: look))

        if let mask = try RenderFixtures.linearLocalMask() {
            var local = sweep
            local.adjustments.localAdjustments = [mask]
            scenarios.append(Scenario(name: "sweep-linear-local", asset: local))
        }

        let flatField = digestFlatFieldProfile(
            sourcePixelWidth: sweepSize.width,
            sourcePixelHeight: sweepSize.height
        )
        scenarios.append(Scenario(name: "sweep-flat-field", asset: sweep, flatFieldProfile: flatField))

        var repaired = sweep
        let a = NormalizedPoint(x: 0.13, y: 0.16)
        let b = NormalizedPoint(x: 0.867, y: 0.833)
        repaired.adjustments.healSpots = [
            HealSpot(points: [a], radius: 0.04, source: b, mode: .clone)
        ]
        scenarios.append(Scenario(name: "heal-far", asset: repaired))
        repaired.adjustments.healSpots = [
            HealSpot(points: [a], source: NormalizedPoint(x: 0.18, y: 0.19)),
            HealSpot(points: [b], source: NormalizedPoint(x: 0.83, y: 0.8), mode: .clone)
        ]
        scenarios.append(Scenario(name: "heal-diagonal", asset: repaired, flatFieldProfile: flatField))
        repaired.adjustments.healSpots = [
            HealSpot(points: [a], radius: 0.04, source: b, mode: .clone),
            HealSpot(points: [.center], radius: 0.035, source: a, opacity: 0.8),
            HealSpot(points: [a, NormalizedPoint(x: 0.23, y: 0.22)], radius: 0.028, source: .center),
            HealSpot(points: [b], radius: 0.04, source: NormalizedPoint(x: 0.874, y: 0.85))
        ]
        scenarios.append(Scenario(name: "heal-overlap", asset: repaired))
        repaired.isConverted = false
        repaired.adjustments.healSpots = [
            HealSpot(points: [NormalizedPoint(x: 0, y: 1)], radius: 0.04, source: .center, mode: .clone),
            HealSpot(points: [b, NormalizedPoint(x: 1, y: 1)], source: NormalizedPoint(x: 0.99, y: 0.01)),
            HealSpot(points: [a], radius: 0.035, source: NormalizedPoint(x: 1, y: 0))
        ]
        scenarios.append(Scenario(name: "heal-edges", asset: repaired))
        repaired = sweep
        repaired.adjustments.healSpots = (0..<224).map { i in
            let x = (Double(i % 16) + 0.5) / 16
            let y = (Double(i / 16) + 0.5) / 14
            return HealSpot(points: [NormalizedPoint(x: x, y: y)], radius: 0.006,
                            source: NormalizedPoint(x: x + 0.017, y: y - 0.023), origin: .infrared)
        }
        scenarios.append(Scenario(name: "heal-224", asset: repaired))

        // ColorChecker calibration path (densityChannelSlope.a == 1), from a
        // simulated C-41 chart negative with per-layer gamma and dye crosstalk.
        let chartURL = folder.appendingPathComponent("chart-negative.tif")
        let chart = chartNegative()
        try RenderFixtures.writeLinearTIFF(chart.pixels, width: chart.width, height: chart.height, to: chartURL)
        let chartAnalysis = fixedAnalysis(
            base: chart.base,
            dense: chart.signals[18],
            sampleCount: chart.width * chart.height
        )
        let calibration = try ColorCheckerCalibrator.solve(
            patchSignals: chart.signals,
            base: chart.base,
            dense: chart.signals[18],
            grade: 1
        )
        var chartAsset = FilmAsset(url: chartURL)
        chartAsset.isConverted = true
        chartAsset.filmAnalysis = chartAnalysis
        chartAsset.adjustments = .neutral
        chartAsset.adjustments.negativeConversionMethod = .densityV1
        chartAsset.adjustments.preserveSprockets = false
        scenarios.append(Scenario(name: "chart-uncalibrated", asset: chartAsset))
        for (label, strength) in [("full", 1.0), ("partial", 0.6)] {
            var calibrated = chartAsset
            calibrated.adjustments.densityCalibration = DensityCalibration().settingColorChart(
                matrix: calibration.matrix,
                channelSlope: calibration.channelSlope,
                strength: strength,
                fit: calibration.fit
            )
            scenarios.append(Scenario(name: "chart-calibrated-\(label)", asset: calibrated))
        }
        var crosstalk = chartAsset
        crosstalk.adjustments.densityCalibration = DensityCalibration(
            crosstalkMatrix: calibration.matrix,
            crosstalkStrength: 0.8
        )
        scenarios.append(Scenario(name: "chart-crosstalk", asset: crosstalk))
        var chartGrade = chartAsset
        chartGrade.adjustments.gamma = 1.6
        scenarios.append(Scenario(name: "chart-grade-1.6", asset: chartGrade))

        // The ordinary initializer models saved RAW assets with no coordinate
        // marker. Compare those bytes even against pre-sensor revisions.
        for (index, key) in ["JNL_REAL_RAW_SAMPLE", "JNL_REAL_RAW_SAMPLE_SECOND"].enumerated() {
            guard let path = ProcessInfo.processInfo.environment[key] else {
                print("– 未设置 \(key)，跳过该 RAW 的旧版渲染对比")
                continue
            }
            let url = URL(fileURLWithPath: path)
            guard let raw = CIRAWFilter(imageURL: url) else { throw DigestFailure.failed("无法打开 RAW") }
            let asset = FilmAsset(url: url, isConverted: true)
            let name = "legacy-raw-\(index + 1)"
            scenarios.append(Scenario(name: name, asset: asset))
            let flag = Int(raw.orientation.rawValue)
            let turned = (5...8).contains(flag)
            let profile = digestFlatFieldProfile(
                sourcePixelWidth: Int(turned ? raw.nativeSize.height : raw.nativeSize.width),
                sourcePixelHeight: Int(turned ? raw.nativeSize.width : raw.nativeSize.height),
                rawOrientation: flag
            )
            let frame = FilmAsset(
                url: url, isConverted: true, sourceCrop: NormalizedRect(x: 0.1, y: 0.2, width: 0.4, height: 0.65),
                sourceAssetID: asset.id, sourceFrameIndex: 1
            )
            scenarios.append(Scenario(name: "\(name)-frame-flat", asset: frame, flatFieldProfile: profile))
            // Opt in to the additional cold/warm pair when comparing the
            // sparse RAW schedule. Older processors requested different RAW
            // regions, which can change even pixels outside the repairs.
            guard ProcessInfo.processInfo.environment["JNL_RENDER_RAW_HEAL"] == "1" else { continue }
            var repaired = index == 0 ? asset : frame
            repaired.adjustments.healSpots = RenderFixtures.scatteredSpots()
            for step in 0...1 {
                repaired.adjustments.exposure = Double(step) * 0.07
                scenarios.append(Scenario(
                    name: "\(name)-heal-\(step)", asset: repaired,
                    flatFieldProfile: index == 0 ? nil : profile, previewSize: 1_800
                ))
            }
        }

        // Public CC0 fixtures, when cached by ./scripts/fetch-public-fixtures.sh.
        let cache = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/.fixture-cache", isDirectory: true)
        let ektarURL = cache.appendingPathComponent("KodakEktar100GrainScan04-960.png")
        if FileManager.default.fileExists(atPath: ektarURL.path) {
            var ektar = FilmAsset(url: ektarURL)
            ektar.isConverted = true
            ektar.adjustments.negativeConversionMethod = .densityV1
            scenarios.append(Scenario(name: "ektar-density", asset: ektar))
            var ektarLegacy = ektar
            ektarLegacy.adjustments.negativeConversionMethod = .adaptiveLegacy
            scenarios.append(Scenario(name: "ektar-legacy", asset: ektarLegacy))
            var ektarCreative = ektar
            try RenderFixtures.applyCreativeEdits(to: &ektarCreative)
            scenarios.append(Scenario(name: "ektar-creative", asset: ektarCreative, colorLook: look))
            var repaired = ektar
            let dust = try await ImagePipeline().detectDust(for: repaired, sensitivity: 0.5)
            guard dust.channel == .infrared, !dust.spots.isEmpty else {
                throw DigestFailure.failed("Ektar 未检测到红外除尘点")
            }
            repaired.adjustments.healSpots = dust.spots
            scenarios.append(Scenario(name: "ektar-heal", asset: repaired))
        } else {
            print("– 未缓存 CC0 Ektar 样片，跳过 ektar-* 场景")
        }

        let checkerURL = cache.appendingPathComponent("DirtPath-colorchecker-960.png")
        if FileManager.default.fileExists(atPath: checkerURL.path) {
            let base = RGBValue(red: 0.85, green: 0.55, blue: 0.35)
            let negativeURL = folder.appendingPathComponent("colorchecker-negative.tif")
            let size = try writeSyntheticNegative(from: checkerURL, base: base, to: negativeURL)
            var checker = FilmAsset(url: negativeURL)
            checker.isConverted = true
            checker.filmAnalysis = fixedAnalysis(
                base: base,
                dense: RGBValue(red: base.red / 10, green: base.green / 10, blue: base.blue / 10),
                sampleCount: size.width * size.height
            )
            checker.adjustments = .neutral
            checker.adjustments.negativeConversionMethod = .densityV1
            checker.adjustments.preserveSprockets = false
            scenarios.append(Scenario(name: "colorchecker-density", asset: checker))
            var checkerCreative = checker
            try RenderFixtures.applyCreativeEdits(to: &checkerCreative)
            checkerCreative.adjustments.skinProtection = 1
            scenarios.append(Scenario(name: "colorchecker-creative", asset: checkerCreative, colorLook: look))
        } else {
            print("– 未缓存 CC0 ColorChecker 样片，跳过 colorchecker-* 场景")
        }
        // `--legacy-tone`: render every scenario as a library saved before
        // 0.22 holds it, to show such photos still render as they did.
        if ProcessInfo.processInfo.environment["JNL_RENDER_PRE_022_TONE"] == "1" {
            for index in scenarios.indices {
                scenarios[index].asset.adjustments = try withoutToneModel(scenarios[index].asset.adjustments)
            }
        }
        return scenarios
    }

    /// Adjustments without a tone model, as saved before 0.22. Done through
    /// JSON so this tool still builds against revisions without that field.
    private static func withoutToneModel(_ adjustments: FilmAdjustments) throws -> FilmAdjustments {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(adjustments)) as? [String: Any] ?? [:]
        object.removeValue(forKey: "toneModel")
        return try JSONDecoder().decode(
            FilmAdjustments.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
    }

    private static func fixedAnalysis(base: RGBValue, dense: RGBValue, sampleCount: Int) -> FilmAnalysis {
        FilmAnalysis(
            aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1),
            low: RGBValue(red: 0.1, green: 0.1, blue: 0.1),
            high: RGBValue(red: 0.9, green: 0.9, blue: 0.9),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: sampleCount,
            filmBaseSampleCount: 1_000,
            densityStatistics: DensityStatistics(
                filmBaseLinear: base,
                maximumDensityLinear: dense,
                apertureSampleCount: sampleCount,
                filmBaseSampleCount: 1_000
            )
        )
    }

    // MARK: - Synthetic inputs

    /// The same simulated C-41 chart as the ColorChecker parity diagnostic.
    private static func chartNegative() -> (pixels: [Float], width: Int, height: Int, base: RGBValue, signals: [RGBValue]) {
        let base = RGBValue(red: 0.85, green: 0.55, blue: 0.35)
        let gamma = [0.58, 0.64, 0.70]
        let dyes = [[1.0, 0.10, 0.03], [0.08, 1.0, 0.14], [0.02, 0.12, 1.0]]
        func scan(_ scene: RGBValue) -> RGBValue {
            let logs = [scene.red, scene.green, scene.blue].enumerated().map { channel, value in
                gamma[channel] * max(0, log10(max(value, 1e-6) / 0.18) + 1.5)
            }
            let density = dyes.map { $0[0] * logs[0] + $0[1] * logs[1] + $0[2] * logs[2] }
            return RGBValue(
                red: base.red * pow(10, -density[0]),
                green: base.green * pow(10, -density[1]),
                blue: base.blue * pow(10, -density[2])
            )
        }
        let signals = ColorChecker.referenceLinear.map(scan)
        let stripe = 20, width = ColorChecker.patchCount * stripe, height = 40
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let signal = signals[x / stripe]
                let offset = (y * width + x) * 4
                pixels[offset] = Float(signal.red)
                pixels[offset + 1] = Float(signal.green)
                pixels[offset + 2] = Float(signal.blue)
            }
        }
        return (pixels, width, height, base, signals)
    }

    /// `base / (1 + 9 * positive)` per channel in linear sRGB.
    private static func writeSyntheticNegative(
        from positiveURL: URL,
        base: RGBValue,
        to destination: URL
    ) throws -> (width: Int, height: Int) {
        guard let linear = CGColorSpace(name: CGColorSpace.linearSRGB),
              let positive = CIImage(contentsOf: positiveURL, options: [.applyOrientationProperty: true]) else {
            throw DigestFailure.failed("无法读取 \(positiveURL.lastPathComponent)")
        }
        let extent = positive.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        CIContext(options: [.workingColorSpace: linear, .outputColorSpace: linear]).render(
            positive,
            toBitmap: &pixels,
            rowBytes: width * MemoryLayout<Float>.size * 4,
            bounds: extent,
            format: .RGBAf,
            colorSpace: linear
        )
        let channelBase = [Float(base.red), Float(base.green), Float(base.blue)]
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            for channel in 0..<3 {
                let value = min(1, max(0, pixels[offset + channel]))
                pixels[offset + channel] = channelBase[channel] / (1 + 9 * value)
            }
            pixels[offset + 3] = 1
        }
        try RenderFixtures.writeLinearTIFF(pixels, width: width, height: height, to: destination)
        return (width, height)
    }

    private static func digestFlatFieldProfile(
        sourcePixelWidth: Int, sourcePixelHeight: Int, rawOrientation: Int? = nil
    ) -> FlatFieldProfile {
        let gridWidth = 24
        let gridHeight = 16
        var data = Data(capacity: gridWidth * gridHeight * 6)
        var maximumEV = 0.0
        for y in 0..<gridHeight {
            let normalizedY = Double(y) / Double(gridHeight - 1) - 0.5
            for x in 0..<gridWidth {
                let normalizedX = Double(x) / Double(gridWidth - 1) - 0.5
                let ev = [
                    0.62 * normalizedX + 0.28 * normalizedY,
                    -0.24 * normalizedX + 0.42 * normalizedY,
                    0.35 * normalizedX - 0.50 * normalizedY
                ]
                for value in ev {
                    maximumEV = max(maximumEV, abs(value))
                    let quantized = Int16(
                        (min(
                            FlatFieldProfile.maximumCompensationEV,
                            max(-FlatFieldProfile.maximumCompensationEV, value)
                        ) * FlatFieldProfile.quantizationScale).rounded()
                    )
                    let bits = UInt16(bitPattern: quantized).littleEndian
                    data.append(UInt8(bits & 0x00ff))
                    data.append(UInt8((bits & 0xff00) >> 8))
                }
            }
        }
        return FlatFieldProfile(
            id: UUID(uuidString: "D1600000-0000-0000-0000-0000000000F0")!,
            renderRevision: UUID(uuidString: "D1600000-0000-0000-0000-0000000000F1")!,
            decodeClass: rawOrientation == nil ? .renderedImageLinearV1 : .rawLinearWithLensCorrectionDisabledV1,
            sourceFilename: "digest-flat-field.tif",
            sourcePixelWidth: sourcePixelWidth,
            sourcePixelHeight: sourcePixelHeight,
            gridWidth: gridWidth,
            gridHeight: gridHeight,
            log2GainData: data,
            captureSignature: rawOrientation.map { FlatFieldCaptureSignature(sourceOrientation: $0) },
            diagnostics: FlatFieldDiagnostics(
                centerReference: RGBValue(red: 0.25, green: 0.25, blue: 0.25),
                maximumCompensationEV: maximumEV,
                residualTextureEV: 0,
                validPixelFraction: 1,
                clippedPixelFraction: 0
            ),
            createdAt: Date(timeIntervalSince1970: 1_760_000_016)
        )
    }

    // MARK: - Digest and comparison

    private static func record(_ image: CGImage, as name: String, in folder: URL) throws -> String {
        let pixels = try rgba16(image)
        try pixels.withUnsafeBytes { try Data($0).write(to: folder.appendingPathComponent("\(name).rgba16")) }
        let digest = pixels.withUnsafeBytes { SHA256.hash(data: $0) }
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(name)\t\(image.width)\t\(image.height)\t\(digest)\n"
    }

    /// Redraws the image into its own colour space as RGBA16, so 8-bit and
    /// 16-bit outputs share one representation without colour conversion.
    static func rgba16(_ image: CGImage) throws -> [UInt16] {
        guard let colorSpace = image.colorSpace,
              let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 16,
                bytesPerRow: image.width * 8,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder16Little.rawValue
              ) else {
            throw DigestFailure.failed("无法建立 RGBA16 位图")
        }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { throw DigestFailure.failed("RGBA16 位图为空") }
        let count = image.width * image.height * 4
        return Array(UnsafeBufferPointer(start: data.bindMemory(to: UInt16.self, capacity: count), count: count))
    }

    private struct Entry {
        var width: Int
        var height: Int
        var digest: String
    }

    private static func manifest(in folder: URL) throws -> [(String, Entry)] {
        let text = try String(contentsOf: folder.appendingPathComponent("manifest.tsv"), encoding: .utf8)
        return text.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count == 4, let width = Int(fields[1]), let height = Int(fields[2]) else { return nil }
            return (fields[0], Entry(width: width, height: height, digest: fields[3]))
        }
    }

    /// Passes when every output matches within 1/255 (257 RGBA16 units).
    private static func compare(baseline: URL, candidate: URL) throws -> Bool {
        let tolerance = 257
        let baselineEntries = try manifest(in: baseline)
        let candidateEntries = Dictionary(uniqueKeysWithValues: try manifest(in: candidate))
        var passed = true
        var identical = 0
        print("场景\t尺寸\t最大差(1/255)\t平均差(1/255)\t差异像素\t最大差位置")
        for (name, expected) in baselineEntries {
            guard let actual = candidateEntries[name] else {
                print("\(name)\t—\t缺少候选输出")
                passed = false
                continue
            }
            guard actual.width == expected.width, actual.height == expected.height else {
                print("\(name)\t尺寸不同 \(expected.width)×\(expected.height) → \(actual.width)×\(actual.height)")
                passed = false
                continue
            }
            if actual.digest == expected.digest {
                identical += 1
                print("\(name)\t\(expected.width)×\(expected.height)\t0\t0\t0\t逐位一致")
                continue
            }
            let lhs = try samples(baseline.appendingPathComponent("\(name).rgba16"))
            let rhs = try samples(candidate.appendingPathComponent("\(name).rgba16"))
            guard lhs.count == rhs.count, lhs.count == expected.width * expected.height * 4 else {
                print("\(name)\t像素数据长度不一致")
                passed = false
                continue
            }
            var maximum = 0, maximumIndex = 0, total = 0, differingPixels = 0
            for pixel in 0..<(lhs.count / 4) {
                var pixelDiffers = false
                for channel in 0..<4 {
                    let index = pixel * 4 + channel
                    let difference = abs(Int(lhs[index]) - Int(rhs[index]))
                    total += difference
                    if difference > 0 { pixelDiffers = true }
                    if difference > maximum {
                        maximum = difference
                        maximumIndex = pixel
                    }
                }
                if pixelDiffers { differingPixels += 1 }
            }
            let x = maximumIndex % expected.width, y = maximumIndex / expected.width
            let mean = Double(total) / Double(lhs.count)
            print(String(
                format: "%@\t%d×%d\t%.3f\t%.5f\t%d (%.3f%%)\t(%d, %d) %@→%@",
                name, expected.width, expected.height,
                Double(maximum) / 257, mean / 257,
                differingPixels, 100 * Double(differingPixels) / Double(lhs.count / 4),
                x, y,
                rgbText(lhs, pixel: maximumIndex), rgbText(rhs, pixel: maximumIndex)
            ))
            if maximum > tolerance { passed = false }
        }
        print(passed
            ? "✓ \(baselineEntries.count) 个输出全部在 1/255 以内（\(identical) 个逐位一致）"
            : "✗ 存在超过 1/255 的差异或缺失输出")
        return passed
    }

    private static func samples(_ url: URL) throws -> [UInt16] {
        let data = try Data(contentsOf: url)
        return data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
    }

    private static func rgbText(_ pixels: [UInt16], pixel: Int) -> String {
        let base = pixel * 4
        return "[\(pixels[base]),\(pixels[base + 1]),\(pixels[base + 2])]"
    }
}

private enum DigestFailure: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): message
        }
    }
}
