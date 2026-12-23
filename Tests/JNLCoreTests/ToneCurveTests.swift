import Foundation
import Testing
@testable import JNLCore

@Suite("Tone curve")
struct ToneCurveTests {
    private let bend = [CurvePoint(0, 0), CurvePoint(0.25, 0.17), CurvePoint(0.75, 0.835), CurvePoint(1, 1)]

    @Test func aStraightLineChangesNothing() {
        #expect(ToneCurve().isNeutral && ToneCurve.isLine(ToneCurve.line))
        #expect(ToneCurve.isLine([CurvePoint(0, 0), CurvePoint(0.4, 0.4), CurvePoint(1, 1)]))
        #expect(!ToneCurve.isLine([CurvePoint(0.1, 0.1), CurvePoint(1, 1)]))
        #expect(FilmAdjustments.neutral.toneCurveTable == nil)
        var adjustments = FilmAdjustments.neutral
        adjustments.toneCurve = ToneCurve()
        #expect(adjustments.toneCurveTable == nil)
        let inputs = [0, 0.1, 0.5, 0.93, 1]
        for (value, input) in zip(ToneCurve.values(ToneCurve.line, at: inputs), inputs) { #expect(abs(value - input) < 1e-12) }
    }

    /// The same numbers are checked in ui/tests/curve.test.ts.
    @Test func theShapeIsSmoothAndNeverTurnsAround() {
        let values = ToneCurve.values(bend, at: [0, 0.1, 0.25, 0.4, 0.5, 0.75, 0.9, 1])
        let expected = [0, 0.060075, 0.17, 0.350701, 0.503643, 0.835, 0.941997, 1]
        for (value, wanted) in zip(values, expected) { #expect(abs(value - wanted) < 1e-5) }
        for style in CurveStyle.allCases {
            let inputs = (0...500).map { Double($0) / 500 }
            let output = ToneCurve.values(style.points, at: inputs)
            #expect(zip(output, output.dropFirst()).allSatisfy { $0 <= $1 })
            #expect(output.allSatisfy { (0...1).contains($0) })
        }
        // Flat beyond the outer points, like a scanner's black and white point.
        let cut = [CurvePoint(0.2, 0.05), CurvePoint(0.8, 0.9)]
        #expect(ToneCurve.values(cut, at: [0, 0.2, 0.9]) == [0.05, 0.05, 0.9])
    }

    @Test func channelsComeBeforeTheMasterCurve() throws {
        let curve = ToneCurve(master: bend, red: [CurvePoint(0, 0.2), CurvePoint(1, 1)])
        let table = curve.table()
        #expect(table.count == ToneCurve.tableSteps + 1)
        let middle = table[ToneCurve.tableSteps / 2]
        #expect(abs(middle.green - ToneCurve.values(bend, at: [0.5])[0]) < 1e-12)
        #expect(abs(middle.red - ToneCurve.values(bend, at: [0.6])[0]) < 1e-12)
        var adjustments = FilmAdjustments.neutral
        adjustments.toneCurve = curve
        adjustments.monochrome = MonochromeSettings()
        let grey = try #require(adjustments.toneCurveTable)
        #expect(grey.allSatisfy { $0.red == $0.green && $0.green == $0.blue })
        adjustments.toneCurve = ToneCurve(red: bend)
        #expect(adjustments.toneCurveTable == nil)
    }

    @Test func curvesFromElsewhereAreRepaired() throws {
        let wild = [CurvePoint(1.4, 2), CurvePoint(.nan, 0.5), CurvePoint(0.5, -1), CurvePoint(0.501, 0.7), CurvePoint(-3, 0.1)]
        #expect(ToneCurve.normalized(wild) == [CurvePoint(0, 0.1), CurvePoint(0.5, 0), CurvePoint(1, 1)])
        #expect(ToneCurve.normalized([]) == ToneCurve.line)
        let many = (0...40).map { CurvePoint(Double($0) / 40, 0.5) }
        #expect(ToneCurve.normalized(many).count == ToneCurve.maximumPoints)
        #expect(ToneCurve.normalized(many).last?.x == 1)
        let old = Data(#"{"exposure":0,"contrast":0,"highlights":0,"shadows":0,"whites":0,"blacks":0,"temperature":0,"tint":0,"saturation":0,"gamma":1,"preserveSprockets":true,"borderTone":"warmWhite"}"#.utf8)
        #expect(try JSONDecoder().decode(FilmAdjustments.self, from: old).toneCurve == nil)
    }

    @Test func aPressNeverMovesTheCurve() throws {
        // On the bend, but not exactly: the point keeps its distance.
        let grab = try #require(CurveDrag(at: CurvePoint(0.26, 0.2), in: bend, reach: 0.06))
        #expect(grab.index == 1)
        let still = grab.points(at: CurvePoint(0.26, 0.2)).points[1]
        #expect(abs(still.x - 0.25) < 1e-12 && abs(still.y - 0.17) < 1e-12)
        // Elsewhere a point appears on the curve, wherever the pointer is.
        let press = CurvePoint(0.5, 0.95)
        let added = try #require(CurveDrag(at: press, in: bend, reach: 0.06))
        let fresh = added.points(at: press).points
        #expect(added.index == 2 && fresh.count == 5)
        let before = ToneCurve.values(bend, at: [0.5])[0]
        #expect(abs(fresh[2].y - before) < 1e-9)
        let lifted = added.points(at: CurvePoint(0.5, 1.0)).points[2]
        #expect(abs(lifted.y - before - 0.05) < 1e-9)
        // Right above a point there is no room for another: that one follows.
        let above = try #require(CurveDrag(at: CurvePoint(0.26, 0.6), in: bend, reach: 0.06))
        let raised = above.points(at: CurvePoint(0.26, 0.7)).points
        #expect(above.index == 1 && raised.count == bend.count)
        #expect(abs(raised[1].y - bend[1].y - 0.1) < 1e-9)
    }

    @Test func pointsStayInOrderAndLeaveWhenPulledOut() throws {
        let grab = try #require(CurveDrag(at: bend[1], in: bend, reach: 0.05))
        let far = grab.points(at: CurvePoint(0.9, 0.4)).points
        #expect(far[1].x <= far[2].x - ToneCurve.minimumGap + 1e-12)
        let out = grab.points(at: CurvePoint(0.25, 1.3))
        #expect(out.index == nil && out.points.count == 3)
        #expect(grab.points(at: CurvePoint(0.25, 0.5)).points.count == 4)
        let corner = try #require(CurveDrag(at: CurvePoint(0, 0), in: bend, reach: 0.05))
        #expect(corner.points(at: CurvePoint(-0.5, -0.5)).points[0] == CurvePoint(0, 0))
        #expect(ToneCurve.removing(0, from: [CurvePoint(0.1, 0.2), CurvePoint(1, 1)])[0] == CurvePoint(0, 0))
        var full = [CurvePoint]()
        for i in 0..<ToneCurve.maximumPoints { full.append(CurvePoint(Double(i) / 9, Double(i) / 9)) }
        #expect(CurveDrag(at: CurvePoint(0.17, 0.9), in: full, reach: 0.02) == nil)
    }

    @Test func curvesTravelWithRecipesAndPaste() throws {
        var source = FilmAdjustments()
        source.toneCurve = ToneCurve(master: CurveStyle.faded.points, blue: [CurvePoint(0, 0.0625), CurvePoint(1, 0.9)])
        let shared = SharedRecipe(name: "Faded", adjustments: source)
        let back = try SharedRecipe(text: shared.link)
        let curve = try #require(back.adjustments.toneCurve)
        #expect(curve.master == CurveStyle.faded.points && ToneCurve.isLine(curve.red))
        #expect(abs(curve.blue[0].y - 0.0625) < 0.000501)
        #expect(SharedRecipe(name: "", adjustments: FilmAdjustments()).link.count < shared.link.count)
        let pasted = FilmAdjustments.neutral.pasting(source, groups: .toneCurve)
        #expect(pasted.toneCurve == source.toneCurve && pasted.exposure == 0)
        #expect(FilmAdjustments.neutral.pasting(source, groups: .tone).toneCurve == nil)
        #expect(AdjustmentSyncGroups.standard.contains(.toneCurve))
    }
}
