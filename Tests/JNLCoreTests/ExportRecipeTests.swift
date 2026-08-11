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
}
