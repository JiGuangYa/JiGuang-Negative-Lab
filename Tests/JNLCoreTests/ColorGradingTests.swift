import Foundation
import JNLCore
import Testing

@Suite("JNLCore color grading")
struct ColorGradingTests {
    @Test("Neutral three-way grading is pixel stable")
    func neutralIsStable() {
        let input = RGBValue(red: 0.18, green: 0.52, blue: 0.91)
        #expect(ThreeWayColorGrader.grade(input, grading: .neutral) == input)
    }

    @Test("Shadow and highlight wheels favor their tonal regions")
    func tonalWeightsFavorTheirRegions() {
        let shadows = ThreeWayColorGrading(
            shadows: TonalColorAdjustment(hueDegrees: 215, amount: 1)
        )
        let dark = RGBValue(red: 0.12, green: 0.12, blue: 0.12)
        let bright = RGBValue(red: 0.88, green: 0.88, blue: 0.88)
        let darkResult = ThreeWayColorGrader.grade(dark, grading: shadows)
        let brightResult = ThreeWayColorGrader.grade(bright, grading: shadows)

        let darkDelta = abs(darkResult.red - dark.red)
            + abs(darkResult.green - dark.green)
            + abs(darkResult.blue - dark.blue)
        let brightDelta = abs(brightResult.red - bright.red)
            + abs(brightResult.green - bright.green)
            + abs(brightResult.blue - bright.blue)
        #expect(darkDelta > brightDelta * 10)
    }

    @Test("Cube LUT parses identity data and trilinearly samples")
    func cubeIdentityRoundTrip() throws {
        let cube = try CubeLUT.parse(text: """
        TITLE "Identity 2"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 1 1 1
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """)
        let sampled = cube.sample(RGBValue(red: 0.25, green: 0.50, blue: 0.75))

        #expect(cube.title == "Identity 2")
        #expect(abs(sampled.red - 0.25) < 0.000_001)
        #expect(abs(sampled.green - 0.50) < 0.000_001)
        #expect(abs(sampled.blue - 0.75) < 0.000_001)
    }

    @Test("Cube LUT rejects incomplete sample grids")
    func cubeRejectsIncompleteGrid() {
        #expect(throws: CubeLUT.ParseError.self) {
            try CubeLUT.parse(text: """
            LUT_3D_SIZE 2
            0 0 0
            1 1 1
            """)
        }
    }

    @Test("Color look documents preserve the parsed grid")
    func colorLookDocumentRoundTrip() throws {
        let cube = try identityCube()
        let look = ColorLook(
            id: UUID(uuidString: "C0120000-0000-0000-0000-000000000001")!,
            name: "Identity",
            sourceFilename: "identity.cube",
            cube: cube,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let document = ColorLookDocument(looks: [look])
        let decoded = try JSONDecoder().decode(
            ColorLookDocument.self,
            from: JSONEncoder().encode(document)
        )
        #expect(decoded == document)
    }

    @Test("Film stock recommendations have stable unique identities")
    func filmStockCatalogIsStable() {
        let profiles = FilmStockProfileCatalog.builtIn
        #expect(profiles.count == 12)
        #expect(Set(profiles.map(\.id)).count == profiles.count)
        #expect(Set(profiles.map(\.name)).count == profiles.count)
        #expect(profiles.allSatisfy { !$0.summary.isEmpty })
        #expect(FilmStockProfileCatalog.profile(named: "Kodak Gold 200")?.id == "kodak-gold-200")
    }

    @Test("Old adjustment JSON decodes without v0.12 color fields")
    func oldAdjustmentJSONDecodes() throws {
        let oldJSON = """
        {
          "exposure": 0.25,
          "contrast": 0.08,
          "highlights": -0.2,
          "shadows": 0.15,
          "whites": 0.08,
          "blacks": -0.06,
          "temperature": 200,
          "tint": 5,
          "saturation": 0,
          "gamma": 0.88,
          "preserveSprockets": true,
          "borderTone": "warmWhite"
        }
        """
        let decoded = try JSONDecoder().decode(
            FilmAdjustments.self,
            from: Data(oldJSON.utf8)
        )
        #expect(decoded.colorGrading == nil)
        #expect(decoded.colorLookID == nil)
        #expect(decoded.resolvedColorGrading == .neutral)
    }

    private func identityCube() throws -> CubeLUT {
        try CubeLUT(
            title: "Identity",
            size: 2,
            values: [
                RGBValue(red: 0, green: 0, blue: 0),
                RGBValue(red: 1, green: 0, blue: 0),
                RGBValue(red: 0, green: 1, blue: 0),
                RGBValue(red: 1, green: 1, blue: 0),
                RGBValue(red: 0, green: 0, blue: 1),
                RGBValue(red: 1, green: 0, blue: 1),
                RGBValue(red: 0, green: 1, blue: 1),
                RGBValue(red: 1, green: 1, blue: 1)
            ]
        )
    }
}
