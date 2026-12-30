import Foundation
import JNLCore
import JNLRender
import JNLStudioBridge
import Testing
@testable import JNLStudio
#if os(macOS)
import CoreGraphics
import ImageIO
@testable import JNLApp
#elseif os(Windows)
import JNLWindowsCodecs
import JNLWindowsImage
#endif

@MainActor
private final class SequencePage: PagePrinter {
    let paper = PrinterPaper(width: 210, height: 297)
    var page: (PrintRaster, PrintRect)?
    var finished = false
    func print(_ picture: PrintRaster, in rect: PrintRect) async throws {
        #expect(page == nil)
        page = (picture, rect)
    }
    func finish() async throws { finished = true }
    func cancel() { Issue.record("Printer refused the composed picture") }
}

@Suite(.serialized) @MainActor
struct FrameSequencePixelTests {
    /// A fine one-pixel grating and different colours at top and bottom
    /// expose both thumbnail substitution and upside-down or exchanged tiles.
    private func original(_ url: URL) throws -> Data {
        var rgba = [UInt8]()
        for y in 0..<600 {
            for x in 0..<1200 {
                let stripe: UInt8 = x.isMultiple(of: 2) ? 75 : 190
                rgba += [stripe, y < 300 ? 190 : 80, x < 400 ? 155 : 90, 255]
            }
        }
        let image = try #require(PrintRaster(width: 1200, height: 600, rgba: rgba))
        let data = try PrintFile.tiff(image, pixelsPerInch: 300)
        try data.write(to: url)
        return data
    }

