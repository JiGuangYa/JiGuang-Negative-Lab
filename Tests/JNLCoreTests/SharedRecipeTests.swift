import Foundation
import Testing
@testable import JNLCore
#if canImport(CoreImage)
import CoreImage
#endif

private func picture(_ code: QRCode, step: Int, paper: RGBValue = RGBValue(red: 1, green: 1, blue: 1)) -> PrintRaster {
    let edge = (code.size + 8) * step
    var raster = PrintRaster(width: edge, height: edge, color: paper)
    for y in 0..<code.size {
        for x in 0..<code.size where code[x, y] {
            raster.fill(PrintRect(x: Double((x + 4) * step), y: Double((y + 4) * step), width: Double(step), height: Double(step)),
                        RGBValue(red: 0, green: 0, blue: 0))
        }
    }
    return raster
}

private struct Pseudorandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ state >> 31
    }
}

@Suite("JNLCore QR codes")
struct QRCodeTests {
    /// Capacities of ISO/IEC 18004, level M, in bytes.
    @Test(arguments: [(1, 14), (2, 26), (7, 122), (10, 213), (20, 666), (32, 1538), (40, 2331)])
    func capacityFollowsTheStandard(version: Int, bytes: Int) throws {
        #expect(QRCode.byteCapacity(version) == bytes)
        #expect(try #require(QRCode(String(repeating: "a", count: bytes))).size == version * 4 + 17)
        #expect((QRCode(String(repeating: "a", count: bytes + 1))?.size ?? 0) != version * 4 + 17)
    }

    @Test func alignmentPatternsSitWhereTheStandardPutsThem() {
        #expect(QRCode.alignmentCenters(1).isEmpty)
        #expect(QRCode.alignmentCenters(2) == [6, 18])
        #expect(QRCode.alignmentCenters(7) == [6, 22, 38])
        #expect(QRCode.alignmentCenters(32) == [6, 34, 60, 86, 112, 138])
        #expect(QRCode.alignmentCenters(40) == [6, 30, 58, 86, 114, 142, 170])
    }

