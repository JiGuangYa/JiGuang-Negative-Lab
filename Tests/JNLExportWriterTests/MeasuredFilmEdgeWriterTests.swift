import CoreImage
import Foundation
import ImageIO
import JNLCore
import JNLRender
import JNLStudioBridge
import Testing
@testable import JNLApp
@testable import JNLStudio

@Suite(.serialized)
struct MeasuredFilmEdgeWriterTests {
    private struct Decoder: ScanDecoder {
        let image: LinearImage
        func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
            DecodedScan(image, metadata: ImageMetadata(pixelWidth: image.width, pixelHeight: image.height))
        }
    }

    private func write(_ image: LinearImage, to file: URL) throws {
        let linear = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        let scan = CIImage(bitmapData: image.pixels.withUnsafeBytes { Data($0) }, bytesPerRow: image.width * 16,
                           size: CGSize(width: image.width, height: image.height), format: .RGBAf, colorSpace: linear)
        try CIContext(options: [.workingColorSpace: linear]).writeTIFFRepresentation(
            of: scan, to: file, format: .RGBA16, colorSpace: linear, options: [:])
    }

    private func read(_ url: URL, size: FilmEdgePixelSize) throws -> [ColorScience.Lab] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        try #require(image.width == size.width && image.height == size.height && image.bitsPerComponent == 16)
        let linear = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        let info = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 16,
                                            bytesPerRow: image.width * 8, space: linear, bitmapInfo: info))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        return (0..<image.width * image.height).map { i in
            func c(_ n: Int) -> Double { Double(bytes[i * 4 + n]) / 65535 }
            return ColorScience.lab(fromLinearSRGB: .init(red: c(0), green: c(1), blue: c(2)))
        }
    }

    @Test func bothDecodersAndFinishedTIFFs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pipeline = ImagePipeline()
        let file = root.appendingPathComponent("picture.tif")
        let image = try LinearImage(width: 240, height: 160, pixels: (0..<240 * 160).map { i in
            let x = Float(i % 240) / 240, y = Float(i / 240) / 160
            return SIMD4<Float>(0.2 + 0.4 * x, 0.1 + 0.25 * y, 0.12 + 0.1 * x, 1)
        })
        try write(image, to: file)
        let engine = PortableEngine(decoder: Decoder(image: image), encoder: PortableTIFF())
        var analysis = FilmAnalysis.fallback
        analysis.manualAperture = .wholeFrame
        let recipe = ExportRecipe(format: .tiff, bitDepth: .sixteen, embedsMetadata: false)
        for (gate, turned, turns) in [(EdgeScan.Gate.half, true, 1), (.panorama, false, 2), (.sixSeven, true, 3)] {
            let scan = EdgeScan(gate, turned: turned)
            let source = try LinearImage(width: scan.width, height: scan.height, rgba: scan.rgba, rowOrder: .topToBottom)
            let negative = FilmAsset(url: root.appendingPathComponent("\(gate).tif"), isConverted: true)
            try write(source, to: negative.url)
            let reader = PortableEngine(decoder: Decoder(image: source), encoder: PortableTIFF())
            let format: FilmEdgeFormat = gate.sizes.holes == 0 ? .unperforated120 : .perforated35
            let cpu = try await reader.measureFilmEdgeSource(for: negative, aperture: scan.aperture, format: format)
            print("Portable measured \(gate), \(scan.width)×\(scan.height)")
            let mac = try await pipeline.measureFilmEdgeSource(for: negative, aperture: scan.aperture, format: format)
            print("Core Image measured \(gate), \(scan.width)×\(scan.height)")
            #expect(mac.snapshot.corners == cpu.snapshot.corners && mac.snapshot.filmBounds == cpu.snapshot.filmBounds)
            for (a, b) in zip(mac.snapshot.matte?.holes ?? [], cpu.snapshot.matte?.holes ?? []) {
                #expect(abs(a.center.x - b.center.x) * Double(scan.width) < 0.25)
                #expect(abs(a.center.y - b.center.y) * Double(scan.height) < 0.25)
            }
            for edge in [mac, cpu] {
                #expect(edge.reliable)
                #expect(edge.snapshot.matte?.holes.count ?? 0 == gate.sizes.holes * 2)
                #expect(abs(edge.snapshot.corners[0].y - scan.aperture.y) * Double(scan.height) < 1.1)
            }
            try FileManager.default.removeItem(at: negative.url)
            let snapshot = try JSONDecoder().decode(FilmEdgeSourceSnapshot.self, from: JSONEncoder().encode(mac.snapshot))
            var asset = FilmAsset(url: file, isConverted: true, filmAnalysis: analysis)
            asset.adjustments.setFilmEdgeChoice(.roll)
            asset.adjustments.rotationQuarterTurns = turns
            asset.adjustments.isHorizontallyFlipped = true
            asset.adjustments.crop = FrameCrop(rect: .init(x: 0.125, y: 0.125, width: 0.75, height: 0.75))
            let output = asset
            let gpuFile = root.appendingPathComponent("\(gate)-gpu.tif")
            let cpuFile = root.appendingPathComponent("\(gate)-cpu.tif")
            try Data().write(to: cpuFile)
            let picture = turns % 2 == 0 ? FilmEdgePixelSize(width: 180, height: 120) : FilmEdgePixelSize(width: 120, height: 180)
            let mount = try #require(FilmEdgeMount(snapshot, for: asset.adjustments, isNegative: true, picture: picture))
            try await FilmEdgeRenderContext.$source.withValue(snapshot) {
                _ = try await pipeline.export(asset: output, to: gpuFile, recipe: recipe, metadata: nil)
                _ = try await engine.export(asset: output, colorLook: nil, flatFieldProfile: nil, rollDensityReference: nil,
                                            to: cpuFile, recipe: recipe, metadata: nil)
                let gpu = try await pipeline.variant(for: output, sourceDimension: 320, maxDimension: 480)
                let cpu = try await engine.variant(for: output, colorLook: nil, flatFieldProfile: nil,
                                                   rollDensityReference: nil, sourceDimension: 320, maxDimension: 480)
                for (w, h) in [(gpu.width, gpu.height), (cpu.width, cpu.height)] {
                    #expect(w == mount.canvas.width && h == mount.canvas.height)
                }
            }
            let a = try read(gpuFile, size: mount.canvas), b = try read(cpuFile, size: mount.canvas)
            let errors = zip(a, b).map { ColorScience.deltaE2000($0, $1) }.sorted()
            let mean = errors.reduce(0, +) / Double(errors.count), p99 = errors[errors.count * 99 / 100]
            print("Mounted \(gate) \(mount.canvas.width)×\(mount.canvas.height), ΔE00 mean \(mean), p99 \(p99)")
            #expect(mean <= 1 && p99 <= 3)
            if let directory = ProcessInfo.processInfo.environment["JNL_FILM_EDGE_SAMPLES"] {
                let samples = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
                for file in [gpuFile, cpuFile] {
                    try Data(contentsOf: file).write(to: samples.appendingPathComponent(file.lastPathComponent))
                }
                try JSONEncoder().encode(snapshot).write(to: samples.appendingPathComponent("\(gate).json"))
            }
        }
    }
}
