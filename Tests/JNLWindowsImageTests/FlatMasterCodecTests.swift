import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLWindowsImage
import Testing

struct FlatMasterCodecTests {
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