    #if canImport(CoreImage)
    /// The system reader is an independent judge of the encoder.
    @Test(arguments: [10, 60, 150, 300, 560, 900])
    func otherReadersUnderstandTheCode(length: Int) throws {
        var random = Pseudorandom(state: UInt64(length))
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let text = "jnl-recipe:v1:" + String((0..<length).map { _ in letters.randomElement(using: &random)! })
        let raster = picture(try #require(QRCode(text)), step: 6)
        let image = CIImage(bitmapData: Data(raster.rgba), bytesPerRow: raster.width * 4,
                            size: CGSize(width: raster.width, height: raster.height), format: .RGBA8,
                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                               options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        #expect(detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString } == [text])
    }
    #endif

    @Test(arguments: [(2, 1.0), (3, 1.0), (7, 1.0), (7, 0.63), (5, 1.7), (4, 0.81)])
    func readsItsOwnCodesInAnyScale(step: Int, scale: Double) throws {
        let text = "jnl-recipe:v1:" + String(repeating: "eyJlIjowLjI1", count: 14)
        let code = picture(try #require(QRCode(text)), step: step)
        let scaled = code.scaled(to: Int(Double(code.width) * scale), Int(Double(code.height) * scale))
        var page = PrintRaster(width: scaled.width + 311, height: scaled.height + 207, color: RGBValue(red: 0.4, green: 0.5, blue: 0.3))
        page.draw(scaled, x: 178, y: 93)
        #expect(QRReader.texts(in: page) == [text])
    }

    @Test func damagedCodewordsAreRepaired() throws {
        let text = "jnl-recipe:v1:" + String(repeating: "x9_-", count: 40)
        let code = try #require(QRCode(text))
        var modules = (0..<code.size * code.size).map { code[$0 % code.size, $0 / code.size] }
        #expect(QRCode.text(size: code.size, modules: modules) == text)
        // A stain in the middle.
        for y in 20..<28 { for x in 20..<28 { modules[y * code.size + x] = true } }
        #expect(QRCode.text(size: code.size, modules: modules) == text)
        for index in modules.indices where index % 3 == 0 { modules[index].toggle() }
        #expect(QRCode.text(size: code.size, modules: modules) == nil)
        #expect(QRCode.text(size: 22, modules: modules) == nil)
    }

    @Test func correctionRepairsHalfAsManyErrorsAsChecks() {
        let data = (0..<40).map { UInt8(truncatingIfNeeded: $0 * 37 + 5) }
        let block = data + GaloisField.remainder(data, GaloisField.generator(16))
        #expect(GaloisField.correct(block, checks: 16) == block)
        var broken = block
        for index in [0, 7, 13, 21, 39, 40, 49, 55] { broken[index] ^= UInt8(index * 3 + 1) }
        #expect(GaloisField.correct(broken, checks: 16) == block)
        broken[30] ^= 0x55
        #expect(GaloisField.correct(broken, checks: 16) != block)
    }

    @Test func picturesWithoutACodeAreRead() {
        var random = Pseudorandom(state: 3)
        let noise = PrintRaster(width: 300, height: 200, rgba: (0..<240_000).map { _ in UInt8.random(in: 0...255, using: &random) })
        #expect(QRReader.texts(in: noise!).isEmpty)
        #expect(QRReader.texts(in: PrintRaster(width: 1, height: 1, color: RGBValue(red: 0, green: 0, blue: 0))).isEmpty)
        #expect(QRReader.texts(in: PrintRaster(width: 90, height: 60, color: RGBValue(red: 0, green: 0, blue: 0))).isEmpty)
    }
}

@Suite("JNLCore shared recipes")
struct SharedRecipeTests {
    private static let rich = FilmAdjustments(
        exposure: 0.35, contrast: 0.12, highlights: -0.4, shadows: 0.25, whites: 0.1, blacks: -0.2, temperature: -240, tint: 12,
        saturation: 0.06, gamma: 0.9,
        colorGrading: ThreeWayColorGrading(shadows: .init(hueDegrees: 210, amount: 0.2), highlights: .init(hueDegrees: 45, amount: 0.15)),
        monochrome: MonochromeSettings(filter: .red, filterStrength: 0.8, toning: .selenium, toningStrength: 0.4, paperWarmth: 0.2)
    )

    @Test func travelsThroughAMessage() throws {
        let recipe = SharedRecipe(name: "偏青电影版 🎞", note: "适合阴天，曝光 +1", filmStock: "Kodak Portra 400",
                                  colorLookFilename: "Teal.cube", adjustments: Self.rich)
        #expect(recipe.link.hasPrefix("jnl-recipe:v1:") && recipe.link.count < 560)
        let message = "这个配方不错：\n\(recipe.link)，试试看！"
        #expect(try SharedRecipe(text: message) == recipe)
        #expect(recipe.adjustments == Self.rich.reusablePresetAdjustments)
        var card = Data([0xFF, 0xD8, 0xFF, 0xFE, 0, 90])
        card.append(Data(recipe.link.utf8))
        card.append(Data([0, 1, 2]))
        #expect(try SharedRecipe(file: card) == recipe)
    }

    @Test func builtInLooksFitASmallCode() throws {
        for preset in DevelopmentPresetCatalog.builtIn {
            let recipe = SharedRecipe(name: preset.name, filmStock: "Kodak Gold 200", adjustments: preset.adjustments)
            #expect(try SharedRecipe(text: recipe.link).adjustments == preset.adjustments.reusablePresetAdjustments)
            #expect(try #require(QRCode(recipe.link)).size <= 61)
        }
    }

    @Test func nothingOfTheFrameOrTheLibraryIsShared() {
        var private_ = Self.rich
        private_.rotationQuarterTurns = 1
        private_.healSpots = [HealSpot(points: [.center])]
        private_.densityCalibration = DensityCalibration()
        private_.colorLookID = UUID()
        private_.preserveSprockets = false
        private_.borderTone = .charcoal
        private_.exposure = 0.1 + 0.2
        let shared = SharedRecipe(name: "x", adjustments: private_).adjustments
        var expected = Self.rich.reusablePresetAdjustments
        expected.exposure = 0.3
        #expect(shared == expected)
    }

    @Test func foreignValuesStayInRange() throws {
        func recipe(_ json: String) throws -> SharedRecipe {
            try SharedRecipe(text: "jnl-recipe:v1:" + Data(json.utf8).base64EncodedString().replacingOccurrences(of: "=", with: ""))
        }
        let wild = try recipe(#"{"e":900,"t":-1e300,"g":0,"cg":[720,5,0,0,10,-3],"m":{"ts":7,"t":"sepia"},"n":"a\u0000\n  b","zz":1}"#)
        #expect(wild.adjustments.exposure == 2 && wild.adjustments.temperature == -2000 && wild.adjustments.gamma == 0.4)
        #expect(wild.adjustments.resolvedColorGrading.shadows == TonalColorAdjustment(hueDegrees: 360, amount: 1))
        #expect(wild.adjustments.resolvedColorGrading.highlights == .neutral)
        #expect(wild.adjustments.monochrome?.toningStrength == 1)
        #expect(wild.name == "a b")
        let plain = try recipe("{}")
        #expect(plain.name.isEmpty && plain.adjustments == FilmAdjustments.neutral.reusablePresetAdjustments)
        #expect(throws: SharedRecipeError.damaged) { try recipe(#"{"m":{"f":"infrared"}}"#) }
        #expect(throws: SharedRecipeError.damaged) { try recipe("[]") }
        #expect(throws: SharedRecipeError.newerVersion) { try SharedRecipe(text: "jnl-recipe:v2:e30") }
        #expect(throws: SharedRecipeError.damaged) { try SharedRecipe(text: "jnl-recipe:v:e30") }
        #expect(throws: SharedRecipeError.damaged) { try SharedRecipe(text: "jnl-recipe:") }
        #expect(throws: SharedRecipeError.notFound) { try SharedRecipe(text: "Kodak Portra 400") }
        // A broken recipe does not hide a good one.
        #expect(try SharedRecipe(text: "jnl-recipe:v1:@@ jnl-recipe:v1:e30").name.isEmpty)
    }

    @Test func legacyTonesKeepTheirModel() throws {
        var old = FilmAdjustments()
        old.toneModel = nil
        let recipe = try SharedRecipe(text: SharedRecipe(name: "旧", adjustments: old).link)
        #expect(recipe.adjustments.resolvedToneModel == .offsetLegacy)
    }

    @Test func chromaNoiseTravelsAndPastesWithTheGlobalLook() throws {
        var source = FilmAdjustments.neutral
        source.chromaNoiseReduction = 0.6
        let recipe = SharedRecipe(name: "彩噪", adjustments: source)
        #expect(abs(try SharedRecipe(text: recipe.link).adjustments.chromaNoiseReduction! - 0.6) < 0.0001)
        let pasted = FilmAdjustments.neutral.pasting(source, groups: .chromaNoiseReduction)
        #expect(pasted.chromaNoiseReduction == source.chromaNoiseReduction)
        #expect(AdjustmentSyncGroups.standard.contains(.chromaNoiseReduction))
    }

    @Test func longTextsAreCutBetweenCharacters() {
        let name = SharedRecipe(name: String(repeating: "长", count: 99), adjustments: .neutral).name
        #expect(name == String(repeating: "长", count: 40))
        #expect(SharedRecipe.clean("  a \n\t b  ", maximumBytes: 3) == "a b")
        #expect(SharedRecipe.clean("ab cd", maximumBytes: 3) == "ab")
    }

    private struct Blocks: TextRasterizer {
        func mask(_ text: String, size: Double, emphasized: Bool) -> TextMask? {
            let width = max(1, Int(Double(text.count) * size * 0.6)), height = max(1, Int(size))
            return TextMask(width: width, height: height, ascent: height * 4 / 5, coverage: Array(repeating: 200, count: width * height))
        }
    }

    @Test(arguments: [(1500, 1000), (1000, 1500), (40, 30)])
    func aSavedCardCanBeReadBack(width: Int, height: Int) throws {
        let recipe = SharedRecipe(name: "清晨", note: "长一点的说明文字", filmStock: "Kodak Portra 400", adjustments: Self.rich)
        var random = Pseudorandom(state: 11)
        var photo = PrintRaster(width: width, height: height, color: RGBValue(red: 0.3, green: 0.4, blue: 0.5))
        for _ in 0..<200 {
            photo.fill(PrintRect(x: .random(in: 0...Double(width), using: &random), y: .random(in: 0...Double(height), using: &random),
                                 width: 30, height: 12), RGBValue(red: 0, green: 0, blue: 0))
        }
        let text = RecipeCardText(name: recipe.name, film: recipe.filmStock, note: recipe.note,
                                  rows: (0..<9).map { .init(title: "曝光 \($0)", value: "+0.35") }, hint: "JNL")
        let card = RecipeCard.draw(picture: photo, code: try #require(QRCode(recipe.link)), text: text, typesetter: Blocks())
        #expect(card.width == RecipeCard.width)
        for share in [1, 0.6] {
            let sent = card.scaled(to: Int(Double(card.width) * share), Int(Double(card.height) * share))
            #expect(try SharedRecipe(text: #require(QRReader.texts(in: sent).first)) == recipe)
        }
    }
}