    /// Decode the actual on-disk file using the system codec and its ICC
    /// conversion. No sequence buffer or thumbnail is used by this reader.
    private func decode(_ file: URL, bits: Int) throws -> PrintRaster {
        let data = try Data(contentsOf: file)
        #expect(data.range(of: Data("PRIVATE-FRAME".utf8)) == nil)
        #expect(data.range(of: Data("xmpmeta".utf8)) == nil)
        #if os(macOS)
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.bitsPerComponent == bits && image.colorSpace?.model == .rgb)
        let width = image.width, height = image.height
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let start = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let bytes = Array(UnsafeBufferPointer(start: start, count: width * height * 4))
        #elseif os(Windows)
        let (image, _) = try WindowsImageDecoder.decode(url: file, maxDimension: nil)
        let width = image.width, height = image.height
        var bytes: [UInt8] = []
        for p in image.pixels {
            for i in 0..<3 { bytes.append(UInt8(clamping: Int((RGBColor.encode(p[i]) * 255).rounded()))) }
            bytes.append(255)
        }
        #endif
        return try #require(PrintRaster(width: width, height: height, rgba: bytes))
    }

    private func difference(_ whole: PrintRaster, _ frame: PrintRaster, x: Int = 0, y: Int = 0) -> Double {
        guard frame.width + x <= whole.width, frame.height + y <= whole.height else { return .infinity }
        var total = 0
        for j in 0..<frame.height {
            for i in 0..<(4 * frame.width) where i % 4 != 3 {
                total += abs(Int(whole.rgba[((j + y) * whole.width + x) * 4 + i]) - Int(frame.rgba[j * frame.width * 4 + i]))
            }
        }
        return Double(total) / Double(frame.width * frame.height * 3)
    }

    @Test func systemCodecsAndPrintReceiveTheSameFullFrameSequence() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("PRIVATE-FRAME.tif")
        let untouched = try original(url)
        let printer = SequencePage()
        let platform = WebPlatform(environment: [:], root: root, defaults: UserDefaults(suiteName: root.lastPathComponent)!,
            choose: { _ in [root] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
        defer { platform.defaults.removePersistentDomain(forName: root.lastPathComponent) }
        platform.startPrinting = { count in
            #expect(count == 1)
            return printer
        }
        let store = LibraryStore(platform: platform) {
            #if os(macOS)
            CoreImageStudioEngine()
            #elseif os(Windows)
            PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: "sequence"))
            #endif
        }
        await store.startup?.value
        store.thumbnailsOnDemand = true
        var frames = (0..<3).map { FilmAsset(url: url, filename: "\($0).tif") }
        for i in frames.indices {
            frames[i].isSlide = true
            frames[i].title = "PRIVATE-FRAME"
            frames[i].adjustments = .neutral
        }
        frames[0].sourceCrop = NormalizedRect(x: 0, y: 0, width: 1.0 / 3, height: 1)
        frames[1].sourceCrop = NormalizedRect(x: 1.0 / 3, y: 0, width: 2.0 / 3, height: 1)
        frames[1].adjustments.rotationQuarterTurns = 1
        frames[1].adjustments.crop = FrameCrop(rect: NormalizedRect(x: 0, y: 0.125, width: 1, height: 0.75))
        frames[2].adjustments.exposure = -0.35
        store.rolls = [FilmRoll(name: "PRIVATE-FRAME", sourceFolder: root, assets: frames)]
        await store.selectSection(.allPhotos)
        store.selectAllVisible()
        await store.awaitPreview()

        func prepare(_ settings: FrameSequenceSettings) async throws -> FrameSequenceSession {
            await store.beginFrameSequence()?.value
            for index in [2, 1, 0] {
                let id = frames[index].id
                for _ in 0..<2 { store.moveSequenceFrame(id, earlier: true) }
            }
            store.changeSequence(settings)
            let draft = try #require(store.photoPrint?.sequence)
            try #require(draft.problem == nil, "\(draft.problem?.text ?? "")")
            try #require(draft.order == frames.map(\.id))
            return draft
        }

        let settings = FrameSequenceSettings(gap: 10, background: .warmWhite, format: .tiff, colorSpace: .displayP3)
        let draft = try await prepare(settings)
        let preview = try await store.sequencePreview(token: draft.token, revision: draft.revision, maxDimension: 580)
        #expect(preview.width == 580 && preview.height == 150)
        store.exportSequence()
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.last)
        try #require(job.status == .completed, "\(job.failureMessage ?? "")")
        let tiff = try decode(job.destinationURL, bits: 16)
        try #require(tiff.width == 2320 && tiff.height == 600)
        #if os(Windows)
        #expect(try Data(contentsOf: job.destinationURL).range(of: ICCProfile.data(for: .displayP3)) != nil)
        #endif
        let background = tiff.color(420, 20)
        #expect(abs(background.red * 255 - 247) <= 2 && abs(background.green * 255 - 242) <= 2 && abs(background.blue * 255 - 233) <= 2)
        #expect(abs(tiff.color(1160, 100).red - tiff.color(1161, 100).red) > 0.25)
        var differences: [Double] = []
        for (index, x) in [0, 460, 1120].enumerated() {
            let file = root.appendingPathComponent("\(index)-single.tif")
            try Data().write(to: file)
            _ = try await store.exportPipeline.export(asset: frames[index], colorLook: nil, flatFieldProfile: nil,
                rollDensityReference: nil, to: file, recipe: settings.recipe, metadata: nil)
            let reference = try decode(file, bits: 16)
            #expect(reference.width == [400, 600, 1200][index] && reference.height == 600)
            differences.append(difference(tiff, reference, x: x))
        }
        print("Sequence TIFF 2320x600 singles at 0,460,1120 mean absolute RGB8 differences \(differences), gap \(background)")
        #expect(differences.allSatisfy { $0 < 1.0 })

        _ = try await prepare(settings)
        await store.printSequence(margin: 10)?.value
        let (page, rect) = try #require(printer.page)
        try #require(printer.finished && page.width == 600 && page.height == 2320)
        let delta = difference(page, tiff.turned())
        print("Sequence print \(page.width)x\(page.height) rect mm \(rect), mean absolute RGB8 difference \(delta)")
        #expect(delta < 2 && abs(rect.height - 277) < 0.01 && abs(rect.width / rect.height - 600.0 / 2320) < 0.00001)

        let column = try await prepare(.init(vertical: true, gap: 0, longEdge: 900, format: .jpeg, colorSpace: .adobeRGB1998))
        store.exportSequence()
        await store.exportQueueTask?.value
        let second = try #require(store.exportJobs.last)
        try #require(second.status == .completed && second.id != job.id, "\(second.failureMessage ?? "")")
        let jpeg = try decode(second.destinationURL, bits: 8)
        print("Sequence JPEG \(jpeg.width)x\(jpeg.height), vertical, no gap")
        #expect(jpeg.height == 900 && jpeg.width == 300 && column.layout?.height == jpeg.height)
        #expect(jpeg.color(40, 30).green > jpeg.color(40, 420).green + 0.2)
        #expect(try Data(contentsOf: url) == untouched)
        #expect(store.selectedAssets.allSatisfy { $0.lastExport == nil })
    }
}
