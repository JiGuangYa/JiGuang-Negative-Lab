import Foundation
import Testing
@testable import JNLCore

/// Rolls of the simulated C-41 film whose frames show white, or nothing white.
@Suite("Roll white reference")
struct RollWhiteReferenceTests {
    static let white = ColorChecker.referenceLinear[18]
    static let yellow = ColorChecker.referenceLinear[15]
    static let red = ColorChecker.referenceLinear[14]
    static let sky = ColorChecker.referenceLinear[2]

    /// The densest thing in a frame decides its automatic white.
    static func profile(_ densest: RGBValue, stops: Double = 0, light: (red: Double, green: Double, blue: Double) = (1, 1, 1),
                        border: Bool = true) -> DensityDevelopmentProfile {
        var film = SimulatedFilm()
        film.exposureStops = stops
        film.light = light
        var analysis = FilmAnalysis.fallback
        analysis.densityStatistics = DensityStatistics(
            filmBaseLinear: film.unexposed, maximumDensityLinear: film.scan(densest), apertureSampleCount: 1000,
            filmBaseSampleCount: border ? 100 : 0, filmBaseSource: border ? .filmBorder : .frameHighlight)
        return DensityDevelopmentProfile(analysis: analysis)
    }

    /// How far the greys of the chart are from neutral.
    static func cast(_ profile: DensityDevelopmentProfile, _ film: SimulatedFilm = SimulatedFilm()) -> Double {
        let greys = ColorChecker.grayPatchIndices.map { index in
            ChartDevelopment.grayChroma(ChartDevelopment.paper(profile.normalizedDensity(forLinearRGB: film.scan(ColorChecker.referenceLinear[index]))), index: index)
        }
        return greys.reduce(0, +) / Double(greys.count)
    }

    static func corrected(_ densest: RGBValue, by reference: RollWhiteReference) -> DensityDevelopmentProfile? {
        let own = profile(densest)
        guard let white = reference.maximumDensity(for: own) else { return nil }
        var analysis = FilmAnalysis.fallback
        analysis.densityStatistics = DensityStatistics(filmBaseLinear: own.baseLinear, maximumDensityLinear: white,
                                                       apertureSampleCount: 1000, filmBaseSampleCount: 100, filmBaseSource: .filmBorder)
        return DensityDevelopmentProfile(analysis: analysis)
    }

    @Test("A frame without white loses its cast, frames with white stay as they are")
    func correctsColouredFrames() throws {
        let whites = [-1.0, 0, 1, 2].map { Self.profile(Self.white, stops: $0) }
        let reference = try #require(RollWhiteReference(whites + [Self.profile(Self.yellow), Self.profile(Self.red)]))
        #expect(reference.contributingFrames == 4)
        #expect(whites.allSatisfy { reference.maximumDensity(for: $0) == nil })
        for colour in [Self.yellow, Self.red] {
            let before = Self.cast(Self.profile(colour)), after = Self.cast(try #require(Self.corrected(colour, by: reference)))
            #expect(before > 3 && after < before / 2, "\(before) → \(after)")
        }
    }

    @Test("Whites under warm or green light count as whites")
    func toleratesLight() throws {
        let reference = try #require(RollWhiteReference([0.0, 0.5, 1].map { Self.profile(Self.white, stops: $0) }))
        #expect(reference.maximumDensity(for: Self.profile(Self.white, light: (1.22, 0.98, 0.62))) == nil)
        #expect(reference.maximumDensity(for: Self.profile(Self.white, light: (0.82, 1.12, 0.76))) == nil)
    }

    @Test("The densest channel keeps its white point")
    func clipsNothingNew() throws {
        let reference = try #require(RollWhiteReference([0.0, 0.5, 1].map { Self.profile(Self.white, stops: $0) }))
        let own = Self.profile(Self.yellow), next = try #require(Self.corrected(Self.yellow, by: reference))
        let densest = next.unboundedNormalizedDensity(forLinearRGB: own.denseLinear)
        #expect(abs(max(densest.red, densest.green, densest.blue) - 1) < 1e-6)
    }

    @Test("Few, thin, borderless or disagreeing frames give no reference")
    func needsAgreement() {
        let white = Self.profile(Self.white)
        #expect(RollWhiteReference([]) == nil)
        #expect(RollWhiteReference([white, white]) == nil)
        #expect(RollWhiteReference([white, Self.profile(Self.yellow), Self.profile(Self.red), Self.profile(Self.sky)]) == nil)
        #expect(RollWhiteReference(Array(repeating: Self.profile(Self.white, border: false), count: 5)) == nil)
        #expect(RollWhiteReference(Array(repeating: Self.profile(ColorChecker.referenceLinear[23], stops: -3), count: 5)) == nil)
    }
}
