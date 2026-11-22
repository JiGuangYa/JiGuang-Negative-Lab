import Foundation
import JNLCore
import Testing

@Suite("JNLCore tone levels")
struct ToneLevelsTests {
    private static let positions: [Double] = [-1, -0.5, 0, 0.5, 1]

    @Test("Neutral sliders leave every value unchanged")
    func neutralIsIdentity() {
        let levels = ToneLevels(highlights: 0, whites: 0, blacks: 0)
        #expect(levels.isIdentity)
        for step in 0...100 {
            let value = Double(step) / 100
            #expect(levels.apply(value) == value)
        }
        // Negative highlights belong to the recovery filter, not the curve.
        #expect(ToneLevels(highlights: -0.8, whites: 0, blacks: 0).isIdentity)
    }

    @Test("Whites move the white point and leave black alone")
    func whitesReachHighlightsOnly() {
        let raised = ToneLevels(highlights: 0, whites: 1, blacks: 0)
        #expect(raised.apply(0) == 0)
        #expect(raised.apply(0.9) == 1)
        #expect(raised.apply(0.5) > 0.5)
        // The lift grows towards white.
        #expect(raised.apply(0.8) - 0.8 > raised.apply(0.3) - 0.3)

        let lowered = ToneLevels(highlights: 0, whites: -1, blacks: 0)
        #expect(lowered.apply(0) == 0)
        #expect(abs(lowered.apply(1) - (1 - ToneLevels.whiteReach)) < 1e-12)
    }

    @Test("Blacks move the black point and leave white alone")
    func blacksReachShadowsOnly() {
        let deepened = ToneLevels(highlights: 0, whites: 0, blacks: -1)
        #expect(deepened.apply(1) == 1)
        #expect(deepened.apply(0.05) == 0)
        #expect(deepened.apply(0.5) < 0.5)
        #expect(0.2 - deepened.apply(0.2) > 0.7 - deepened.apply(0.7))

        let lifted = ToneLevels(highlights: 0, whites: 0, blacks: 1)
        #expect(lifted.apply(1) == 1)
        #expect(abs(lifted.apply(0) - ToneLevels.blackReach) < 1e-12)
    }

    @Test("Whites and blacks are different controls")
    func whitesAndBlacksDiffer() {
        // Up to 0.21 both sliders were one brightness offset: equal values
        // rendered the same and opposite values cancelled.
        let whites = ToneLevels(highlights: 0, whites: 0.5, blacks: 0)
        let blacks = ToneLevels(highlights: 0, whites: 0, blacks: 0.5)
        #expect(abs(whites.apply(0.1) - blacks.apply(0.1)) > 0.03)
        #expect(abs(whites.apply(0.9) - blacks.apply(0.9)) > 0.03)

        let opposed = ToneLevels(highlights: 0, whites: 0.5, blacks: -0.5)
        #expect(opposed.apply(0.15) < 0.15)
        #expect(opposed.apply(0.85) > 0.85)
    }

    @Test("Positive highlights brighten the upper midtones and keep both ends")
    func positiveHighlightsLiftUpperMidtones() {
        let levels = ToneLevels(highlights: 1, whites: 0, blacks: 0)
        #expect(!levels.isIdentity)
        #expect(levels.apply(0) == 0)
        #expect(levels.apply(1) == 1)
        let peak = levels.apply(2.0 / 3.0) - 2.0 / 3.0
        #expect(abs(peak - ToneLevels.highlightReach) < 1e-12)
        #expect(levels.apply(0.2) - 0.2 < peak / 2)
    }

    @Test("The curve never reverses tones at any slider position")
    func curveIsMonotonic() {
        for highlights in Self.positions where highlights >= 0 {
            for whites in Self.positions {
                for blacks in Self.positions {
                    let levels = ToneLevels(highlights: highlights, whites: whites, blacks: blacks)
                    var previous = levels.apply(0)
                    var increased = false
                    for step in 1...1_000 {
                        let value = levels.apply(Double(step) / 1_000)
                        #expect(value >= previous)
                        #expect((0...1).contains(value))
                        increased = increased || value > previous
                        previous = value
                    }
                    #expect(increased)
                }
            }
        }
    }

