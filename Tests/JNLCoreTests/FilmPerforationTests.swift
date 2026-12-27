import Foundation
import Testing
@testable import JNLCore

/// Camera scans of 35 mm film that show the perforations, as a copy stand with
/// a holder makes them: the bare light shines through the holes and clips.
@Suite("JNLCore film perforations")
struct FilmPerforationTests {
    /// A strip on 256 × 192 pixels, 5.2 of them to a millimetre, the top row first.
    private struct Scan {
        var base = RGBValue(red: 0.83, green: 0.36, blue: 0.10)
        /// What Core Image makes of a clipped Nikon RAW.
        var light = RGBValue(red: 1.07, green: 1.0, blue: 1.02)
        var picture: (Double, Double) -> RGBValue = { u, v in RGBValue(red: 0.2 + 0.3 * u, green: 0.06 + 0.1 * v, blue: 0.012 + 0.02 * u) }
        var hasHoles = true
        /// A gap beside the end of the film, in pixels.
        var gap = 0
        /// Brightness at the edge of the light relative to its middle.
        var falloff = 1.0
        /// Light scattered around the holes, up to this much either way.
        var stray = 0.0

        func rgba(sideways: Bool = false) -> [Float] {
            let width = 256, height = 192, scale = 5.2
            let film = (x: 30.0, y: 5.0, maxX: 230.0, maxY: 187.0)
            var values = [RGBValue]()
            for y in 0..<height { for x in 0..<width {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let across = (py - film.y) / scale, along = (px - film.x) / scale
                var value = RGBValue(red: 0.02, green: 0.01, blue: 0.005)
                if px > film.x, px < film.maxX, py > film.y, py < film.maxY {
                    value = base
                    let hole = along.truncatingRemainder(dividingBy: 4.75)
                    if hasHoles, hole > 1.4, hole < 3.38, (2.0...4.8).contains(across) || (30.2...33.0).contains(across) {
                        value = light
                    } else if (5.5...29.5).contains(across), (1.2...37.2).contains(along) {
                        value = picture((along - 1.2) / 36, (across - 5.5) / 24)
                    }
                } else if px >= film.maxX, px < film.maxX + Double(gap), py > film.y, py < film.maxY { value = light }
                let edge = max(abs(px - 128) / 128, abs(py - 96) / 96), dim = 1 - (1 - falloff) * edge * edge
                let extra = stray * sin(along * 1.9) * exp(-max(0, 9 - abs(across - 17.5)) - max(0, abs(across - 17.5) - 17.5))
                values.append(RGBValue(red: value.red * dim + extra, green: value.green * dim + extra, blue: value.blue * dim + extra))
            } }
            if sideways {
                // Turned a quarter, squeezed into the same raster like any other scan.
                let old = values
                values = (0..<width * height).map { i in
                    let x = i % width, y = i / width
                    return old[(height - 1 - x * height / width) * width + y * width / height]
                }
            }
            return values.flatMap { [Float($0.red), Float($0.green), Float($0.blue), 1] }
        }

        /// The whole way of the renderers, from a loose or missing frame.
        func analysis(sideways: Bool = false, confidence: Double = 0.5, aperture: NormalizedRect? = nil) -> FilmAnalysis {
            var result = FilmAnalysis.fallback
            result.confidence = confidence
            // Along the film, and into one row of holes.
            result.aperture = aperture ?? (sideways
                ? NormalizedRect(x: 0.04, y: 0.12, width: 0.90, height: 0.78) : NormalizedRect(x: 0.12, y: 0.04, width: 0.78, height: 0.90))
            result.measureDensities(rgba: rgba(sideways: sideways), width: 256, height: 192, on: nil)
            return result
        }
    }

    private func expect(_ value: RGBValue, near truth: RGBValue, within share: Double = 0.02) {
        #expect(abs(value.red / truth.red - 1) < share)
        #expect(abs(value.green / truth.green - 1) < share)
        #expect(abs(value.blue / truth.blue - 1) < share)
    }

    @Test("Coloured, clipped light through the holes is not taken for clear film", arguments: [false, true])
    func holesTellTheBase(sideways: Bool) throws {
        let scan = Scan(), result = scan.analysis(sideways: sideways)
        let statistics = try #require(result.densityStatistics)
        #expect(statistics.filmBaseSource == .filmBorder)
        expect(statistics.filmBaseLinear, near: scan.base)
        // The frame reached into a row of holes and lies on the picture now.
        let frame = result.aperture, limits = sideways ? (frame.x, frame.maxX) : (frame.y, frame.maxY)
        #expect(limits.0 > 0.15 && limits.0 < 0.20)
        #expect(limits.1 > 0.80 && limits.1 < 0.85)
        let highlight = try #require(statistics.apertureHighlightLinear)
        #expect(highlight.blue < 0.04)
    }

