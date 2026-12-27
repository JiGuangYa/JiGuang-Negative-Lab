import Foundation
import Testing
@testable import JNLCore

@Suite("Roll consistency")
struct RollConsistencyTests {
    /// A frame of the simulated film as the analyser would measure it.
    private func scan(
        _ number: Int, stops: Double = 0, kelvin: Double = 5500, light: Double = 1, border: Bool = true,
        session: DensityScanSession? = nil, scene: Double = 1, exposureSessionID: UUID? = nil
    ) -> RollScan {
        var film = SimulatedFilm()
        film.exposureStops = stops
        film.light = Self.illuminant(kelvin)
        func lit(_ value: RGBValue) -> RGBValue {
            RGBValue(red: value.red * light, green: value.green * light, blue: value.blue * light)
        }
        let grey = { (value: Double) in lit(film.scan(RGBValue(red: value, green: value, blue: value))) }
        let shadow = grey(0.02 * scene)
        return RollScan(id: UUID(), number: number, statistics: DensityStatistics(
            filmBaseLinear: border ? lit(film.unexposed) : shadow, maximumDensityLinear: grey(0.9),
            apertureSampleCount: 1000, filmBaseSampleCount: border ? 100 : 0,
            filmBaseSource: border ? .filmBorder : .frameHighlight, apertureHighlightLinear: shadow, scanSession: session
        ), exposureSessionID: exposureSessionID)
    }

    /// Exposure of the three layers under a black body, equal in the green.
    private static func illuminant(_ kelvin: Double) -> (red: Double, green: Double, blue: Double) {
        func light(_ nanometres: Double) -> Double {
            1 / (pow(nanometres, 5) * (exp(1.438_8e7 / nanometres / kelvin) - 1))
        }
        func gain(_ nanometres: Double) -> Double {
            light(nanometres) / 1e-20 / (1 / (pow(nanometres, 5) * (exp(1.438_8e7 / nanometres / 5500) - 1)) / 1e-20)
        }
        return (gain(600) / gain(540), 1, gain(450) / gain(540))
    }

    private func near(_ value: Double, _ expected: Double, _ tolerance: Double) -> Bool { abs(value - expected) < tolerance }

    @Test("An even roll has nothing to point out")
    func evenRoll() {
        let report = RollConsistencyReport((1...12).map { scan($0) })
        #expect(report.measuredCount == 12)
        #expect(report.outliers.isEmpty)
        #expect(report.drift == nil)
        #expect(report.frames.allSatisfy { abs($0.exposure!) < 1e-9 && abs($0.baseDensity!) < 1e-9 && abs($0.warmth!) < 1e-6 })
        #expect(report.frames[0].cast.map { abs($0.red - $0.blue) < 1e-9 } == true)
    }

    @Test("A flickering light source shows in the clear film, not in the exposure")
    func flicker() throws {
        let report = RollConsistencyReport((1...12).map { scan($0, light: $0 == 4 ? 0.8 : $0 == 9 ? 1.25 : 1) })
        #expect(report.outliers.map(\.number) == [4, 9])
        #expect(report.frames[3].issues == [.dimBase])
        #expect(report.frames[8].issues == [.brightBase])
        #expect(try near(#require(report.frames[3].baseDensity), 0.0969, 0.001))
        #expect(try near(#require(report.frames[3].exposure), 0, 0.01))
    }

    @Test("Known camera settings are taken out, unknown ones are kept apart")
    func cameraSettings() {
        func session(_ time: Double, _ iso: Double? = 100, camera: String = "X") -> DensityScanSession {
            DensityScanSession(camera: camera, exposureTimeSeconds: time, apertureFNumber: 8, isoSpeed: iso)
        }
        // A longer exposure brightens the scan; the film is the same.
        let changed = RollConsistencyReport((1...10).map {
            $0 > 6 ? scan($0, light: 2, session: session(0.02)) : scan($0, session: session(0.01))
        })
        #expect(changed.outliers.isEmpty)
        #expect(changed.measuredCount == 10)
        // Two frames from another camera have nothing to be compared with.
        let mixed = RollConsistencyReport((1...10).map {
            scan($0, light: $0 > 8 ? 3 : 1, session: session(0.01, camera: $0 > 8 ? "Y" : "X"))
        })
        #expect(mixed.measuredCount == 8)
        #expect(mixed.outliers.isEmpty)
        #expect(mixed.frames[9].baseDensity == nil && mixed.frames[9].exposure == nil)
    }

