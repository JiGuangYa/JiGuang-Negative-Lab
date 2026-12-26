import Foundation
import JNLCore
import Testing

@Suite("JNLCore export recipes")
struct ExportRecipeTests {
    @Test func flatMasterRecipeForcesArchivalTIFF() {
        let recipe = ExportRecipe(format: .jpeg, bitDepth: .eight, colorSpace: .sRGB,
                                  filenameSuffix: "-JNL", renderMode: .flatMaster).normalized
        #expect(recipe.renderMode == .flatMaster)
        #expect(recipe.format == .tiff && recipe.bitDepth == .sixteen)
        #expect(recipe.colorSpace == .sRGB)
        #expect(recipe.filenameSuffix == "-flat")
        #expect(recipe.sharpening == nil)
    }

    @Test func grayOnlyForNeutralPrints() throws {
        var recipe = ExportRecipe(colorSpace: .displayP3, grayscale: true)
        var edits = FilmAdjustments(preserveSprockets: false)
        func output(look: Bool = false) -> ExportRecipe {
            recipe.forOutput(edits, isConverted: true, hasColorLook: look)
        }
        #expect(output().grayscale == nil && output().colorSpace == .displayP3)
        edits.monochrome = MonochromeSettings(filter: .yellow, paperGrade: 4)
        #expect(output().grayscale == true && output().colorSpace == .sRGB)
        #expect(output(look: true).grayscale == nil)
        edits.monochrome?.toning = .sepia
        #expect(output().grayscale == nil)
        edits.monochrome?.toningStrength = 0
        #expect(output().grayscale == true)
        edits.monochrome?.paperWarmth = -0.1
        #expect(output().grayscale == nil)
        edits.monochrome?.paperWarmth = 0
        edits.preserveSprockets = true
        #expect(output().grayscale == nil)
        edits.preserveSprockets = false
        edits.pausedSections = [.monochrome]
        #expect(output().grayscale == nil)
        edits.pausedSections = nil
        recipe.frame = ExportFrame(matte: .warmWhite)
        #expect(output().grayscale == nil)
        recipe.frame = ExportFrame(matte: .white)
        #expect(output().grayscale == true)
        let old = try JSONEncoder().encode(ExportRecipe(grayscale: false))
        #expect(!String(decoding: old, as: UTF8.self).contains("grayscale"))
        #expect(try JSONDecoder().decode(ExportRecipe.self, from: old).grayscale == nil)
    }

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

    @Test("Filename templates substitute tokens and stay filename-safe")
    func filenameTemplates() {
        let values = [
            "name": "DSC_0042",
            "roll": "胶卷 03 / 东京",
            "stock": "Kodak Portra 400",
            "seq": "007",
            "date": "20261016",
            "rating": "4"
        ]
        #expect(ExportFilenameTemplate.render("{roll}-{seq}-{name}", values: values) == "胶卷 03 东京-007-DSC_0042")
        #expect(ExportFilenameTemplate.render("{stock}_{date}", values: values) == "Kodak Portra 400_20261016")
        // Unknown tokens stay visible; an empty result falls back to the name.
        #expect(ExportFilenameTemplate.render("{nme}-{seq}", values: values) == "{nme}-007")
        #expect(ExportFilenameTemplate.render("  ://  ", values: values) == "DSC_0042")
        #expect(ExportFilenameTemplate.render("{name}", values: ["name": " .. "]) == "JNL")
        #expect(ExportFilenameTemplate.sanitizedComponent("a:b*c?\"d\nE") == "a b c d E")
        #expect(ExportFilenameTemplate.sanitizedComponent(String(repeating: "x", count: 300)).count == 120)
        #expect(ExportFilenameTemplate.sanitizedComponent("CON.txt") == "_CON.txt")
        #expect(ExportFilenameTemplate.sanitizedComponent("LPT1.jpeg") == "_LPT1.jpeg")
    }

    @Test("Roll archive filename tokens are optional and filename-safe")
    func rollArchiveTokens() {
        #expect(ExportFilenameTemplate.tokens.map(\.key) == ["name", "title", "caption", "roll", "stock", "seq", "date", "rating", "camera", "iso", "frame", "shot", "sleeve", "developer", "push"])
        let values = ["camera": #"Leica / M6:"TTL"*?"#, "iso": "ISO400", "name": "DSC_42"]
        #expect(ExportFilenameTemplate.render("{camera}-{iso}_{name}", values: values) == "Leica M6 TTL-ISO400_DSC_42")
        let empty = ["camera": "", "iso": "", "name": "DSC_42"]
        #expect(ExportFilenameTemplate.render("{camera}{iso}", values: empty) == "DSC_42")
        #expect(ExportFilenameTemplate.render("{camera} {iso} {name}", values: empty) == "DSC_42")
    }

    @Test("Metadata embedding defaults on and templates normalize")
    func metadataAndTemplateDefaults() throws {
        #expect(ExportRecipe().resolvedEmbedsMetadata)
        #expect(!ExportRecipe(embedsMetadata: false).resolvedEmbedsMetadata)
        #expect(ExportRecipe(filenameTemplate: "   ").normalized.filenameTemplate == nil)
        #expect(ExportRecipe(filenameTemplate: " {name} ").normalized.filenameTemplate == "{name}")
        let legacy = Data(#"{"format":"tiff","bitDepth":16,"colorSpace":"displayP3","jpegQuality":1,"filenameSuffix":"-JNL"}"#.utf8)
        let decoded = try JSONDecoder().decode(ExportRecipe.self, from: legacy)
        #expect(decoded.embedsMetadata == nil && decoded.resolvedEmbedsMetadata)
        #expect(decoded.filenameTemplate == nil && decoded.sharpening == nil)

        // Quick presets change the encoding but keep naming and privacy choices.
        let custom = ExportRecipe(maxLongEdge: 2048, embedsMetadata: false, filenameTemplate: "{roll}-{seq}")
        let archival = custom.adoptingEncoding(of: .archivalTIFF)
        #expect(archival.format == .tiff && archival.bitDepth == .sixteen && archival.maxLongEdge == nil)
        #expect(archival.filenameTemplate == "{roll}-{seq}" && !archival.resolvedEmbedsMetadata)
        let sharp = ExportRecipe(sharpening: .init(target: .glossy, strength: .low))
        #expect(sharp.adoptingEncoding(of: .archivalTIFF).sharpening == sharp.sharpening)
        #expect(try JSONDecoder().decode(ExportRecipe.self, from: JSONEncoder().encode(sharp)) == sharp)
    }
}
