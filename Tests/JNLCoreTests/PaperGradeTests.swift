import Foundation
import JNLCore
import Testing

struct PaperGradeTests {
    private let whole: [Double] = [-1, 0, 1, 2, 3, 4, 5]

    private func table(_ mono: MonochromeSettings, _ curve: ToneCurve? = nil) -> [Double]? {
        var adjustments = FilmAdjustments()
        adjustments.monochrome = mono
        adjustments.toneCurve = curve
        return adjustments.toneCurveTable?.map(\.green)
    }

    @Test func gradeTwoIsExactlyThePictureWithoutAGrade() throws {
        let bent = ToneCurve(master: CurveStyle.strong.points)
        for mono in [MonochromeSettings(paperGrade: 2), .init(paperGrade: 2, highlightGrade: 2), .init(highlightGrade: 2), .init(paperGrade: .nan)] {
            #expect(table(mono) == nil)
            #expect(table(mono, bent) == table(MonochromeSettings(), bent))
        }
        var stored = MonochromeSettings(paperGrade: 4)
        stored.setPaperGrade(2)
        #expect(stored == MonochromeSettings())
        let text = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
        #expect(!text.contains("rade"))
        // Colour never sees a grade, and pausing black and white neither.
        var colour = FilmAdjustments()
        colour.monochrome = MonochromeSettings(isEnabled: false, paperGrade: 5)
        #expect(colour.toneCurveTable == nil)
    }

    @Test func everyPairOfGradesRisesAndKeepsBlackAndWhite() throws {
        for shadows in whole {
            for highlights in whole where shadows != 2 || highlights != 2 {
                let values = try #require(table(MonochromeSettings(paperGrade: shadows, highlightGrade: highlights)))
                #expect(values.count == ToneCurve.tableSteps + 1)
                #expect(values.first == 0 && values.last == 1 && abs(values[512] - 0.5) < 1e-12)
                #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 }, "\(shadows) \(highlights)")
                // Dark tones follow one grade alone, light ones the other.
                if shadows != 2 { #expect(values[200] == table(MonochromeSettings(paperGrade: shadows))![200]) }
                if highlights != 2 { #expect(values[850] == table(MonochromeSettings(paperGrade: highlights))![850]) }
            }
        }
    }

    @Test func theContrastInTheMiddleIsThatOfThePublishedRange() throws {
        let published: [Double: Double] = [-1: 180, 0: 160, 1: 130, 3: 90, 4: 60, 5: 40]
        for (grade, range) in published {
            let values = try #require(table(MonochromeSettings(paperGrade: grade)))
            #expect(abs((values[513] - values[511]) * 512 - 110 / range) < 0.001)
            #expect(PaperGrade.range(of: grade) == range)
        }
        // The curve of the person comes after the paper.
        let curve = ToneCurve(master: CurveStyle.soft.points)
        let grade = try #require(table(MonochromeSettings(paperGrade: 4)))
        #expect(table(MonochromeSettings(paperGrade: 4), curve) == ToneCurve.values(curve.master, at: grade))
    }

    @Test func labelsAndTheFilterForANegative() {
        #expect(PaperGrade.all.map(PaperGrade.label) == ["00", "0", "½", "1", "1½", "2", "2½", "3", "3½", "4", "4½", "5"])
        #expect(PaperGrade.suited(toDensityRange: 1.32) == 1 && PaperGrade.suited(toDensityRange: 1.1) == 2)
        #expect(PaperGrade.suited(toDensityRange: 0.3) == 5 && PaperGrade.suited(toDensityRange: 2.4) == -1)
        #expect(PaperGrade.suited(toDensityRange: 0) == nil && PaperGrade.suited(toDensityRange: .nan) == nil)
        #expect(PaperGrade.nearest(to: 99) == 5 && PaperGrade.nearest(to: .infinity) == 2 && PaperGrade.nearest(to: -9) == -1)
    }

    @Test func oldSettingsReadAndGradesTravel() throws {
        let old = #"{"isEnabled":true,"filter":"red","filterStrength":1,"toning":"none","toningStrength":0.5,"paperWarmth":0}"#
        #expect(try JSONDecoder().decode(MonochromeSettings.self, from: Data(old.utf8)) == MonochromeSettings(filter: .red))
        var split = FilmAdjustments.neutral
        split.monochrome = MonochromeSettings(paperGrade: 4, highlightGrade: 0.5)
        let recipe = SharedRecipe(name: "", note: "", filmStock: "", colorLookFilename: "", adjustments: split)
        #expect(try SharedRecipe(text: recipe.link).adjustments.monochrome == split.monochrome)
        split.monochrome = MonochromeSettings()
        #expect(recipe.link.count > SharedRecipe(name: "", note: "", filmStock: "", colorLookFilename: "", adjustments: split).link.count)

        var preset = FilmAdjustments.neutral
        preset.monochrome = MonochromeSettings(paperGrade: 5)
        #expect(FilmAdjustments.neutral.applyingPreset(preset, amount: 100).monochrome?.paperGrade == 5)
        #expect(FilmAdjustments.neutral.applyingPreset(preset, amount: 50).monochrome?.paperGrade == 3.5)
        #expect(FilmAdjustments.neutral.applyingPreset(preset, amount: 0).monochrome?.paperGrade == nil)

        // Only the control that moved reaches the other selected photos.
        var before = FilmAdjustments(), after = FilmAdjustments(), other = FilmAdjustments()
        before.monochrome = MonochromeSettings()
        after.monochrome = MonochromeSettings(paperGrade: 3)
        other.monochrome = MonochromeSettings(filter: .green, highlightGrade: 1)
        #expect(other.matchingChanges(from: before, to: after).monochrome == MonochromeSettings(filter: .green, paperGrade: 3, highlightGrade: 1))
    }
}
