import Foundation
@testable import JNLCore
import Testing

@Suite("Paper size and resolution of an export")
struct ExportPrintSizeTests {
    private func recipe(_ long: Double, _ short: Double, _ unit: PrintLengthUnit = .centimetres, _ ppi: Int = 300,
                        frame: ExportFrame? = nil) -> ExportRecipe {
        ExportRecipe(frame: frame, printSize: ExportPrintSize(longSide: long, shortSide: short, unit: unit, pixelsPerInch: ppi))
    }

    @Test func labSizesComeToTheUsualPixels() {
        // 30 × 20 cm at 300 dpi, whichever way the photo is turned.
        for photo in [(6_000.0, 4_000.0), (4_000.0, 6_000.0)] {
            let check = recipe(30, 20).printCheck([photo])
            #expect(check.map { max($0.width, $0.height) } == 3_543 && check.map { min($0.width, $0.height) } == 2_362)
            #expect(check?.pixelsPerInch == 300 && check?.tooSmall == 0)
        }
        let inches = recipe(10, 8, .inches).printCheck([(6_000, 4_000)])
        #expect(inches == ExportPrintCheck(width: 3_000, height: 2_000, pixelsPerInch: 300, tooSmall: 0))
        // A square photo is held by the short side.
        #expect(recipe(10, 8, .inches).longEdgeLimit(width: 5_000, height: 5_000) == 2_400)
        #expect(recipe(25.4, 25.4).printSize?.longEdge == 3_000)
    }

    @Test func aSmallScanKeepsItsPixelsAndTellsTheTruth() {
        let small = recipe(30, 20)
        #expect(small.downscaleFactor(width: 2_500, height: 1_667) == 1)
        #expect(small.printCheck([(2_500, 1_667)]) == ExportPrintCheck(width: 2_500, height: 1_667, pixelsPerInch: 212, tooSmall: 1))
        #expect(small.pixelsPerInch(width: 2_500, height: 1_667) == 212)
        // The coarsest photo speaks for all of them.
        let some = small.printCheck([(6_000, 4_000), (2_500, 1_667), (3_000, 2_000)])
        #expect(some?.pixelsPerInch == 212 && some?.tooSmall == 2 && some?.width == 2_500)
        #expect(small.printCheck([]) == nil && small.printCheck([(0, 0)]) == nil)
        #expect(ExportRecipe().printCheck([(100, 100)]) == nil && ExportRecipe().pixelsPerInch(width: 10, height: 10) == nil)
    }

    @Test(arguments: FrameShape.allCases)
    func theMarginBelongsToThePaper(_ shape: FrameShape) {
        for (width, height) in [(6_000.0, 4_000.0), (4_000.0, 6_000.0), (5_000.0, 5_000.0)] {
            let check = recipe(30, 20, frame: ExportFrame(shape: shape)).printCheck([(width, height)])!
            #expect(max(check.width, check.height) <= 3_544 && min(check.width, check.height) <= 2_363)
            // One side reaches the edge of the paper.
            #expect(max(check.width, check.height) >= 3_542 || min(check.width, check.height) >= 2_360)
            #expect(check.pixelsPerInch == 300)
        }
    }

    @Test func valuesAreTidiedAndUnitsConvert() throws {
        let odd = ExportPrintSize(longSide: 20, shortSide: 30.004, pixelsPerInch: 9).normalized
        #expect(odd.longSide == 30 && odd.shortSide == 20 && odd.pixelsPerInch == 72)
        let wild = ExportPrintSize(longSide: .infinity, shortSide: 0, unit: .inches, pixelsPerInch: 9_999).normalized
        #expect(wild.longSide == 30 && wild.shortSide == 1 && wild.pixelsPerInch == 1_200)
        let inches = ExportPrintSize(longSide: 25.4, shortSide: 20.32).measured(in: .inches)
        #expect(inches.longSide == 10 && inches.shortSide == 8 && inches.measured(in: .centimetres).longSide == 25.4)
        // A paper takes the place of a pixel limit, and leaves with a quick recipe.
        var both = recipe(30, 20)
        both.maxLongEdge = 1_080
        #expect(both.normalized.maxLongEdge == nil && both.normalized.printSize != nil)
        #expect(both.adoptingEncoding(of: .archivalTIFF).printSize == nil)
        #expect(try JSONDecoder().decode(ExportRecipe.self, from: JSONEncoder().encode(both)) == both)
        // Absent when unused, so older versions read what they always did.
        #expect(!String(decoding: try JSONEncoder().encode(ExportRecipe()), as: UTF8.self).contains("printSize"))
    }
}
