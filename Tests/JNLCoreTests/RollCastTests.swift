import Foundation
import Testing
@testable import JNLCore

/// Rolls of the simulated C-41 film made of scenes with one subject each.
@Suite("Cast of the roll")
struct RollCastTests {
    typealias Light = (red: Double, green: Double, blue: Double)

    /// Shares of the chart's colours, by patch.
    static let scenes: [String: [Int: Double]] = [
        "street": [18: 1, 19: 2, 20: 3, 21: 3, 22: 3, 23: 3, 0: 2, 1: 2, 6: 1, 12: 1, 14: 1],
        "foliage": [3: 8, 13: 3, 10: 3, 23: 2, 22: 1], "sea": [17: 6, 2: 5, 7: 2, 19: 1], "sky": [2: 10, 19: 1],
        "sunset": [6: 5, 11: 4, 14: 3, 9: 2, 23: 2], "portrait": [1: 5, 0: 3, 21: 3, 22: 3, 2: 1],
        "snow": [18: 6, 19: 4, 2: 2], "night": [23: 12, 22: 3, 11: 1], "red wall": [14: 9, 8: 2, 21: 2]
    ]

    struct Shot {
        let film: SimulatedFilm
        let statistics: DensityStatistics
        let profile: DensityDevelopmentProfile
        var lean: RollCast.Lean? { RollCast.Lean(statistics, profile) }

        /// How far the greys of a chart shot in the same light are from neutral.
        func cast(_ balance: NeutralWhiteBalance?, greys indices: [Int] = Array(ColorChecker.grayPatchIndices)) -> Double {
            let gains = balance?.effectiveGains ?? RGBValue(red: 1, green: 1, blue: 1)
            let greys = indices.map { index in
                let paper = ChartDevelopment.paper(profile.normalizedDensity(forLinearRGB: film.scan(ColorChecker.referenceLinear[index])))
                func shown(_ value: Double, _ gain: Double) -> Double { ColorScience.decodeSRGB(min(1, ColorScience.encodeSRGB(value) * gain)) }
                return ChartDevelopment.grayChroma(RGBValue(red: shown(paper.red, gains.red), green: shown(paper.green, gains.green),
                                                            blue: shown(paper.blue, gains.blue)), index: index)
            }
            return greys.reduce(0, +) / Double(greys.count)
        }
    }

    /// A frame of the scene with clear film around it. A tinted `white` is
    /// the densest thing in it.
    static func shoot(_ scene: String, stops: Double = 0, light: Light = (1, 1, 1), film stock: SimulatedFilm = SimulatedFilm(),
                      white: RGBValue = ColorChecker.referenceLinear[18]) throws -> Shot {
        var film = stock
        film.exposureStops = stops
        film.light = light
        let width = 96, height = 64, edge = 8
        var random = SystemRandom(seed: 7)
        let parts = try #require(scenes[scene]).sorted { $0.key < $1.key }, total = parts.reduce(0) { $0 + $1.value }
        var pixels: [Float] = []
        for y in 0..<height {
            for x in 0..<width {
                let pixel: RGBValue
                if min(x, y, width - 1 - x, height - 1 - y) < edge {
                    pixel = film.unexposed
                } else if random.next() < 0.03 {
                    pixel = film.scan(white)
                } else {
                    var pick = random.next() * total
                    let patch = parts.first { pick -= $0.value; return pick <= 0 }?.key ?? parts[0].key
                    let shade = 0.25 + 0.75 * random.next(), color = ColorChecker.referenceLinear[patch]
                    pixel = film.scan(RGBValue(red: color.red * shade, green: color.green * shade, blue: color.blue * shade))
                }
                pixels += [Float(pixel.red), Float(pixel.green), Float(pixel.blue), 1]
            }
        }
        let frame = NormalizedRect(x: Double(edge) / Double(width), y: Double(edge) / Double(height),
                                   width: 1 - 2 * Double(edge) / Double(width), height: 1 - 2 * Double(edge) / Double(height))
        let statistics = try #require(LinearDensityAnalyzer.analyze(rgba: pixels, width: width, height: height, aperture: frame))
        var analysis = FilmAnalysis.fallback
        analysis.densityStatistics = statistics
        return Shot(film: film, statistics: statistics, profile: DensityDevelopmentProfile(analysis: analysis))
    }

