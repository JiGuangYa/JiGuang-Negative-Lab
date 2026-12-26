import Foundation
import JNLCore
import Testing
@testable import JNLRender

/// The stored temperature runs against the slider, so a preset can easily do
/// the opposite of what it says. This looks at what it does to a grey.
struct PresetWarmthTests {
    /// Red minus blue and red minus green of a grey picture, in steps of 255.
    private func cast(_ adjustments: FilmAdjustments) throws -> (warmth: Int, magenta: Int) {
        let pixels = [SIMD4<Float>](repeating: SIMD4(0.2, 0.2, 0.2, 1), count: 32 * 32)
        let picture = try Renderer.render(RenderRequest(
            source: LinearImage(width: 32, height: 32, pixels: pixels), adjustments: adjustments, isConverted: false,
            analysis: .fallback, target: .preview(longEdge: 32)
        )).image
        let at = (picture.height / 2 * picture.width + picture.width / 2) * 4
        let red = Int(picture.data[at]), green = Int(picture.data[at + 1]), blue = Int(picture.data[at + 2])
        return (red - blue, red - green)
    }

    @Test func presetsLookTheWayTheyAreDescribed() throws {
        let presets = try DevelopmentPresetCatalog.builtIn.map { try cast($0.adjustments) }
        #expect(presets[0].warmth >= 5 && presets[2].warmth >= 5)
        #expect(presets[1] == (0, 0) && presets[3].warmth >= 0 && presets[4] == (0, 0))
        // Every new photo starts with the first one.
        #expect(try cast(FilmAdjustments()) == presets[0])
        #expect(WhiteBalanceScale.flipped(FilmAdjustments().temperature) == 400 && WhiteBalanceScale.flipped(FilmAdjustments().tint) == 5)
    }

    @Test(arguments: [("kodak-gold-200", 5...12), ("kodak-colorplus-200", 5...12), ("kodak-portra-160", 3...10),
                      ("kodak-portra-400", 4...11), ("kodak-ultramax-400", 3...10), ("fujicolor-c200", -6 ... -1),
                      ("fujifilm-superia-400", -6 ... -1), ("cinestill-800t", -12 ... -4), ("generic-color-negative", 0...0)])
    func filmsLookTheWayTheyAreDescribed(id: String, warmth: ClosedRange<Int>) throws {
        let film = try #require(FilmStockProfileCatalog.profile(id: id))
        #expect(try warmth.contains(cast(film.recommendedAdjustments).warmth))
    }

    @Test func aStoredPhotoKeepsItsOwnColour() throws {
        var old = FilmAdjustments()
        old.temperature = 200
        old.tint = 5
        let read = try JSONDecoder().decode(FilmAdjustments.self, from: JSONEncoder().encode(old))
        #expect(read.temperature == 200 && read.tint == 5 && read == old)
        #expect(try cast(read).warmth < 0)
    }
}