    @Test("Nor is the light of a gap beside the film, with or without holes", arguments: [true, false])
    func gapBesideTheFilm(hasHoles: Bool) throws {
        var scan = Scan()
        scan.gap = 6
        scan.hasHoles = hasHoles
        let statistics = try #require(scan.analysis().densityStatistics)
        #expect(statistics.filmBaseSource == .filmBorder)
        expect(statistics.filmBaseLinear, near: scan.base)
    }

    @Test("A bright scan with a clipped red keeps its base")
    func clippedRed() throws {
        var scan = Scan()
        scan.base = RGBValue(red: 1.05, green: 0.50, blue: 0.13)
        let statistics = try #require(scan.analysis().densityStatistics)
        #expect(statistics.filmBaseSource == .filmBorder)
        expect(statistics.filmBaseLinear, near: scan.base)
    }

    @Test("Stray light in the little blue of a dense mask does not hide the clear film", arguments: [false, true])
    func denseMaskInStrayLight(sideways: Bool) throws {
        let film = RGBValue(red: 0.38, green: 0.146, blue: 0.045)
        let scan = Scan(base: film, light: RGBValue(red: 0.88, green: 0.92, blue: 0.97),
                        picture: { u, v in RGBValue(red: 0.1 + 0.15 * u, green: 0.03 + 0.05 * v, blue: 0.004 + 0.01 * u) }, stray: 0.025)
        let found = try #require(FilmPerforations.find(rgba: scan.rgba(sideways: sideways), width: 256, height: 192))
        #expect(found.count >= 12)
        // A tenth of this blue is half a percent of the light.
        expect(found.base, near: film, within: 0.12)
        let statistics = try #require(scan.analysis(sideways: sideways).densityStatistics)
        #expect(statistics.filmBaseSource == .filmBorder)
        expect(statistics.filmBaseLinear, near: film, within: 0.12)
    }

    @Test("A black-and-white film is told from its neutral holes")
    func clearBase() throws {
        var scan = Scan()
        scan.base = RGBValue(red: 0.72, green: 0.71, blue: 0.73)
        scan.picture = { u, v in let light = 0.08 + 0.3 * u * v; return RGBValue(red: light, green: light, blue: light) }
        let statistics = try #require(scan.analysis().densityStatistics)
        #expect(statistics.filmBaseSource == .filmBorder)
        expect(statistics.filmBaseLinear, near: scan.base)
    }

    @Test("A light that falls off towards the holes does not darken the base of the picture")
    func falloff() throws {
        var scan = Scan()
        scan.falloff = 0.88
        // Much of the picture is unexposed.
        let clear = scan.base
        scan.picture = { u, _ in u < 0.7 ? clear : RGBValue(red: 0.3, green: 0.1, blue: 0.02) }
        let statistics = try #require(scan.analysis().densityStatistics)
        #expect(statistics.filmBaseSource == .filmBorder)
        expect(statistics.filmBaseLinear, near: scan.base, within: 0.04)
    }

    @Test("Without a found frame the rows of holes still give one")
    func holesGiveTheFrame() {
        let result = Scan().analysis(confidence: 0, aperture: .nearlyFullFrame)
        #expect(result.hasDetectedAperture)
        #expect(result.aperture.y > 0.15 && result.aperture.maxY < 0.85)
    }

    @Test("Contour tracing does not alter analysis outputs")
    func contourOptInKeepsAnalysisMaskIdentical() throws {
        let scan = Scan(), rgba = scan.rgba(), aperture = scan.analysis().aperture
        let plain = try #require(FilmPerforations.find(rgba: rgba, width: 256, height: 192))
        let traced = try #require(FilmPerforations.find(
            rgba: rgba, width: 256, height: 192, includeOutlines: true,
            aperture: aperture
        ))
        #expect(plain.base == traced.base)
        #expect(plain.baseSampleCount == traced.baseSampleCount)
        #expect(plain.pictureLimits == traced.pictureLimits)
        #expect(plain.openLight == traced.openLight)
        #expect(plain.count == traced.count)
    }

    @Test("Bright spots in a picture are not perforations")
    func pictureWithoutHoles() {
        var scan = Scan()
        scan.hasHoles = false
        #expect(FilmPerforations.find(rgba: scan.rgba(), width: 256, height: 192) == nil)
        // A row of lamps: equal, but at unequal distances and without film around.
        scan.picture = { u, v in
            let lamps = [0.10, 0.18, 0.41, 0.52, 0.83]
            return lamps.contains { abs($0 - u) < 0.02 } && abs(v - 0.4) < 0.05
                ? RGBValue(red: 0.8, green: 0.35, blue: 0.095) : RGBValue(red: 0.2, green: 0.07, blue: 0.015)
        }
        #expect(FilmPerforations.find(rgba: scan.rgba(), width: 256, height: 192) == nil)
        let result = scan.analysis()
        #expect(result.densityStatistics?.filmBaseSource == .filmBorder)
    }
}
