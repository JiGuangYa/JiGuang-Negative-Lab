import Foundation
import Testing
@testable import JNLCore

@Suite("Two-point grey")
struct TwoPointNeutralTests {
    private typealias Patch = TwoPointNeutral.Patch
    private func rgb(_ r: Double, _ g: Double, _ b: Double) -> RGBValue { RGBValue(red: r, green: g, blue: b) }

    /// Display values of the grey row as the program develops them.
    private func greys(_ film: SimulatedFilm) -> [(index: Int, color: RGBValue)] {
        var analysis = FilmAnalysis.fallback
        analysis.densityStatistics = DensityStatistics(
            filmBaseLinear: film.unexposed, maximumDensityLinear: film.scan(ColorChecker.referenceLinear[18]),
            apertureSampleCount: 1_000, filmBaseSampleCount: 100, filmBaseSource: .filmBorder
        )
        let profile = DensityDevelopmentProfile(analysis: analysis)
        return ColorChecker.grayPatchIndices.map { index in
            let paper = ChartDevelopment.paper(profile.normalizedDensity(forLinearRGB: film.scan(ColorChecker.referenceLinear[index])))
            return (index, rgb(ColorScience.encodeSRGB(paper.red), ColorScience.encodeSRGB(paper.green), ColorScience.encodeSRGB(paper.blue)))
        }
    }

    private func chroma(_ grey: (index: Int, color: RGBValue)) -> Double { ChartDevelopment.grayChroma(grey.color.decodedSRGB, index: grey.index) }

    private func through(_ curve: ToneCurve, _ color: RGBValue) -> RGBValue {
        rgb(ToneCurve.values(curve.red, at: [color.red])[0], ToneCurve.values(curve.green, at: [color.green])[0],
            ToneCurve.values(curve.blue, at: [color.blue])[0])
    }

    /// Patches 20 and 23 of the chart, a light and a dark grey.
    @Test func everyGreyOfAnExpiredFilmImproves() throws {
        let greys = greys(ChartStock.expired.film)
        let solution = try TwoPointNeutral(Patch(greys[1].color), Patch(greys[4].color))
        let curve = solution.applied(to: ToneCurve())
        for grey in greys {
            let before = chroma(grey), after = chroma((grey.index, through(curve, grey.color)))
            // What was already neutral stays so.
            #expect(after < max(before, 1), "\(grey.index)")
        }
        #expect(solution.dark.after < 0.1 && solution.light.after < 0.1 && solution.dark.before > 1)
        #expect(ToneCurve(master: ToneCurve.line, red: solution.red, green: solution.green, blue: solution.blue).normalized == curve)
        // The light stays where it was, and nothing turns around.
        for grey in [greys[1], greys[4]] {
            #expect(abs(ToneZone.luminance(through(curve, grey.color)) - ToneZone.luminance(grey.color)) < 0.001)
        }
        let steps = (0...200).map { Double($0) / 200 }
        for points in [curve.red, curve.green, curve.blue] {
            let values = ToneCurve.values(points, at: steps)
            #expect(values.first == 0 && values.last == 1 && zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
        }
    }

    @Test func theOrderOfTheTwoDoesNotMatterAndTheMasterCurveStays() throws {
        let dark = Patch(rgb(0.2, 0.26, 0.21)), light = Patch(rgb(0.7, 0.64, 0.69))
        let solution = try TwoPointNeutral(light, dark)
        #expect(try solution == TwoPointNeutral(dark, light))
        #expect(solution.dark.cast == .green && solution.light.cast == .magenta)
        #expect(solution.applied(to: ToneCurve(master: CurveStyle.soft.points, red: CurveStyle.bright.points)).master == CurveStyle.soft.points)
    }

    @Test(arguments: [
        (RGBValue(red: 0.9, green: 0.1, blue: 0.1), TwoPointNeutral.Cast.red), (RGBValue(red: 0.5, green: 0.5, blue: 0.4), .yellow),
        (RGBValue(red: 0.4, green: 0.5, blue: 0.4), .green), (RGBValue(red: 0.4, green: 0.5, blue: 0.5), .cyan),
        (RGBValue(red: 0.4, green: 0.4, blue: 0.5), .blue), (RGBValue(red: 0.5, green: 0.4, blue: 0.49), .magenta),
        (RGBValue(red: 0.5, green: 0.4, blue: 0.41), .red), (RGBValue(red: 0.5, green: 0.5, blue: 0.5), .red)
    ])
    func castsHaveNames(_ color: RGBValue, _ cast: TwoPointNeutral.Cast) { #expect(TwoPointNeutral.Cast(color) == cast) }

    @Test func badPlacesAreRefused() {
        func refusal(_ a: RGBValue, _ b: RGBValue) -> TwoPointNeutral.Refusal? {
            do { _ = try TwoPointNeutral(Patch(a), Patch(b)); return nil } catch { return error }
        }
        #expect(refusal(rgb(0, 0.05, 0.04), rgb(0.7, 0.7, 0.7)) == .clipped)
        #expect(refusal(rgb(0.2, 0.2, 0.2), rgb(1, 0.97, 0.9)) == .clipped)
        #expect(refusal(rgb(.nan, 0.2, 0.2), rgb(0.7, 0.7, 0.7)) == .clipped)
        #expect(refusal(rgb(0.4, 0.4, 0.4), rgb(0.5, 0.5, 0.5)) == .tooClose)
        #expect(refusal(rgb(0.2, 0.2, 0.2), rgb(0.95, 0.5, 0.3)) == .tooFar)
        // One channel runs the other way.
        #expect(refusal(rgb(0.3, 0.2, 0.3), rgb(0.55, 0.6, 0.3)) == .tooFar)
        #expect(refusal(rgb(0.2, 0.22, 0.2), rgb(0.7, 0.68, 0.7)) == nil)
    }

    @Test func dustDoesNotCount() throws {
        var bytes: [UInt8] = []
        for y in 0..<200 {
            for x in 0..<300 {
                let dust = x == 150
                bytes += dust ? [255, 250, 245, 255] : [100, 110, 120, 255]
            }
        }
        let picture = try #require(PrintRaster(width: 300, height: 200, rgba: bytes))
        for point in [NormalizedPoint(x: 0.5, y: 0.5), NormalizedPoint(x: 0, y: 0), NormalizedPoint(x: 1, y: 1)] {
            let color = Patch.measured(in: picture, at: point).color
            #expect(abs(color.red - 100 / 255) < 1e-6 && abs(color.blue - 120 / 255) < 1e-6)
        }
    }
}
