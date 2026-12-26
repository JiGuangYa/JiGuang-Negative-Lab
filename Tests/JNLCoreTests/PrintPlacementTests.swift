import Foundation
import Testing
@testable import JNLCore

struct PrintPlacementTests {
    private let letter = PrinterPaper(width: 215.9, height: 279.4, left: 6.35, top: 6.35, right: 6.35, bottom: 12.7)
    private func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
    private func near(_ a: PrintRect, _ b: PrintRect) -> Bool {
        near(a.x, b.x) && near(a.y, b.y) && near(a.width, b.width) && near(a.height, b.height)
    }

    @Test func theWholePhotoTurnsToFitA4() {
        let place = PrintPlacement.photo(width: 6000, height: 4000, on: .a4, .init())
        #expect(place.isTurned && place.crop == PrintRect(x: 0, y: 0, width: 1, height: 1))
        // 5 mm on each side of the 210 mm leave 200, and 3:2 makes that 300: too long for 287.
        #expect(near(place.rect, PrintRect(x: (210 - 287 / 1.5) / 2, y: 5, width: 287 / 1.5, height: 287)))
        let upright = PrintPlacement.photo(width: 4000, height: 6000, on: .a4, .init())
        #expect(!upright.isTurned && near(upright.rect, place.rect))
        let sideways = PrintPlacement.photo(width: 6000, height: 4000, on: PrinterPaper(width: 297, height: 210), .init())
        #expect(!sideways.isTurned && near(sideways.rect.width, 287))
        #expect(!PrintPlacement.photo(width: 100, height: 100, on: .a4, .init()).isTurned)
    }

    @Test func thePrinterEdgeWinsOverASmallMargin() {
        let area = letter.area(margin: 0)
        #expect(near(area, PrintRect(x: 6.35, y: 6.35, width: 203.2, height: 260.35)))
        #expect(near(letter.area(margin: 10), PrintRect(x: 10, y: 10, width: 195.9, height: 256.7)))
        // A margin larger than the paper still leaves something.
        #expect(PrinterPaper(width: 60, height: 80).area(margin: 400).width >= 5)
        #expect(PhotoPrintSettings(margin: .nan).normalized.margin == 5 && PhotoPrintSettings(margin: 900).normalized.margin == 40)
    }

    @Test func fillingCutsTheLongerSideEvenly() {
        let place = PrintPlacement.photo(width: 6000, height: 4000, on: letter, .init(fit: .fill, margin: 10))
        #expect(place.isTurned && near(place.rect, letter.area(margin: 10)))
        let share = 256.7 / 195.9 / 1.5
        #expect(near(place.crop, PrintRect(x: (1 - share) / 2, y: 0, width: share, height: 1)))
        // The cut picture has the shape of its place: nothing is stretched.
        #expect(near(place.crop.width * 6000 / 4000, place.rect.height / place.rect.width))
        // 300 ppi on the paper, before cutting.
        let edge = place.longEdge(width: 6000, height: 4000, pixelsPerInch: 300)
        #expect(near(edge * place.crop.width, 256.7 / 25.4 * 300))
        let whole = PrintPlacement.photo(width: 4000, height: 6000, on: .a4, .init())
        #expect(near(whole.longEdge(width: 4000, height: 6000, pixelsPerInch: 300), 287 / 25.4 * 300))
    }

    @Test func aSheetShrinksButNeverGrowsOrTurnsForNothing() {
        let same = PrintPlacement.sheet(width: 210, height: 297, on: .a4)
        #expect(!same.placement.isTurned && near(same.scale, 201.6 / 210))
        #expect(near(same.placement.rect.x, 4.2) && near(same.placement.rect.width, 201.6))
        let small = PrintPlacement.sheet(width: 203.2, height: 254, on: PrinterPaper(width: 297, height: 420, left: 5, top: 5, right: 5, bottom: 5))
        #expect(small.scale == 1 && !small.placement.isTurned && near(small.placement.rect.width, 203.2))
        let wide = PrintPlacement.sheet(width: 210, height: 297, on: PrinterPaper(width: 297, height: 210))
        #expect(wide.scale == 1 && wide.placement.isTurned && near(wide.placement.rect.width, 297))
    }

    @Test func pixelsAreCutAndTurnedClockwise() throws {
        // 1 2 3
        // 4 5 6
        let raster = try #require(PrintRaster(width: 3, height: 2, rgba: (1...6).flatMap { [UInt8($0), 0, 0, 255] }))
        func reds(_ raster: PrintRaster) -> [UInt8] { stride(from: 0, to: raster.rgba.count, by: 4).map { raster.rgba[$0] } }
        let turned = raster.turned()
        #expect(turned.width == 2 && turned.height == 3 && reds(turned) == [4, 1, 5, 2, 6, 3])
        let part = raster.cropped(to: PrintRect(x: 1.0 / 3, y: 0, width: 2.0 / 3, height: 0.5))
        #expect(part.width == 2 && part.height == 1 && reds(part) == [2, 3])
        #expect(raster.cropped(to: PrintRect(x: 0.99, y: 0.99, width: 0.001, height: 0.001)).width == 1)
    }
}