    @Test("Thin and dense frames are found in stops", arguments: [true, false])
    func exposure(border: Bool) throws {
        let stops = [0, 0.3, -0.3, 0, -3, 0.2, 0, 3, -0.2, 0]
        let report = RollConsistencyReport(stops.enumerated().map { scan($0 + 1, stops: $1, border: border) })
        #expect(report.frames[4].issues == [.underexposed])
        #expect(report.frames[7].issues == [.overexposed])
        #expect(report.outliers.count == 2)
        #expect(try near(#require(report.frames[7].exposure), 3, 0.8))
        // The toe compresses what a thin negative lost.
        #expect(try near(#require(report.frames[4].exposure), -2.2, 1))
        #expect((report.frames[0].baseDensity == nil) == !border)
    }

    @Test("Another colour of light is found and measured in mired")
    func castOfLight() throws {
        let report = RollConsistencyReport((1...12).map { scan($0, kelvin: $0 == 3 ? 3200 : $0 == 10 ? 9500 : 5500) })
        #expect(report.frames[2].issues == [.warm])
        #expect(report.frames[9].issues == [.cool])
        #expect(report.outliers.count == 2)
        for (frame, kelvin) in [(2, 3200.0), (9, 9500.0)] {
            let warmth: Double = try #require(report.frames[frame].warmth)
            let expected: Double = 1e6 / kelvin - 1e6 / 5500
            #expect(abs(warmth - expected) < 15)
            // Neither lamp is green nor magenta.
            let tint: Double = try #require(report.frames[frame].tint)
            #expect(abs(tint) < 5)
        }
        let cast = try #require(report.frames[2].cast)
        #expect(cast.red > cast.green && cast.green > cast.blue)
    }

    @Test("Black-and-white frames are compared for brightness only")
    func blackAndWhite() {
        var scans = (1...12).map { scan($0, stops: $0 == 5 ? 3 : 0, kelvin: $0 == 3 ? 3200 : 5500) }
        for index in scans.indices { scans[index].isBlackAndWhite = true }
        let report = RollConsistencyReport(scans)
        #expect(report.frames[4].issues == [.overexposed] && report.outliers.count == 1)
        #expect(report.frames.allSatisfy { $0.warmth == nil && $0.tint == nil && $0.exposure != nil })
    }

    @Test("A light source that fades along the roll is a drift")
    func drift() throws {
        let report = RollConsistencyReport((0..<24).map { scan($0 + 1, light: 1 - Double($0) * 0.006) })
        #expect(try near(#require(report.drift), 0.047, 0.01))
        #expect(!report.outliers.contains { $0.issues.contains(.brightBase) && $0.issues.contains(.dimBase) })
    }

    @Test("Too few frames and frames without a measurement stay empty")
    func incomplete() {
        #expect(RollConsistencyReport([]).frames.isEmpty)
        let pair = RollConsistencyReport([scan(1), scan(2, stops: 4)])
        #expect(pair.measuredCount == 0 && pair.outliers.isEmpty)
        var scans = (1...6).map { scan($0) }
        scans[2].statistics = nil
        let report = RollConsistencyReport(scans)
        #expect(report.measuredCount == 5)
        #expect(report.frames[2].exposure == nil && report.frames[2].cast == nil)
        #expect(report.frames.map(\.number) == Array(1...6))
    }

