import Foundation
import JNLCore
import JNLRender
@testable import JNLStudio
@testable import JNLStudioBridge
import Testing

@Suite("Print size in the files")
struct PrintSizeTests {
    private func file(_ recipe: ExportRecipe) throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data().write(to: file)
        let scan = try LinearImage(width: 600, height: 400, pixels: Array(repeating: SIMD4(0.2, 0.3, 0.4, 1), count: 240_000))
        var request = RenderRequest(source: scan, isConverted: false)
        request.target = .export(recipe)
        // The frame header of a real file, with the tags an encoder may add.
        let encoder = CompositeEncoder { width, height, _, _ in
            Data([0xff, 0xd8, 0xff, 0xe0, 0, 16]) + Data("JFIF\0".utf8) + Data([1, 2, 1, 0, 72, 0, 72, 0, 0])
                + Data([0xff, 0xc0, 0, 11, 8, UInt8(height >> 8), UInt8(height & 255), UInt8(width >> 8), UInt8(width & 255), 1, 1, 0x11, 0])
                + Data([0xff, 0xda, 0, 2, 0xff, 0xd9])
        }
        _ = try encoder.encode(to: file, recipe: recipe, metadata: ExportMetadata(title: "A", rating: 3, colorLabel: 0)) { consume in
            try Renderer.streamExport(request, tileRows: 64, consume)
        }
        return try Data(contentsOf: file)
    }

    @Test(arguments: [(100, 100, 400), (300, 150, 600)])
    func bothFormatsCarryTheResolution(_ wanted: Int, _ written: Int, _ width: Int) throws {
        let paper = ExportPrintSize(longSide: 4, shortSide: 3, unit: .inches, pixelsPerInch: wanted)
        let jpeg = [UInt8](try file(ExportRecipe(printSize: paper)))
        // One JFIF segment, right behind the start.
        #expect(Array(jpeg[2..<11]) == [0xff, 0xe0, 0, 16] + Array("JFIF\0".utf8))
        #expect(jpeg[13] == 1 && Int(jpeg[14]) << 8 + Int(jpeg[15]) == written && Int(jpeg[16]) << 8 + Int(jpeg[17]) == written)
        #expect(Data(jpeg).ranges(of: Data("JFIF\0".utf8)).count == 1)

        let tiff = [UInt8](try file(ExportRecipe(format: .tiff, bitDepth: .sixteen, printSize: paper)))
        func integer(_ offset: Int, _ length: Int) -> Int { (0..<length).reduce(0) { $0 | Int(tiff[offset + $1]) << (8 * $1) } }
        let directory = integer(4, 4), count = integer(directory, 2)
        let tags = (0..<count).map { directory + 2 + 12 * $0 }.map { (tag: integer($0, 2), value: integer($0 + 8, 4)) }
        #expect(tags.map(\.tag) == tags.map(\.tag).sorted())
        let values = Dictionary(uniqueKeysWithValues: tags)
        #expect(values[256] == width && values[296] == 2)
        for tag in [282, 283] {
            let place = try #require(values[tag])
            #expect(integer(place, 4) == written && integer(place + 4, 4) == 1)
        }
    }

    @Test func filesWithoutAPaperStayAsTheyWere() throws {
        let tiff = try file(ExportRecipe(format: .tiff, bitDepth: .sixteen))
        let directory = tiff[4..<8].reversed().reduce(0) { $0 << 8 | Int($1) }
        #expect(tiff[directory] == 12)
        let jpeg = try file(ExportRecipe())
        #expect(jpeg.ranges(of: Data("JFIF\0".utf8)).count == 1 && jpeg.range(of: Data([1, 2, 1, 0, 72, 0, 72])) != nil)
    }
}
