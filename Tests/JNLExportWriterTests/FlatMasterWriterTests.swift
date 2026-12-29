import CoreImage
import Foundation
import ImageIO
import JNLCore
import JNLRender
@testable import JNLStudio
import JNLStudioBridge
import Testing
@testable import JNLApp
@testable import WindowsImageTags

@Suite(.serialized)
struct FlatMasterWriterTests {
    private let width = 121, height = 48
    private let base = RGBValue(red: 0.72, green: 0.6, blue: 0.48)

    /// A decade of transmission between anchors. Reverse green and shift
    /// blue so a channel swap or an unintended gamut conversion is visible.
    private func density(_ x: Int, _ channel: Int) -> Double {
        let index = [x, width - 1 - x, (x + 40) % width][channel]
        return Double(index - 10) / 100
    }

    private func wedge(_ file: URL) throws -> (FilmAsset, LinearImage) {
        let channels = [base.red, base.green, base.blue]
        var rgba = [Float]()
        for _ in 0..<height {
            for x in 0..<width {
                for c in 0..<3 { rgba.append(Float(channels[c] * pow(10, -density(x, c)))) }
                rgba.append(1)
            }
        }
        let linear = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        let scan = CIImage(bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                           size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: linear)
        try CIContext(options: [.workingColorSpace: linear]).writeTIFFRepresentation(
            of: scan, to: file, format: .RGBA16, colorSpace: linear, options: [:])
        let analysis = FilmAnalysis(
            aperture: .init(x: 0, y: 0, width: 1, height: 1), low: .init(red: 0.2, green: 0.2, blue: 0.2),
            high: base, channelGamma: .init(red: 1, green: 1, blue: 1), filmBase: .fallback,
            confidence: 1, apertureSampleCount: 1000, filmBaseSampleCount: 100,
            densityStatistics: .init(filmBaseLinear: base, maximumDensityLinear: .init(red: 0.072, green: 0.06, blue: 0.048),
                                     apertureSampleCount: 1000, filmBaseSampleCount: 100))
        let photo = FilmAsset(url: file, isConverted: true, adjustments: .init(preserveSprockets: false), filmAnalysis: analysis)
        return (photo, try LinearImage(width: width, height: height, rgba: rgba, rowOrder: .topToBottom))
    }

    private struct Raster: Equatable {
        let width, height: Int
        let values: [UInt16]
        func channel(_ pixel: Int, _ c: Int) -> Double { Double(values[4 * pixel + c]) / 65535 }
        func lab(_ i: Int) -> ColorScience.Lab {
            ColorScience.lab(fromLinearSRGB: .init(red: channel(i, 0), green: channel(i, 1), blue: channel(i, 2)))
        }
    }

