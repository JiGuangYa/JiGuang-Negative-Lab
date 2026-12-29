import Foundation
import JNLCore
import Testing

@Suite("Shadows on cropped negatives with verified copy exposures")
struct SharedRangeShadowTests {
    /// The darkest 60% of the photo is one surface. It may be a shade of
    /// grey or a colour, and is never a sample of the unexposed film.
    private func scan(_ shadow: RGBValue, gain: Double, border: Bool) throws -> FilmAnalysis {
        let film = SimulatedFilm()
        let clear = film.unexposed, shade = film.scan(shadow)
        let white = film.scan(ColorChecker.referenceLinear[18])
        let middle = film.scan(ColorChecker.referenceLinear[20])
        let margin = border ? 8 : 0, width = 64 + 2 * margin, height = 48 + 2 * margin
        let aperture = NormalizedRect(x: Double(margin) / Double(width), y: Double(margin) / Double(height),
                                      width: 64 / Double(width), height: 48 / Double(height))
        var rgba = [Float]()
        for y in -margin..<(48 + margin) {
            for x in -margin..<(64 + margin) {
                let outside = !(0..<64).contains(x) || !(0..<48).contains(y)
                let s = outside ? clear : x < 38 ? shade : x < 56 ? middle : white
                rgba.append(contentsOf: [Float(s.red * gain), Float(s.green * gain), Float(s.blue * gain), 1])
            }
        }
        var a = FilmAnalysis.fallback
        a.aperture = aperture
        a.confidence = border ? 1 : 0
        a.rawDecodeRevision = .extendedHighlights
        let session = DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / 100, apertureFNumber: 8, isoSpeed: 100)
        a.measureDensities(rgba: rgba, width: width, height: height, on: nil, session: session)
        let stats = try #require(a.densityStatistics)
        #expect(stats.filmBaseSource == (border ? .filmBorder : .frameHighlight))
        return a
    }

    @Test("When the tags are accurate, cropping clear film must preserve real shadow colour and brightness")
    func matchesVisibleBorder() throws {
        let grey = RGBValue(red: 0.013, green: 0.013, blue: 0.013)
        let blue = RGBValue(red: 0.003, green: 0.005, blue: 0.017)
        let siblings = try [0.25, 0.40, 0.65, 0.90].map { try scan(grey, gain: $0, border: true) }
        for shade in [grey, blue] {
            let visible = try scan(shade, gain: 0.55, border: true)
            let crop = try scan(shade, gain: 0.55, border: false)
            let stats = try #require(crop.densityStatistics)
            let ref = try #require(RollDensityReference.make(from: siblings, flatFieldRevision: nil, scanSession: stats.scanSession))
            #expect(ref.base(for: stats, flatFieldRevision: nil) == nil)
            let prediction = try #require(ref.base(for: stats, flatFieldRevision: nil, use: .sharedRange))
            let scans = (siblings + [crop]).enumerated().map {
                RollScan(id: UUID(), number: $0.offset + 1, statistics: $0.element.densityStatistics)
            }
            let range = try #require(SharedDensityRange(scans, flatFieldRevision: nil))
            let shared = try #require(range.anchors(for: stats, isBlackAndWhite: false))
            #expect(shared.base == prediction)
            let measured = try #require(visible.densityStatistics)
            #expect(abs(shared.base.green / measured.filmBaseLinear.green - 1) < 0.000_001)

            let signal = try #require(stats.shadowLinear)
            let expected = DensityDevelopmentProfile(analysis: visible)
            let actual = DensityDevelopmentProfile(analysis: crop, calibration: DensityCalibration(
                filmBase: DensityReference(linearRGB: shared.base), maximumDensity: DensityReference(linearRGB: shared.maximum)))
            func shadow(_ profile: DensityDevelopmentProfile) -> ColorScience.Lab {
                ColorScience.lab(fromLinearSRGB: ChartDevelopment.paper(profile.normalizedDensity(forLinearRGB: signal)))
            }
            #expect(shadow(expected).l > 1)
            #expect(ColorScience.deltaE2000(shadow(expected), shadow(actual)) < 0.01)
        }
    }
}
