import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsImage
import Testing

struct FlatMasterCodecTests {
    @Test func wicKeepsTheTurnAndTheDensityCodesWhenAddingFilmDates() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WindowsServices/Fixtures/photo.jpg")
        let (scan, original) = try WindowsImageDecoder.decode(url: source, maxDimension: nil)
        try #require(original.sourceOrientation == 6 && scan.width == 64 && scan.height == 96)
        var analysis = FilmAnalysis.fallback
        analysis.aperture = .init(x: 0, y: 0, width: 1, height: 1)
        analysis.densityStatistics = .init(filmBaseLinear: .init(red: 1, green: 1, blue: 1),
            maximumDensityLinear: .init(red: 0.01, green: 0.01, blue: 0.01), apertureSampleCount: 1000, filmBaseSampleCount: 100)
        var request = RenderRequest(source: scan, adjustments: .init(preserveSprockets: false), analysis: analysis)
        request.adjustments.negativeConversionMethod = .adaptiveLegacy
        request.adjustments.isHorizontallyFlipped = true
        let tags = try JSONDecoder().decode(ExportMetadata.self, from: Data("""
            {"title":"Test","rating":4,"colorLabel":1,"caption":"Test caption",
             "record":{"exposedAt":"2004-05-01"},"creator":"Test signature"}
            """.utf8))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tif")
        defer { try? FileManager.default.removeItem(at: url) }
        for catalog in [true, false] {
            let recipe = ExportRecipe(embedsMetadata: catalog, picture: .flatMaster)
            let written = try WindowsImageEncoder.export(request, to: url, recipe: recipe, metadata: tags, sourceURL: source)
            try #require(written)
            let (image, output) = try WindowsImageDecoder.decode(url: url, maxDimension: nil)
            try #require(image.width == scan.width && image.height == scan.height)
            #expect(output.sourceOrientation == 1)
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: ICCProfile.flatDensity) != nil)
            let description = try #require(recipe.imageDescription)
            #expect(bytes.range(of: Data(description.utf8)) != nil)
            #expect(bytes.range(of: Data("Test signature".utf8)) != nil)
            #expect((bytes.range(of: Data("Test caption".utf8)) != nil) == catalog)
            #expect((bytes.range(of: Data("2021:01:02 13:44:56".utf8)) != nil) == catalog)
            #expect(ExportMetadata.scanTime(output.capturedAt) == (catalog ? "2004:05:01 12:00:00" : nil))
            // The decoder already applied the EXIF turn. Only the mirror remains.
            for (x, y) in [(0, 0), (63, 0), (0, 95), (63, 95)] {
                let input = scan.pixels[y * scan.width + scan.width - 1 - x]
                for c in 0..<3 {
                    let expected = 0.10 - 0.75 * log10(input[c]) / 2
                    #expect(abs(image.pixels[y * image.width + x][c] - expected) < 0.001)
                }
            }
        }
    }

    @Test func wicKeepsDensityCodesAndDescriptionWithoutCatalogMetadata() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-flat.tif")
        defer { try? FileManager.default.removeItem(at: url) }
        let base = RGBValue(red: 0.7, green: 0.6, blue: 0.5)
        let dense = RGBValue(red: 0.07, green: 0.06, blue: 0.05)
        let analysis = FilmAnalysis(
            aperture: .init(x: 0, y: 0, width: 1, height: 1), low: dense, high: base,
            channelGamma: .init(red: 1, green: 1, blue: 1), filmBase: .fallback, confidence: 1,
            apertureSampleCount: 1000, filmBaseSampleCount: 100,
            densityStatistics: .init(filmBaseLinear: base, maximumDensityLinear: dense,
                                     apertureSampleCount: 1000, filmBaseSampleCount: 100))
        let row: [SIMD4<Float>] = (0...120).map { (x: Int) in
            let value = Float(pow(10.0, Double(10 - x) / 100))
            return SIMD4<Float>(0.7 * value, 0.6 * value, 0.5 * value, 1)
        }
        let scan = try LinearImage(width: row.count, height: 32, pixels: Array(repeating: row, count: 32).flatMap { $0 })
        let request = RenderRequest(source: scan, adjustments: .init(preserveSprockets: false), analysis: analysis)
        let recipe = ExportRecipe(embedsMetadata: false, picture: .flatMaster)
        let written = try WindowsImageEncoder.export(request, to: url, recipe: recipe)
        try #require(written)
        let bytes = try Data(contentsOf: url)
        #expect(bytes.range(of: ICCProfile.flatDensity) != nil)
        let description = try #require(recipe.imageDescription)
        #expect(bytes.range(of: Data(description.utf8)) != nil)
        let (decoded, _) = try WindowsImageDecoder.decode(url: url, maxDimension: nil)
        try #require(decoded.width == row.count && decoded.height == 32)
        for x in row.indices {
            let expected = 0.10 + 0.75 * Float(x - 10) / 100
            for c in 0..<3 { #expect(abs(decoded.pixels[x][c] - expected) < 0.001) }
        }
    }
}
