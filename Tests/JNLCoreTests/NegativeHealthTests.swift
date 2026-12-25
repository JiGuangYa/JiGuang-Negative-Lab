import Foundation
import Testing
@testable import JNLCore

struct NegativeHealthTests {
    /// Luminances of an ordinary scene, evenly spread over six stops.
    private let scene = (0..<1000).map { 0.012 * pow(75, Double($0) / 999) }

    private func statistics(_ film: SimulatedFilm, _ scene: [Double]) -> DensityStatistics {
        let green = scene.map { film.scan(RGBValue(red: $0, green: $0, blue: $0)).green }
        return DensityStatistics(
            filmBaseLinear: film.unexposed, maximumDensityLinear: film.scan(RGBValue(red: 0.9, green: 0.9, blue: 0.9)),
            apertureSampleCount: green.count, filmBaseSampleCount: 100, filmBaseSource: .filmBorder,
            greenDensities: NegativeHealth.summary(green: green))
    }

    private func health(stops: Double = 0, kind: NegativeKind = .color, scene: [Double]? = nil,
                        _ edit: (inout SimulatedFilm) -> Void = { _ in }) throws -> NegativeHealth {
        var film = SimulatedFilm()
        film.exposureStops = stops
        edit(&film)
        return try #require(NegativeHealth(statistics(film, scene ?? self.scene), base: film.unexposed.green, kind: kind))
    }

    @Test func moreLightNeverReadsThinner() throws {
        let order = NegativeVerdict.allCases
        let results = try stride(from: -4.0, through: 4, by: 0.5).map { try health(stops: $0) }
        #expect(zip(results, results.dropFirst()).allSatisfy {
            order.firstIndex(of: $0.verdict)! <= order.firstIndex(of: $1.verdict)! && $0.densest < $1.densest && $0.bareShare >= $1.bareShare
        })
        #expect(try health(stops: -3).verdict == .thin && health().verdict == .normal && health(stops: 3).verdict == .dense)
        #expect(try health(stops: -4).bareShare > 0.2)
    }

    /// A black background is not a mistake while the subject is dense.
    @Test func darkScenesAreNotUnderexposed() throws {
        let stage = [Double](repeating: 0.0004, count: 600) + scene.suffix(400)
        let shown = try health(scene: stage)
        #expect(shown.verdict == .darkScene && abs(shown.bareShare - 0.6) < 0.06)
        #expect(try health(stops: -3.5, scene: stage).verdict == .thin)
        #expect(try health(scene: Array(scene.suffix(500))).verdict == .normal)
    }

    /// ECN-2 film is softer by design, named or not.
    @Test func cinemaFilmIsNotCalledThin() throws {
        for kind in [NegativeKind.cinema, .unknown] {
            for stops in [-0.5, 0, 0.5] {
                #expect(try health(stops: stops, kind: kind) { $0.gamma = [0.48, 0.52, 0.56] }.verdict == .normal)
            }
        }
        #expect(try health(stops: -3.5, kind: .cinema) { $0.gamma = [0.48, 0.52, 0.56] }.verdict == .thin)
    }

    @Test func veryDenseNegativesAreNamed() throws {
        let slab = DensityStatistics(
            filmBaseLinear: RGBValue(red: 0.5, green: 0.5, blue: 0.5), maximumDensityLinear: RGBValue(red: 0.001, green: 0.001, blue: 0.001),
            apertureSampleCount: 100, filmBaseSampleCount: 90, filmBaseSource: .filmBorder,
            greenDensities: NegativeHealth.summary(green: (0..<100).map { 0.5 * pow(10, -0.7 - Double($0) * 0.02) }))
        let health = try #require(NegativeHealth(slab, base: 0.5, kind: .blackAndWhite))
        #expect(health.verdict == .veryDense && abs(health.densest - 2.68) < 0.03 && health.bareShare == 0)
    }

    @Test func oldAndDamagedAnalysesHaveNoVerdict() throws {
        var old = statistics(SimulatedFilm(), scene)
        old.greenDensities = nil
        let text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(!text.contains("greenDensities"))
        #expect(try JSONDecoder().decode(DensityStatistics.self, from: Data(text.utf8)) == old)
        #expect(NegativeHealth(old, base: 0.5, kind: .color) == nil)
        old.greenDensities = [3, 2, 1]
        #expect(NegativeHealth(old, base: 0.5, kind: .color) == nil)
        old.greenDensities = Array(repeating: 500, count: 21)
        #expect(NegativeHealth(old, base: 0, kind: .color) == nil && NegativeHealth(old, base: .nan, kind: .color) == nil)
        #expect(NegativeHealth.summary(green: []) == nil)
        // Nothing in the picture below the base, whatever the noise.
        #expect(try #require(NegativeHealth(old, base: 0.2, kind: .color)).bareShare == 1)
    }

    @Test func theAnalyserKeepsTheDensities() throws {
        let width = 80, height = 60
        var rgba = [Float]()
        for y in 0..<height {
            for x in 0..<width {
                let border = y < 8 || y >= height - 8
                let light: Float = border ? 0.5 : 0.4 * pow(10, -Float(x) / Float(width))
                rgba += [light, light, light, 1]
            }
        }
        let found = try #require(LinearDensityAnalyzer.analyze(
            rgba: rgba, width: width, height: height, aperture: NormalizedRect(x: 0, y: 0.15, width: 1, height: 0.7), rowOrder: .topToBottom))
        let health = try #require(NegativeHealth(found, base: 0.5, kind: .blackAndWhite))
        #expect(abs(health.thinnest - 0.11) < 0.03 && abs(health.densest - 1.08) < 0.04)
    }

    @Test func aRollIsJudgedOnlyWithEnoughFrames() throws {
        let normal = try health(), thin = try health(stops: -4), dense = try health(stops: 3)
        let soft = try health { $0.gamma = [0.3, 0.3, 0.3] }, hard = try health { $0.gamma = [1.1, 1.1, 1.1] }
        #expect(NegativeHealth.rollNote(Array(repeating: normal, count: 5)) == nil)
        #expect(NegativeHealth.rollNote(Array(repeating: normal, count: 6)) == .even)
        // Thin negatives have little contrast too; the exposure comes first.
        #expect(NegativeHealth.rollNote(Array(repeating: thin, count: 6)) == .thin)
        #expect(NegativeHealth.rollNote([normal, normal] + Array(repeating: dense, count: 5)) == .dense)
        #expect(soft.range < 0.75 && NegativeHealth.rollNote([normal] + Array(repeating: soft, count: 6)) != .even)
        #expect(NegativeHealth.rollNote(Array(repeating: hard, count: 6)) == .hardContrast)
    }
}
