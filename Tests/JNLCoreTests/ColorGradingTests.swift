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

    @Test("Cube LUT reads Resolve's LUT_3D_INPUT_RANGE as its domain")
    func cubeInputRangeIsTheDomain() throws {
        let cube = try CubeLUT.parse(text: """
        TITLE "Resolve range"
        LUT_3D_SIZE 2
        LUT_3D_INPUT_RANGE 0.0 2.0
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """)
        #expect(cube.domainMin == RGBValue(red: 0, green: 0, blue: 0))
        #expect(cube.domainMax == RGBValue(red: 2, green: 2, blue: 2))
        let sampled = cube.sample(RGBValue(red: 1, green: 0.5, blue: 2))
        #expect(abs(sampled.red - 0.5) < 0.000_001)
        #expect(abs(sampled.green - 0.25) < 0.000_001)
        #expect(abs(sampled.blue - 1) < 0.000_001)

        #expect(throws: CubeLUT.ParseError.self) {
            try CubeLUT.parse(text: "LUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 1 1\n" + String(repeating: "0 0 0\n", count: 8))
        }
    }

    @Test("Cube LUT rejects non-finite samples")
    func cubeRejectsNonFiniteSamples() {
        #expect(throws: CubeLUT.ParseError.self) {
            try CubeLUT.parse(text: "LUT_3D_SIZE 2\nnan nan nan\n" + String(repeating: "0 0 0\n", count: 7))
        }
        #expect(throws: CubeLUT.ParseError.self) {
            try CubeLUT(
                title: "Infinite",
                size: 2,
                values: Array(repeating: RGBValue(red: .infinity, green: 0, blue: 0), count: 8)
            )
        }
    }

    @Test("Cube LUT sampling sanitizes non-finite inputs")
    func cubeSamplingSanitizesNonFiniteInputs() throws {
        let cube = try identityCube()
        for value in [Double.nan, .infinity, -.infinity] {
            let sampled = cube.sample(RGBValue(red: value, green: 0.5, blue: 0.5))
            #expect(sampled.red.isFinite)
            #expect((0...1).contains(sampled.red))
        }
    }

    @Test("Cube LUT rejects directive lookalikes")
    func cubeRejectsDirectiveLookalikes() {
        let samples = String(repeating: "0 0 0\n", count: 8)
        for directive in ["TITLEX \"bad\"", "DOMAIN_MINIMUM 0 0 0", "DOMAIN_MAXIMUM 1 1 1"] {
            #expect(throws: CubeLUT.ParseError.self) {
                try CubeLUT.parse(text: "LUT_3D_SIZE 2\n\(directive)\n\(samples)")
            }
        }
    }

    @Test("Decoding a cube checks its size, samples and domain again")
    func cubeDecodingValidates() throws {
        let decoder = JSONDecoder()
        let empty = Data(#"{"title":"x","size":2,"domainMin":{"red":0,"green":0,"blue":0},"domainMax":{"red":1,"green":1,"blue":1},"values":[]}"#.utf8)
        #expect(throws: DecodingError.self) { try decoder.decode(CubeLUT.self, from: empty) }

        var flat = try JSONSerialization.jsonObject(with: JSONEncoder().encode(identityCube())) as! [String: Any]
        flat["domainMax"] = ["red": 0, "green": 0, "blue": 0]
        #expect(throws: DecodingError.self) {
            try decoder.decode(CubeLUT.self, from: JSONSerialization.data(withJSONObject: flat))
        }

        let cube = try identityCube()
        #expect(try decoder.decode(CubeLUT.self, from: JSONEncoder().encode(cube)) == cube)
    }

    @Test("A colour-look catalog keeps its readable looks when one is damaged")
    func colorLookCatalogSkipsDamagedLooks() throws {
        let good = ColorLook(
            id: UUID(uuidString: "C0120000-0000-0000-0000-000000000002")!,
            name: "Good",
            sourceFilename: "good.cube",
            cube: try identityCube(),
            importedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        var json = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(ColorLookDocument(looks: [good, good]))
        ) as! [String: Any]
        var looks = json["looks"] as! [[String: Any]]
        var damagedCube = looks[0]["cube"] as! [String: Any]
        damagedCube["values"] = []
        looks[0]["cube"] = damagedCube
        looks[0]["id"] = UUID().uuidString
        json["looks"] = looks

        let decoded = try JSONDecoder().decode(
            ColorLookDocument.self,
            from: JSONSerialization.data(withJSONObject: json)
        )
        #expect(decoded.looks == [good])
        #expect(decoded.damagedLookCount == 1)
        let clean = try JSONDecoder().decode(
            ColorLookDocument.self,
            from: JSONEncoder().encode(ColorLookDocument(looks: [good]))
        )
        #expect(clean.damagedLookCount == 0)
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
        #expect(profiles.count == 16)
        #expect(Set(profiles.map(\.id)).count == profiles.count)
        #expect(Set(profiles.map(\.name)).count == profiles.count)
        #expect(profiles.allSatisfy { !$0.summary.isEmpty })
        #expect(FilmStockProfileCatalog.profile(named: "Kodak Gold 200")?.id == "kodak-gold-200")
        // Films nobody measured promise no look of their own.
        let unmeasured = profiles.filter(\.isNameOnly), generic = FilmStockProfileCatalog.profile(id: "generic-color-negative")
        #expect(unmeasured.map { $0.name.suffix(4) } == ["5203", "5207", "5213", "5219"])
        #expect(unmeasured.allSatisfy { $0.recommendedAdjustments == generic?.recommendedAdjustments && $0.recommendedAdjustments.resolvedColorGrading == .neutral })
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
