import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct PaperGradeStoreTests {
    @Test func gradesAreOneStepEachAndLeaveNoTrace() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        #expect(!store.control(.paperGrade).isEnabled(in: store) && !store.control(.splitGrade).isEnabled(in: store))
        store.setMonochrome(true)
        let grade = store.control(.paperGrade)
        #expect(grade.isEnabled(in: store) && !store.control(.shadowGrade).isEnabled(in: store))
        #expect(grade.format.display(6) == "2½" && grade.format.entry(6) == "2.5" && grade.format.entry(0) == "00")
        #expect(grade.format.value(typed: "00") == 0 && grade.format.value(typed: "3½") == 8 && grade.format.value(typed: "３") == 7)
        #expect(grade.format.value(typed: "") == nil && !grade.isModified(5))
        grade.set(8.4, in: store)
        grade.set(9, in: store)
        #expect(library.asset.adjustments.monochrome == MonochromeSettings(paperGrade: 4))
        store.setSplitGrade(true)
        #expect(library.asset.adjustments.monochrome == MonochromeSettings(paperGrade: 4, highlightGrade: 4))
        #expect(!grade.isEnabled(in: store))
        store.control(.highlightGrade).set(0, in: store)
        let split = MonochromeSettings(paperGrade: 4, highlightGrade: -1)
        #expect(library.asset.adjustments.monochrome == split)
        library.history.undo(); library.history.undo()
        #expect(library.asset.adjustments.monochrome == MonochromeSettings(paperGrade: 4))
        library.history.undo()
        #expect(library.asset.adjustments.monochrome == MonochromeSettings())
        library.history.redo(); library.history.redo(); library.history.redo()
        #expect(library.asset.adjustments.monochrome == split)
        #expect(store.control(.shadowGrade).isEnabled(in: store))

        store.copyAdjustments()
        await store.selectAsset(store.filteredAssets.first { $0.id != library.asset.id }!.id)
        try await library.settle()
        store.pasteAdjustments(groups: .monochrome)
        #expect(library.asset.adjustments.monochrome == split)
        store.setSplitGrade(false)
        store.control(.paperGrade).reset(in: store)
        #expect(library.asset.adjustments.monochrome == MonochromeSettings())
        store.setMonochrome(false)
        #expect(library.asset.adjustments.monochrome == nil)
    }

    @Test func onlyBlackAndWhiteFilmGetsAFilter() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.mutateSelectedAsset { $0.isConverted = true }
        let one = RGBValue(red: 1, green: 1, blue: 1)
        var analysis = FilmAnalysis(
            aperture: .nearlyFullFrame, low: RGBValue(red: 0, green: 0, blue: 0), high: one, channelGamma: one,
            filmBase: .fallback, confidence: 0.8, apertureSampleCount: 400, filmBaseSampleCount: 90,
            densityStatistics: DensityStatistics(
                filmBaseLinear: RGBValue(red: 0.5, green: 0.5, blue: 0.5),
                maximumDensityLinear: RGBValue(red: 0.021, green: 0.0209, blue: 0.021), apertureSampleCount: 400,
                filmBaseSampleCount: 90, filmBaseSource: .filmBorder,
                apertureHighlightLinear: RGBValue(red: 0.44, green: 0.437, blue: 0.44)))
        store.filmAnalysis = analysis
        #expect(store.paperAdvice == nil)
        store.setMonochrome(true)
        store.filmAnalysis = analysis
        let before = library.asset.adjustments
        #expect(store.paperAdvice?.parts.first?.arguments == ["1", "1.32", "130"])
        #expect(library.asset.adjustments == before)
        analysis.densityStatistics?.filmBaseLinear = RGBValue(red: 0.8, green: 0.45, blue: 0.25)
        store.filmAnalysis = analysis
        #expect(store.paperAdvice == nil, "the orange mask of a colour negative")
    }
}