    private func read(_ file: URL) throws -> Raster {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let tags = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let tiff = try #require(tags[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        #expect(tiff[kCGImagePropertyTIFFImageDescription] as? String == ExportRecipe(picture: .flatMaster).imageDescription)
        #expect(tags[kCGImagePropertyProfileName] as? String == "JNL Flat Density")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let space = try #require(image.colorSpace)
        try #require(image.bitsPerComponent == 16 && space.model == .rgb)
        // Check the actual embedded primaries and transfer curves, not only the name.
        let linear = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        let sample: [CGFloat] = [0.10, 0.475, 0.85, 1]
        let swatch = try #require(CGColor(colorSpace: space, components: sample))
        let converted = try #require(swatch.converted(to: linear, intent: .relativeColorimetric, options: nil)?.components)
        #expect(zip(converted, sample).allSatisfy { abs($0 - $1) < 0.001 })
        let w = image.width, h = image.height
        // No conversion to a monitor space. Read into the file's own profile.
        let info = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 16,
                                            bytesPerRow: w * 8, space: space, bitmapInfo: info))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        return Raster(width: w, height: h, values: Array(UnsafeBufferPointer(start: pixels, count: 4 * w * h)))
    }

    @Test func turnedScanKeepsItsDensityProfileAndOnlyTheRequestedMetadata() async throws {
        // The codec fixture is an sRGB JPEG with EXIF orientation 6. Its red
        // ramp runs across the scan and its green ramp runs down it.
        let scan = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WindowsServices/Fixtures/photo.jpg")
        let pipeline = ImagePipeline()
        let original = await pipeline.metadata(for: scan)
        try #require(original.sourceOrientation == 6)
        var analysis = FilmAnalysis.fallback
        analysis.aperture = .init(x: 0, y: 0, width: 1, height: 1)
        analysis.densityStatistics = .init(filmBaseLinear: .init(red: 1, green: 1, blue: 1),
            maximumDensityLinear: .init(red: 0.01, green: 0.01, blue: 0.01), apertureSampleCount: 1000, filmBaseSampleCount: 100)
        var asset = FilmAsset(url: scan, isConverted: true, adjustments: .init(preserveSprockets: false), filmAnalysis: analysis)
        asset.adjustments.negativeConversionMethod = .adaptiveLegacy
        asset.adjustments.isHorizontallyFlipped = true
        var record = FrameRecord()
        record.exposedAt = "2004-05-01"
        let tags = ExportMetadata(title: "Test", rating: 4, colorLabel: 1, caption: "Test caption",
                                  record: record, creator: "Test signature")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tif")
        defer { try? FileManager.default.removeItem(at: url) }
        var first: Raster?
        for catalog in [true, false] {
            let recipe = ExportRecipe(embedsMetadata: catalog, picture: .flatMaster)
            let written = try await pipeline.export(asset: asset, to: url, recipe: recipe, metadata: tags)
            try #require(written)
            let raster = try read(url)
            try #require(raster.width == 64 && raster.height == 96)
            let output = await pipeline.metadata(for: url)
            #expect(output.sourceOrientation == 1)
            // The EXIF turn followed by a mirror transposes the scan.
            #expect(raster.channel(0, 0) > raster.channel(95 * 64, 0) + 0.18)
            #expect(raster.channel(0, 1) > raster.channel(63, 1) + 0.18)
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: Data("Test signature".utf8)) != nil)
            #expect((bytes.range(of: Data("Test caption".utf8)) != nil) == catalog)
            #expect((bytes.range(of: Data("2021:01:02 13:44:56".utf8)) != nil) == catalog)
            #expect(ExportMetadata.scanTime(output.capturedAt) == (catalog ? "2004:05:01 12:00:00" : nil))
            if let first { #expect(raster == first) }
            first = raster
        }
    }

    @Test func densityWedgeAndBypassedAdjustments() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (photo, scan) = try wedge(root.appendingPathComponent("scan.tif"))
        let pipeline = ImagePipeline()
        let master = ExportRecipe(embedsMetadata: false, picture: .flatMaster)
        let mac = root.appendingPathComponent("mac-flat.tif")
        let cpu = root.appendingPathComponent("cpu-flat.tif")
        try Data().write(to: cpu)
        func export(_ asset: FilmAsset, recipe: ExportRecipe, look: ColorLook? = nil,
                    roll: RollDensityReference? = nil) async throws -> [Raster] {
            let tags = ExportMetadata(title: "Test", rating: 3, colorLabel: 1, caption: "Caption")
            let saved = try await pipeline.export(asset: asset, colorLook: look, rollDensityReference: roll,
                                                  to: mac, recipe: recipe, metadata: tags)
            var request = RenderRequest(source: scan, adjustments: asset.adjustments, analysis: asset.filmAnalysis)
            request.sourceCrop = asset.sourceCrop
            request.colorLook = look?.cube
            request.rollReference = roll
            let written = try PortableTIFF().export(request, to: cpu, recipe: recipe, metadata: tags, sourceURL: asset.url)
            #expect(saved && written)
            return try [read(mac), read(cpu)]
        }

        let originals = try await export(photo, recipe: master)
        for (engine, raster) in zip(["Metal", "portable"], originals) {
            try #require(raster.width == width && raster.height == height)
            for c in 0..<3 {
                let xs = (0..<width).map { density($0, c) }
                let ys = (0..<width).map { raster.channel($0, c) }
                let mean = ys.reduce(0, +) / Double(width)
                let numerator = zip(xs, ys).reduce(0.0) { $0 + ($1.0 - 0.5) * ($1.1 - mean) }
                let slope = numerator / xs.reduce(0.0) { $0 + ($1 - 0.5) * ($1 - 0.5) }
                let offset = mean - 0.5 * slope
                let residual = zip(xs, ys).map { abs($1 - (offset + slope * $0)) }.max()!
                print("Flat \(engine) channel \(c) slope \(slope), offset \(offset), max residual \(residual)")
                #expect(abs(slope - 0.75) <= 0.75 * 0.005 && abs(offset - 0.10) <= 0.10 * 0.005)
                #expect(residual < 0.001)
                #expect(abs(ys.min()! - 0.025) < 0.001 && abs(ys.max()! - 0.925) < 0.001)
            }
        }
        let errors = (0..<(width * height)).map { ColorScience.deltaE2000(originals[0].lab($0), originals[1].lab($0)) }.sorted()
        let mean = errors.reduce(0, +) / Double(errors.count), p99 = errors[errors.count * 99 / 100]
        print("Flat wedge ΔE00 mean \(mean), p99 \(p99)")
        #expect(mean <= 1 && p99 <= 3)

        let cube = try CubeLUT(title: "Test", size: 2, values: Array(repeating: base, count: 8))
        let look = ColorLook(name: "Test", sourceFilename: "test.cube", cube: cube)
        let edits: [(String, (inout FilmAdjustments) -> Void)] = [
            ("white balance", { $0.neutralWhiteBalance = .init(point: .center, sampledColor: base, gains: .init(red: 2, green: 1, blue: 0.7)) }),
            ("temperature", { $0.temperature = 1200; $0.tint = 40 }),
            ("tone", { $0.exposure = 2; $0.contrast = 0.5; $0.saturation = -1 }),
            ("levels", { $0.blacks = -0.2; $0.whites = 0.2; $0.highlights = -0.5; $0.shadows = 0.5 }),
            ("roll-off", { $0.highlightRollOff = 0.8; $0.shadowRollOff = 0.9 }),
            ("paper", { $0.gamma = 2; $0.paperResponse = .contrasty }),
            ("curve", { $0.toneCurve = .init(master: [.init(0, 0), .init(0.5, 0.9), .init(1, 1)]) }),
            ("mixer", { $0.colorMixer = [.init(hue: 0.7, saturation: 1)] }),
            ("grading", { $0.colorGrading = .init(shadows: .init(hueDegrees: 210, amount: 1)) }),
            ("LUT", { $0.colorLookID = look.id }),
            ("missing LUT", { $0.colorLookID = UUID() }),
            ("mask", { $0.localAdjustments = [.init(tone: .init(exposure: 2))] }),
            ("toning", { $0.monochrome = .init(filter: .red, toning: .sepia) }),
            ("skin", { $0.skinProtection = 1 }),
            ("noise", { $0.chromaNoiseReduction = 1 }),
            ("legacy", { $0.negativeConversionMethod = .adaptiveLegacy })
        ]
        for (label, change) in edits {
            var edited = photo
            change(&edited.adjustments)
            let output = try await export(edited, recipe: master, look: label == "LUT" ? look : nil)
            #expect(output.elementsEqual(originals), "\(label)")
        }
        var options = master
        options.sharpening = .init()
        let sharpened = try await export(photo, recipe: options)
        #expect(sharpened.elementsEqual(originals))
        options = master
        options.frame = .init()
        options.embedsMetadata = true
        let framed = try await export(photo, recipe: options)
        #expect(framed.elementsEqual(originals))
        options = master
        options.colorSpace = .adobeRGB1998
        options.grayscale = true
        let reencoded = try await export(photo, recipe: options)
        #expect(reencoded.elementsEqual(originals))

        var strip = photo
        strip.sourceCrop = .init(x: 0.2, y: 0, width: 0.6, height: 1)
        let frames = try await export(strip, recipe: master)
        #expect(frames.allSatisfy { $0.width < width && $0.channel(0, 0) > 0.15 })
        var rotated = photo
        rotated.adjustments.rotationQuarterTurns = 1
        let turns = try await export(rotated, recipe: master)
        #expect(turns.allSatisfy { $0.width == height && $0.height == width })
        var straightened = photo
        straightened.adjustments.straightenDegrees = 4
        let level = try await export(straightened, recipe: master)
        #expect(zip(level, originals).allSatisfy { $0.values != $1.values })
        var cropped = photo
        cropped.adjustments.crop = FrameCrop(rect: .init(x: 0.25, y: 0, width: 0.5, height: 1))
        let crops = try await export(cropped, recipe: master)
        #expect(crops.allSatisfy { $0.width < width && $0.values[0] > 10000 })
        var repaired = photo
        repaired.adjustments.healSpots = [.init(points: [.center], radius: 0.12, source: .init(x: 0.2, y: 0.5), mode: .clone)]
        let repairs = try await export(repaired, recipe: master)
        #expect(zip(repairs, originals).allSatisfy { $0.values != $1.values })
        repaired.adjustments.pausedSections = [.dust]
        let paused = try await export(repaired, recipe: master)
        #expect(paused.elementsEqual(originals))

        var calibrated = photo
        calibrated.adjustments.densityCalibration = .init(crosstalkMatrix: .identity, channelSlope: .init(red: 1.25, green: 1, blue: 1))
        let chart = try await export(calibrated, recipe: master)
        #expect(chart.allSatisfy { abs($0.channel(60, 0) - 0.55) < 0.001 })
        let reference = RGBValue(red: 0.78, green: 0.6, blue: 0.48)
        calibrated.adjustments.densityCalibration = .init(filmBase: .init(linearRGB: reference))
        let manual = try await export(calibrated, recipe: master)
        #expect(manual.allSatisfy { $0.channel(60, 0) > 0.48 })
        var borderless = photo
        borderless.filmAnalysis?.densityStatistics?.filmBaseSource = .frameHighlight
        borderless.filmAnalysis?.densityStatistics?.apertureHighlightLinear = base
        borderless.filmAnalysis?.densityStatistics?.maximumDensityBaseLinear = reference
        let roll = RollDensityReference(filmBaseLinear: reference, contributingFrameCount: 3, sourceFlatFieldRevision: nil)
        let shared = try await export(borderless, recipe: master, roll: roll)
        #expect(shared.elementsEqual(manual))

        // WIC's post-compression directory writer, with catalogue XMP off.
        let tagged = try XMP.embed(Data(), at: cpu, kind: 1, exif: Data(), fields: [(270, master.imageDescription)])
        #expect(tagged)
        #expect(try read(cpu) == shared[1])

        // A bad density measurement must never fall back to a normal picture.
        var bad = photo
        bad.filmAnalysis?.densityStatistics?.maximumDensityLinear = base
        await #expect(throws: ImagePipelineError.self) {
            _ = try await pipeline.export(asset: bad, to: mac, recipe: master)
        }
        let invalid = RenderRequest(source: scan, adjustments: bad.adjustments, analysis: bad.filmAnalysis)
        #expect(throws: RenderError.invalidSettings) {
            _ = try PortableTIFF().export(invalid, to: cpu, recipe: master, metadata: nil, sourceURL: photo.url)
        }
    }
}