    @Test("Measured film base decides whether exposure changed")
    func measuredBaseDecidesExposureHint() throws {
        func session(_ seconds: Double) -> DensityScanSession {
            DensityScanSession(camera: "X", exposureTimeSeconds: seconds, apertureFNumber: 8, isoSpeed: 100)
        }
        let drifted = RollConsistencyReport((1...6).map { number in
            let late = number > 3
            return scan(number, light: late ? 0.65 : 1, session: session(late ? 1 / 200 : 1 / 80))
        })
        let hint = try #require(drifted.exposureHint)
        #expect(hint.setting == .filmBase && hint.rangeEV > 0.5 && hint.rangeEV < 0.8 && hint.changedFrameIDs.count == 3)
        #expect(hint.shutterMinimum == 1 / 200 && hint.shutterMaximum == 1 / 80)

        // A shutter change compensated by the lamp leaves the clear film
        // unchanged, so it is not a warning.
        let compensated = RollConsistencyReport((1...6).map { number in
            scan(number, session: session(number > 3 ? 1 / 200 : 1 / 80))
        })
        #expect(compensated.exposureHint == nil)

        // With no usable border, EXIF is the only evidence available.
        let noBorder = RollConsistencyReport((1...6).map { number in
            scan(number, border: false, session: session(number > 3 ? 1 / 200 : 1 / 80))
        })
        #expect(noBorder.exposureHint?.setting == .shutter)
    }

    @Test("The newest tether frame is compared with earlier frames")
    func latestTetherHint() {
        let settings = DensityScanSession(camera: "X", exposureTimeSeconds: 1 / 80, apertureFNumber: 8, isoSpeed: 100)
        for earlier in [3, 5, 20] {
            let equal = (0...earlier).map { number in scan(number, light: 1, session: settings) }
            #expect(RollConsistencyReport.latestExposureHint(equal) == nil)
            let changed = (0...earlier).map { number in scan(number, light: number == earlier ? 0.5 : 1, session: settings) }
            #expect(RollConsistencyReport.latestExposureHint(changed)?.changedFrameIDs.last == changed.last?.id)
        }
    }

    @Test("A constant shutter with a drifting base still produces a hint")
    func constantShutterBaseDrift() throws {
        let settings = DensityScanSession(camera: "X", exposureTimeSeconds: 1 / 80, apertureFNumber: 8, isoSpeed: 100)
        let report = RollConsistencyReport((1...6).map { number in
            scan(number, light: number > 3 ? 0.65 : 1, session: settings)
        })
        #expect(report.exposureHint?.setting == .filmBase)
        #expect(report.exposureHint?.shutterMinimum == 1 / 80 && report.exposureHint?.shutterMaximum == 1 / 80)
    }

    @Test("One wrong border does not create a roll hint")
    func oneWrongBorder() {
        let settings = DensityScanSession(camera: "X", exposureTimeSeconds: 1 / 80, apertureFNumber: 8, isoSpeed: 100)
        let report = RollConsistencyReport((1...6).map { number in
            scan(number, light: number == 4 ? 0.5 : 1, session: settings)
        })
        #expect(report.exposureHint == nil)
    }

    @Test("Tether hint is scoped to its session")
    func tetherSessionScope() {
        let settings = DensityScanSession(camera: "X", exposureTimeSeconds: 1 / 80, apertureFNumber: 8, isoSpeed: 100)
        let first = UUID(), second = UUID()
        let scans = (1...6).map { number in
            scan(number, light: number > 3 ? 0.65 : 1, session: settings, exposureSessionID: number > 3 ? second : first)
        }
        #expect(RollConsistencyReport(scans).exposureHint == nil)
    }

    @Test("Missing aperture does not create a false exposure hint")
    func missingAperture() throws {
        func session(_ seconds: Double) -> DensityScanSession {
            DensityScanSession(camera: "X", exposureTimeSeconds: seconds, apertureFNumber: nil, isoSpeed: 100)
        }
        let report = RollConsistencyReport((1...6).map { number in
            scan(number, border: false, session: session(number > 3 ? 1 / 200 : 1 / 80))
        })
        #expect(report.exposureHint?.setting == .shutter)
    }

    @Test("A roll with many different scenes does not flag them all")
    func variedRoll() {
        let stops = [0.4, -0.8, 1.1, -0.3, 0.9, -1.1, 0.2, 0.6, -0.5, 1.3, -0.9, 0, 0.7, -0.2, 0.5]
        let report = RollConsistencyReport(stops.enumerated().map {
            scan($0 + 1, stops: $1, scene: 1 + Double($0 % 4))
        })
        #expect(report.outliers.count <= 1)
        #expect(report.limits.exposure <= 2)
    }
}
