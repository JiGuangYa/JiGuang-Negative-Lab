import Foundation
import Testing
@testable import JNLCore

@Suite("Shared film base and density range")
struct SharedDensityRangeTests {
    static let grey = ColorChecker.referenceLinear[21], white = RollWhiteReferenceTests.white

    static func scan(_ densest: RGBValue, stops: Double = 0, backlight: Double = 1, border: Bool = true,
                     session: DensityScanSession? = nil) -> RollScan {
        var film = SimulatedFilm()
        film.exposureStops = stops
        film.base *= backlight
        return RollScan(id: UUID(), number: 1, statistics: DensityStatistics(
            filmBaseLinear: border ? film.unexposed : film.scan(RGBValue(red: 0.05, green: 0.05, blue: 0.05)),
            maximumDensityLinear: film.scan(densest), apertureSampleCount: 1000, filmBaseSampleCount: border ? 100 : 0,
            filmBaseSource: border ? .filmBorder : .frameHighlight,
            apertureHighlightLinear: film.scan(RGBValue(red: 0.05, green: 0.05, blue: 0.05)), scanSession: session))
    }

    static func profile(_ anchors: (base: RGBValue, maximum: RGBValue)) -> DensityDevelopmentProfile {
        var analysis = FilmAnalysis.fallback
        analysis.densityStatistics = DensityStatistics(filmBaseLinear: anchors.base, maximumDensityLinear: anchors.maximum,
                                                       apertureSampleCount: 1000, filmBaseSampleCount: 100, filmBaseSource: .filmBorder)
        return DensityDevelopmentProfile(analysis: analysis)
    }

    @Test("A quiet frame stays quiet, a bright one keeps its white")
    func keepsTheDifferences() throws {
        let scans = [-0.5, 0, 0, 0.5].map { Self.scan(Self.white, stops: $0) } + [Self.scan(Self.grey), Self.scan(Self.white, stops: 2)]
        let range = try #require(SharedDensityRange(scans, flatFieldRevision: nil))
        #expect(range.setups.count == 1 && range.setups[0].frames == 6)
        func brightest(_ index: Int) throws -> Double {
            let statistics = try #require(scans[index].statistics)
            let anchors = try #require(range.anchors(for: statistics, isBlackAndWhite: false))
            let value = Self.profile(anchors).unboundedNormalizedDensity(forLinearRGB: statistics.maximumDensityLinear)
            return max(value.red, value.green, value.blue)
        }
        // On its own every frame would reach 1.
        #expect(try brightest(4) < 0.8)
        #expect(try brightest(1) > 0.9)
        #expect(abs(try brightest(5) - 1) < 1e-6)
        for index in scans.indices { #expect(try brightest(index) < 1 + 1e-6) }
    }

    @Test("A frame under another light keeps its own range")
    func leavesOutliersOut() throws {
        let odd = Self.scan(Self.white, backlight: 0.8)
        let range = try #require(SharedDensityRange([0, 0.2, 0.4, 0.6].map { Self.scan(Self.white, stops: $0) } + [odd], flatFieldRevision: nil))
        #expect(range.setups[0].frames == 4)
        let statistics = try #require(odd.statistics)
        #expect(range.anchors(for: statistics, isBlackAndWhite: false) == nil)
        // Another film altogether.
        #expect(range.anchors(for: statistics, isBlackAndWhite: true) == nil)
    }

    @Test("Exposure of the camera is taken into account")
    func followsTheShutter() throws {
        func session(_ time: Double) -> DensityScanSession {
            DensityScanSession(camera: "Camera", exposureTimeSeconds: time, apertureFNumber: 8, isoSpeed: 100)
        }
        let scans = (0..<3).map { Self.scan(Self.white, stops: Double($0) * 0.2, session: session(0.01)) }
        let range = try #require(SharedDensityRange(scans, flatFieldRevision: nil))
        let longer = Self.scan(Self.white, backlight: 2, session: session(0.02)), statistics = try #require(longer.statistics)
        let anchors = try #require(range.anchors(for: statistics, isBlackAndWhite: false))
        #expect(abs(anchors.base.green / statistics.filmBaseLinear.green - 1) < 1e-6)
    }

    @Test("A frame without an edge takes the base of the others")
    func helpsFramesWithoutBorder() throws {
        let scans = (0..<3).map { Self.scan(Self.white, stops: Double($0) * 0.2) }
        let range = try #require(SharedDensityRange(scans, flatFieldRevision: nil))
        let bare = try #require(Self.scan(Self.white, border: false).statistics)
        let anchors = try #require(range.anchors(for: bare, isBlackAndWhite: false))
        #expect(abs(anchors.base.red / SimulatedFilm().unexposed.red - 1) < 1e-6)
    }

    @Test("Few, borderless or unmeasured frames share nothing")
    func needsEnoughFrames() {
        let scan = Self.scan(Self.white)
        #expect(SharedDensityRange([], flatFieldRevision: nil) == nil)
        #expect(SharedDensityRange([scan, scan], flatFieldRevision: nil) == nil)
        #expect(SharedDensityRange(Array(repeating: Self.scan(Self.white, border: false), count: 5), flatFieldRevision: nil) == nil)
        #expect(SharedDensityRange(Array(repeating: RollScan(id: UUID(), number: 1, statistics: nil, isBlackAndWhite: false), count: 5), flatFieldRevision: nil) == nil)
    }

    @Test("It is stored and read again")
    func roundTrip() throws {
        var range = try #require(SharedDensityRange((0..<3).map { Self.scan(Self.white, stops: Double($0) * 0.2) }, flatFieldRevision: UUID()))
        range.leftOut = [UUID()]
        #expect(try JSONDecoder().decode(SharedDensityRange.self, from: JSONEncoder().encode(range)) == range)
    }
}
