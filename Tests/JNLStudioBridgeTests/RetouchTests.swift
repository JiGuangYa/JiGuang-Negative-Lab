import Foundation
import JNLCore
import JNLRender
@testable import JNLStudio
@testable import JNLStudioBridge
import Testing
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

@Suite("Files for another program")
struct RetouchTests {
    @MainActor
    @Test func theHostChoosesAndStartsTheProgram() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store, program = URL(fileURLWithPath: "/tmp/Paint.exe")
        var started: [(files: [URL], program: URL)] = [], kinds: [String] = []
        session.platform.startProgram = { started.append(($0, $1)) }
        session.platform.choosePanel = { panel in
            kinds.append(panel.webPicker.kind)
            return [program]
        }
        #expect(session.bridge.snapshot().preferences.editor == nil)
        try await session.send("command", ["type": "chooseEditor"])
        #expect(kinds == ["editor"] && store.externalEditor == program && session.bridge.snapshot().preferences.editor == "Paint")

        await store.selectSection(.allPhotos)
        await store.awaitPreview()
        let id = try #require(store.selectedAssetID)
        store.mutateAsset(id) { $0.markDeveloped() }
        // The test program has to be there for the store.
        store.externalEditor = FileManager.default.temporaryDirectory
        try await session.send("command", ["type": "externalEdit"])
        for _ in 0..<2000 where started.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let file = try #require(started.first?.files.first)
        defer { try? FileManager.default.removeItem(at: file) }
        let photo = try #require(store.rolls.flatMap(\.assets).first { $0.isRetouched })
        #expect(photo.url == file && photo.retouchedFrom == id && photo.isSlide == true && file.pathExtension == "tif")
        // Half a file system away from the picture: a plain little-endian TIFF.
        #expect(try Data(contentsOf: file).prefix(4) == Data([0x49, 0x49, 42, 0]))
    }

    #if canImport(ImageIO)
    /// Out as Adobe RGB, in as a finished positive: a gradient comes back
    /// within one of 256 levels.
    @Test func aGradientSurvivesTheRoundTrip() throws {
        let width = 256, height = 48
        let pixels = (0..<width * height).map { i -> SIMD4<Float> in
            let x = Float(i % width) / Float(width - 1), light = x * x
            let hue: SIMD3<Float> = [[1, 1, 1], [1, 0.5, 0.25], [0.3, 0.8, 0.5]][i / width / 16]
            return SIMD4(hue * light, 1)
        }
        func positive(_ image: LinearImage) -> RenderRequest {
            var request = RenderRequest(source: image, isConverted: false)
            request.isSlide = true
            request.adjustments = .neutral
            return request
        }
        func file(_ image: LinearImage, _ recipe: ExportRecipe) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tif")
            try Data().write(to: url)
            var request = positive(image)
            request.target = .export(recipe)
            _ = try PortableTIFF().encode(to: url, recipe: recipe, metadata: nil) { consume in
                try Renderer.streamExport(request, tileRows: 64, consume)
            }
            return url
        }
        func read(_ url: URL, _ space: CFString) throws -> [Float] {
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == width && image.height == height && image.bitsPerComponent == 16)
            var values = [Float](repeating: 0, count: width * height * 4)
            let format = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            try values.withUnsafeMutableBytes { raw in
                let context = try #require(CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 32,
                    bytesPerRow: width * 16, space: CGColorSpace(name: space)!, bitmapInfo: format))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return values
        }
        let scan = try LinearImage(width: width, height: height, pixels: pixels)
        let handedOver = try file(scan, LibraryStore.retouchRecipe)
        let linear = try read(handedOver, CGColorSpace.extendedLinearSRGB)
        let back = try LinearImage(width: width, height: height, pixels: (0..<width * height).map {
            SIMD4(linear[$0 * 4], linear[$0 * 4 + 1], linear[$0 * 4 + 2], 1)
        })
        let direct = ExportRecipe(format: .tiff, bitDepth: .sixteen)
        let before = try file(scan, direct), after = try file(back, direct)
        defer { for url in [handedOver, before, after] { try? FileManager.default.removeItem(at: url) } }
        let a = try read(before, CGColorSpace.sRGB), b = try read(after, CGColorSpace.sRGB)
        let worst = zip(a, b).map { abs($0 - $1) }.max() ?? 1
        #expect(worst * 255 <= 1, "\(worst * 255) levels")
        #expect(a.max() ?? 0 > 0.95)
    }
    #endif
}