    @Test("Out-of-range and non-finite input is clipped")
    func inputIsSanitized() {
        let levels = ToneLevels(highlights: 4, whites: -.infinity, blacks: .nan)
        #expect(levels.highlights == 1)
        #expect(levels.whites == 0)
        #expect(levels.blacks == 0)
        #expect(levels.apply(-0.5) == levels.apply(0))
        #expect(levels.apply(1.5) == levels.apply(1))
        #expect(levels.apply(.nan) == 0)
    }

    @Test("The lookup table samples the curve at both ends")
    func lookupTableMatchesCurve() {
        let levels = ToneLevels(highlights: 0.4, whites: 0.3, blacks: -0.6)
        let table = levels.lookupTable(count: 256)
        #expect(table.count == 256 * 3)
        #expect(table[0] == Float(levels.apply(0)))
        #expect(table[255 * 3 + 2] == Float(levels.apply(1)))
        #expect(table[128 * 3] == Float(levels.apply(128.0 / 255.0)))
        #expect(table[128 * 3] == table[128 * 3 + 1])
    }

    @Test("Adjustments written before 0.22 keep the legacy tone model")
    func legacyAdjustmentsKeepTheirModel() throws {
        let legacyJSON = """
        {
          "exposure": 0.25, "contrast": 0.08, "highlights": 0.4, "shadows": 0.15,
          "whites": 0.5, "blacks": -0.5, "temperature": 200, "tint": 5,
          "saturation": 0, "gamma": 0.88, "preserveSprockets": true, "borderTone": "warmWhite"
        }
        """
        let decoded = try JSONDecoder().decode(FilmAdjustments.self, from: Data(legacyJSON.utf8))
        #expect(decoded.toneModel == nil)
        #expect(decoded.resolvedToneModel == .offsetLegacy)
        #expect(decoded.toneLevels == nil)

        let current = FilmAdjustments(highlights: 0.4, whites: 0.5, blacks: -0.5)
        #expect(current.resolvedToneModel == .levelsV1)
        #expect(current.toneLevels == ToneLevels(highlights: 0.4, whites: 0.5, blacks: -0.5))
        #expect(FilmAdjustments.neutral.toneLevels == nil)

        // The model survives a round trip and is part of the look.
        let restored = try JSONDecoder().decode(
            FilmAdjustments.self,
            from: JSONEncoder().encode(current)
        )
        #expect(restored == current)
        #expect(restored != decoded)
    }

    @Test("Presets and tone paste carry the model; matching ignores it")
    func modelTravelsWithTheLook() {
        var legacy = FilmAdjustments()
        legacy.toneModel = nil
        let preset = DevelopmentPresetCatalog.builtIn[0].adjustments
        #expect(preset.resolvedToneModel == .levelsV1)
        // A photo edited before 0.22 still shows the preset it carries…
        #expect(legacy.matchesPreset(preset))
        // …and adopts the current model when the preset is applied again.
        #expect(legacy.applyingPreset(preset).toneModel == .levelsV1)
        #expect(preset.reusablePresetAdjustments.toneModel == .levelsV1)
        #expect(legacy.reusablePresetAdjustments.toneModel == nil)

        let pastedTone = legacy.pasting(preset, groups: .tone)
        #expect(pastedTone.toneModel == .levelsV1)
        let pastedLegacy = preset.pasting(legacy, groups: .tone)
        #expect(pastedLegacy.toneModel == nil)
        let pastedOther = legacy.pasting(preset, groups: .whiteBalance)
        #expect(pastedOther.toneModel == nil)
    }
}
