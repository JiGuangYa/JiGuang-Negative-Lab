import Foundation
import JNLCore
import Testing

@Suite("JNLCore export recipes")
struct ExportRecipeTests {
    @Test("Archival TIFF preserves 16-bit Display P3 output")
    func archivalTIFFIsStable() {
        let recipe = ExportRecipe.archivalTIFF.normalized
        #expect(recipe.format == .tiff)
        #expect(recipe.bitDepth == .sixteen)
        #expect(recipe.colorSpace == .displayP3)
        #expect(recipe.fileExtension == "tif")
    }

    @Test("JPEG recipes normalize unsupported and unsafe values")
    func jpegNormalization() {
        let recipe = ExportRecipe(
            format: .jpeg,
            bitDepth: .sixteen,
            colorSpace: .adobeRGB1998,
            jpegQuality: .infinity,
            filenameSuffix: "  -JNL/非法:*?  "
        ).normalized

        #expect(recipe.bitDepth == .eight)
        #expect(recipe.jpegQuality == 0.95)
        #expect(recipe.filenameSuffix == "-JNL非法")
        #expect(recipe.fileExtension == "jpg")
    }

    @Test("Recipes survive a queue-compatible JSON round trip")
    func JSONRoundTrip() throws {
        let source = ExportRecipe(
            format: .tiff,
            bitDepth: .sixteen,
            colorSpace: .adobeRGB1998,
            jpegQuality: 0.9,
            filenameSuffix: "-暗房"
        )
        let decoded = try JSONDecoder().decode(
            ExportRecipe.self,
            from: JSONEncoder().encode(source)
        )
        #expect(decoded == source)
    }

    @Test("Long-edge limits clamp, never enlarge and decode from older queues")
    func longEdgeLimits() throws {
        #expect(ExportRecipe(maxLongEdge: 10).normalized.maxLongEdge == 256)
        #expect(ExportRecipe(maxLongEdge: 99_999).normalized.maxLongEdge == 30_000)
        #expect(ExportRecipe(maxLongEdge: nil).downscaleFactor(width: 6_000, height: 4_000) == 1)

        let sharing = ExportRecipe(maxLongEdge: 2_048)
        #expect(sharing.downscaleFactor(width: 6_144, height: 4_096) == 2_048.0 / 6_144.0)
        #expect(sharing.downscaleFactor(width: 1_200, height: 800) == 1)

        let legacy = Data(#"{"format":"jpeg","bitDepth":8,"colorSpace":"sRGB","jpegQuality":0.9,"filenameSuffix":"-JNL"}"#.utf8)
        let decoded = try JSONDecoder().decode(ExportRecipe.self, from: legacy)
        #expect(decoded.maxLongEdge == nil)
        #expect(decoded.jpegQuality == 0.9)

        let roundTrip = try JSONDecoder().decode(ExportRecipe.self, from: JSONEncoder().encode(sharing))
        #expect(roundTrip == sharing)
    }
}