    struct SystemRandom {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 40) / Double(1 << 24)
        }
    }

    static let names = ["street", "foliage", "sea", "sky", "portrait", "snow", "sunset", "night", "red wall"]

    static func balances(_ shots: [Shot]) -> [NeutralWhiteBalance?] {
        guard let cast = RollCast(shots.compactMap(\.lean)) else { return shots.map { _ in nil } }
        return shots.map { shot in shot.lean.flatMap { cast.whiteBalance(for: $0, headroom: 1, grade: ChartDevelopment.grade, flatFieldRevision: nil) } }
    }

    @Test("A roll of different scenes on balanced film stays as it is", arguments: ["white", "green", "warm"])
    func leavesOrdinaryRolls(_ name: String) throws {
        let light: Light = ["white": (1, 1, 1), "green": (0.82, 1.12, 0.76), "warm": (1.22, 0.98, 0.62)][name]!
        let shots = try Self.names.map { try Self.shoot($0, light: light) }
        for (name, (shot, balance)) in zip(Self.names, zip(shots, Self.balances(shots))) {
            let before = shot.cast(nil), after = shot.cast(balance)
            #expect(after < before + 3, "\(name): \(before) → \(after)")
        }
        let means = [nil, Self.balances(shots)].map { balances in
            zip(shots, balances ?? shots.map { _ in nil }).reduce(0) { $0 + $1.0.cast($1.1) } / Double(shots.count)
        }
        #expect(means[1] < means[0] + 1)
    }

    /// The whites of these frames were too blue, as on tungsten film in
    /// daylight whose layers do not follow each other.
    @Test("A cast that runs through the roll is reduced", arguments: [
        ([0.66, 0.64, 0.40], [0.20, 0.06, -1.30]), ([0.62, 0.64, 0.68], [0.3, 0, -0.6])
    ] as [([Double], [Double])])
    func reducesTheCast(gamma: [Double], speedOffset: [Double]) throws {
        var film = SimulatedFilm()
        film.gamma = .init(gamma)
        film.speedOffset = .init(speedOffset)
        let shots = try Self.names.map { try Self.shoot($0, film: film) }, balances = Self.balances(shots)
        let before = shots.reduce(0) { $0 + $1.cast(nil) }, after = zip(shots, balances).reduce(0) { $0 + $1.0.cast($1.1) }
        // Whites, neutral on this film, pay for the darker tones.
        #expect(before / Double(shots.count) > 4 && after < before, "\(before) → \(after)")
        let dark = ColorChecker.grayPatchIndices.suffix(3)
        func cast(_ balances: [NeutralWhiteBalance?]) -> Double { zip(shots, balances).reduce(0) { $0 + $1.0.cast($1.1, greys: Array(dark)) } }
        #expect(cast(balances) < cast(shots.map { _ in nil }) * 0.65)
        for case let balance? in balances {
            #expect(balance.isAutomatic == true && balance.strength == RollCast.strength && balance.gains.blue < 1)
        }
    }

    @Test("A roll of one subject says nothing about a cast", arguments: ["sea", "foliage", "sunset", "red wall"])
    func ignoresSingleSubjects(_ scene: String) throws {
        let shots = try [-1.0, -0.5, 0, 0.5, 1, 1.5].map { try Self.shoot(scene, stops: $0) }
        for (shot, balance) in zip(shots, Self.balances(shots)) { #expect(shot.cast(balance) < shot.cast(nil) + 2) }
    }

    @Test("A coloured scene is corrected no further than its roll, and a neutral one not at all")
    func needsBoth() throws {
        let roll = [(-0.06, 0.10), (-0.1, 0.27), (0, 0), (-0.02, 0.16), (-0.12, 0.06), (-0.05, 0.21), (0.04, -0.07), (-0.24, 0.48)]
        let cast = try #require(RollCast(roll.map { RollCast.Lean(red: $0.0, blue: $0.1) }))
        #expect(cast.confidence == 1 && cast.lean.blue > 0.1)
        let sky = try #require(cast.correction(for: .init(red: -0.24, blue: 0.48)))
        #expect(abs(sky.blue - cast.lean.blue * RollCast.reach * RollCast.share.blue) < 1e-9)
        #expect(cast.correction(for: .init(red: 0.04, blue: -0.07)) == nil)
        #expect(cast.correction(for: .init(red: 0, blue: 0)) == nil)
        #expect(RollCast([]) == nil)
        #expect(RollCast(Array(repeating: .init(red: -0.1, blue: 0.2), count: 30)) == nil)
    }

    @Test("Only a frame without dark tones keeps away from white")
    func headroom() throws {
        func value(_ darkest: Double, border: Bool = true) -> Double? {
            func signal(_ density: Double) -> RGBValue { RGBValue(red: 0.8 * pow(10, -density), green: 0.5 * pow(10, -density * 1.2), blue: 0.3 * pow(10, -density * 1.4)) }
            let statistics = DensityStatistics(
                filmBaseLinear: signal(0), maximumDensityLinear: signal(1), apertureSampleCount: 1000, filmBaseSampleCount: 100,
                filmBaseSource: border ? .filmBorder : .frameHighlight, shadowLinear: signal(darkest))
            var analysis = FilmAnalysis.fallback
            analysis.densityStatistics = statistics
            return SceneHeadroom.value(statistics, DensityDevelopmentProfile(analysis: analysis))
        }
        #expect(value(0) == nil && value(0.06) == nil && value(0.4, border: false) == nil)
        #expect(value(0.25) == 1.3 && value(0.45) == 1.6 && value(0.9) == 1.6)
    }

    @Test("Headroom lowers every tone alike and keeps greys grey")
    func headroomKeepsColour() throws {
        let film = SimulatedFilm()
        var analysis = FilmAnalysis.fallback
        analysis.densityStatistics = DensityStatistics(filmBaseLinear: film.unexposed, maximumDensityLinear: film.scan(ColorChecker.referenceLinear[18]),
                                                       apertureSampleCount: 1000, filmBaseSampleCount: 100, filmBaseSource: .filmBorder)
        let plain = DensityDevelopmentProfile(analysis: analysis)
        #expect(DensityDevelopmentProfile(analysis: analysis, calibration: DensityCalibration(whiteHeadroom: 1)) == plain)
        #expect(DensityCalibration(whiteHeadroom: 1).isEmpty && DensityCalibration(whiteHeadroom: .nan).isEmpty)
        let quiet = DensityDevelopmentProfile(analysis: analysis, calibration: DensityCalibration(whiteHeadroom: 2))
        for index in ColorChecker.grayPatchIndices {
            let signal = film.scan(ColorChecker.referenceLinear[index])
            let a = plain.unboundedNormalizedDensity(forLinearRGB: signal), b = quiet.unboundedNormalizedDensity(forLinearRGB: signal)
            #expect(abs(a.red - b.red * 2) < 1e-9 && abs(a.green - b.green * 2) < 1e-9 && abs(a.blue - b.blue * 2) < 1e-9)
        }
        let white = quiet.normalizedDensity(forLinearRGB: plain.denseLinear)
        #expect(abs(white.red - 0.5) < 1e-9 && abs(white.blue - 0.5) < 1e-9)
        // A chart is anchored at white.
        var chart = DensityCalibration(whiteHeadroom: 2)
        chart = chart.settingColorChart(matrix: .identity, channelSlope: RGBValue(red: 1, green: 1, blue: 1), strength: 1, fit: nil)
        #expect(DensityDevelopmentProfile(analysis: analysis, calibration: chart).denseLinear == plain.denseLinear)
    }

    @Test("Automatic values stay with their frame, headroom set by hand is copied")
    func copying() throws {
        var source = FilmAdjustments(), target = FilmAdjustments()
        var calibration = DensityCalibration()
        calibration.setHeadroom(1.4, isAutomatic: true)
        source.densityCalibration = calibration
        #expect(target.pasting(source, groups: .standard).densityCalibration == nil)
        #expect(source.pasting(target, groups: .standard).densityCalibration?.whiteHeadroom == 1.4)
        calibration.setHeadroom(1.8)
        target.densityCalibration = calibration
        #expect(source.pasting(target, groups: .standard).densityCalibration == calibration)
        #expect(source.adjustmentsForVirtualFrame.densityCalibration?.whiteHeadroom == nil)
        source.removeAutomaticBalance()
        target.removeAutomaticBalance()
        #expect(source.densityCalibration == nil && target.densityCalibration?.whiteHeadroom == 1.8)
        let old = try JSONDecoder().decode(DensityCalibration.self, from: Data("{}".utf8))
        #expect(old.resolvedHeadroom == 1 && old.isHeadroomAutomatic == nil)
    }
}
