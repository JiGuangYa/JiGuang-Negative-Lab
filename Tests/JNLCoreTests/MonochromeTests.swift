import Foundation
import JNLCore
import Testing

@Suite("JNLCore black and white")
struct MonochromeTests {
    private func luma(_ value: RGBValue) -> Double { 0.2126 * value.red + 0.7152 * value.green + 0.0722 * value.blue }

    @Test("Filters never change a neutral grey")
    func filtersKeepNeutrals() {
        for filter in MonochromeFilter.allCases {
            for strength in [0, 0.35, 1] {
                let weights = MonochromeSettings(filter: filter, filterStrength: strength).weights
                #expect(abs(weights.red + weights.green + weights.blue - 1) < 1e-12)
            }
        }
    }

    @Test("Each filter brightens its own colour and darkens the opposite one")
    func filtersFollowTheScene() {
        func grey(_ filter: MonochromeFilter, _ red: Double, _ green: Double, _ blue: Double) -> Double {
            let weights = MonochromeSettings(filter: filter).weights
            return weights.red * red + weights.green * green + weights.blue * blue
        }
        let sky = MonochromeFilter.allCases.reduce(into: [:]) { $0[$1] = grey($1, 0.15, 0.3, 0.7) }
        #expect(sky[.none]! > sky[.yellow]! && sky[.yellow]! > sky[.orange]! && sky[.orange]! > sky[.red]!)
        #expect(grey(.green, 0.1, 0.3, 0.08) > grey(.none, 0.1, 0.3, 0.08))
        #expect(grey(.orange, 0.6, 0.36, 0.25) > grey(.none, 0.6, 0.36, 0.25))
        // Without strength a filter is only the plain conversion.
        #expect(MonochromeSettings(filter: .red, filterStrength: 0).weights == MonochromeSettings().weights)
        #expect(MonochromeSettings(filter: .red, filterStrength: .nan).weights == MonochromeSettings().weights)
    }

    @Test("Toning tints the print and leaves its brightness alone")
    func toningCarriesNoLuma() throws {
        #expect(MonochromeSettings().print == nil)
        #expect(MonochromeSettings(toning: .sepia, toningStrength: 0).print == nil)
        for toning in MonochromeToning.allCases where toning != .none {
            let print = try #require(MonochromeSettings(toning: toning, toningStrength: 1).print)
            #expect(abs(luma(print.tint)) < 1e-12)
            #expect(print.paper == RGBValue(red: 1, green: 1, blue: 1))
        }
        let selenium = try #require(MonochromeSettings(toning: .selenium, toningStrength: 1).print)
        #expect(selenium.density > 0)
        // Selenium acts on the shadows, sepia on the highlights.
        let sepia = try #require(MonochromeSettings(toning: .sepia, toningStrength: 1).print)
        #expect(selenium.balance.x + selenium.balance.y * 0.2 > selenium.balance.x + selenium.balance.y * 0.8)
        #expect(sepia.balance.x + sepia.balance.y * 0.8 > sepia.balance.x + sepia.balance.y * 0.2)
    }

    @Test("Paper warmth moves the white of the paper")
    func paperBase() throws {
        let warm = try #require(MonochromeSettings(paperWarmth: 1).print).paper
        let cool = try #require(MonochromeSettings(paperWarmth: -1).print).paper
        #expect(warm.red == 1 && warm.blue < warm.green)
        #expect(cool.blue == 1 && cool.red < cool.green)
        #expect(MonochromeSettings(paperWarmth: 5).print == MonochromeSettings(paperWarmth: 1).print)
    }

    @Test("Older libraries stay in colour and switching off keeps the settings")
    func compatibility() throws {
        let old = try JSONEncoder().encode(FilmAdjustments())
        #expect(!String(decoding: old, as: UTF8.self).contains("monochrome"))
        var adjustments = try JSONDecoder().decode(FilmAdjustments.self, from: old)
        #expect(adjustments.monochrome == nil && adjustments.activeMonochrome == nil)
        adjustments.monochrome = MonochromeSettings(isEnabled: false, filter: .red)
        #expect(adjustments.activeMonochrome == nil)
        adjustments.monochrome?.isEnabled = true
        let copy = try JSONDecoder().decode(FilmAdjustments.self, from: JSONEncoder().encode(adjustments))
        #expect(copy.activeMonochrome?.filter == .red)
    }

    @Test("Black and white is its own paste group")
    func pasting() {
        var source = FilmAdjustments()
        source.monochrome = MonochromeSettings(filter: .orange, toning: .selenium)
        source.exposure = 1
        let target = FilmAdjustments()
        let only = target.pasting(source, groups: .monochrome)
        #expect(only.monochrome == source.monochrome && only.exposure == target.exposure)
        #expect(target.pasting(source, groups: .tone).monochrome == nil)
        #expect(AdjustmentSyncGroups.standard.contains(.monochrome))
    }
}
