import Foundation
import Testing
@testable import JNLCore

@Suite("Measured film bases at different copy exposures")
struct RollExposureTests {
    // R, G, B, reciprocal shutter seconds, ISO. No aperture tags.
    private static let a: [[Double]] = [
        [0.7969, 0.3602, 0.1037, 60, 100], [0.7217, 0.3222, 0.0934, 80, 100],
        [0.7939, 0.3528, 0.1017, 60, 100], [0.8719, 0.388, 0.1106, 60, 100],
        [0.7207, 0.3247, 0.0943, 80, 100], [0.7299, 0.3254, 0.0977, 80, 100],
        [0.7634, 0.3418, 0.1026, 80, 100], [0.787, 0.3524, 0.1068, 60, 100],
        [0.9461, 0.4253, 0.1283, 50, 100], [0.6872, 0.3077, 0.0912, 80, 100],
        [0.6742, 0.3042, 0.0904, 80, 100], [0.6888, 0.306, 0.0933, 80, 100],
        [0.4247, 0.1891, 0.057, 125, 100], [0.4259, 0.1904, 0.058, 125, 100],
        [0.4432, 0.1987, 0.0609, 125, 100], [0.6994, 0.3163, 0.0944, 80, 100],
        [0.6681, 0.3011, 0.0915, 80, 100], [0.668, 0.2975, 0.0922, 80, 100],
        [0.6543, 0.2949, 0.0913, 80, 100], [0.6545, 0.2947, 0.0907, 80, 100],
        [0.6637, 0.2985, 0.09, 80, 100], [0.711, 0.3216, 0.0955, 80, 100],
        [0.5579, 0.2477, 0.0752, 100, 100], [0.5982, 0.2665, 0.0797, 100, 100],
        [0.6826, 0.3035, 0.092, 80, 100], [0.7598, 0.3366, 0.1013, 80, 100],
        [0.8549, 0.3819, 0.1143, 60, 100], [0.5766, 0.2561, 0.0775, 100, 100],
        [0.7752, 0.3455, 0.1049, 60, 100], [0.7703, 0.3436, 0.1042, 60, 100],
        [0.7282, 0.3256, 0.0986, 80, 100], [0.6223, 0.2763, 0.084, 80, 100],
        [0.7618, 0.3404, 0.1039, 60, 100], [0.5526, 0.2497, 0.0767, 100, 100],
        [0.6744, 0.3041, 0.0925, 80, 100],
    ]

    private static let b: [[Double]] = [
        [0.9656, 0.4395, 0.1063, 60, 100], [0.8796, 0.386, 0.0974, 80, 100],
        [0.9708, 0.4375, 0.1077, 60, 100], [0.8748, 0.3878, 0.098, 80, 100],
        [0.8874, 0.3894, 0.102, 80, 100], [0.9274, 0.4125, 0.1069, 80, 100],
        [0.9552, 0.4294, 0.1109, 60, 100], [1.0984, 0.5391, 0.1281, 50, 100],
        [0.8351, 0.3662, 0.1024, 80, 100], [0.8226, 0.3619, 0.0948, 80, 100],
        [0.8412, 0.3656, 0.0966, 80, 100], [0.5153, 0.221, 0.0582, 125, 100],
        [0.5179, 0.2233, 0.0595, 125, 100], [0.5374, 0.2322, 0.0622, 125, 100],
        [0.8496, 0.3808, 0.0989, 80, 100], [0.8118, 0.3572, 0.0946, 80, 100],
        [0.815, 0.3526, 0.096, 80, 100], [0.8024, 0.3511, 0.0956, 80, 100],
        [0.8019, 0.3506, 0.0955, 80, 100], [0.8136, 0.3549, 0.0936, 80, 100],
        [0.895, 0.4003, 0.1014, 80, 100], [0.6781, 0.2907, 0.0767, 100, 100],
        [0.7291, 0.3137, 0.081, 100, 100], [0.8363, 0.363, 0.0963, 80, 100],
        [0.9327, 0.4127, 0.1061, 80, 100], [0.7014, 0.3001, 0.0798, 100, 100],
        [0.9535, 0.4225, 0.1104, 60, 100], [0.9535, 0.4236, 0.1091, 60, 100],
        [0.8944, 0.3951, 0.101, 80, 100], [0.7544, 0.3254, 0.0864, 80, 100],
        [0.9297, 0.4138, 0.1083, 60, 100], [0.6701, 0.2924, 0.08, 100, 100],
        [0.8229, 0.3603, 0.0947, 80, 100],
    ]

    private static let c: [[Double]] = [
        [1.4141, 0.4736, 0.3171, 60, 100], [1.4287, 0.4749, 0.321, 60, 100],
        [1.4697, 0.4841, 0.3291, 60, 100], [1.1765, 0.3875, 0.2656, 80, 100],
        [1.1646, 0.3835, 0.2612, 80, 100], [1.1687, 0.384, 0.26, 80, 100],
        [0.7879, 0.2628, 0.1783, 200, 100], [0.4914, 0.167, 0.1122, 640, 100],
        [0.5691, 0.1924, 0.1331, 640, 100], [0.5806, 0.1918, 0.1321, 640, 100],
        [0.5928, 0.1998, 0.1365, 640, 100], [0.5918, 0.1964, 0.1351, 640, 100],
        [0.458, 0.153, 0.1032, 640, 100], [0.5894, 0.1965, 0.1356, 640, 100],
        [0.5723, 0.1923, 0.1312, 640, 100],
    ]

    private static func borders(_ rows: [[Double]]) -> [DensityStatistics] {
        rows.map { row in
            let base = RGBValue(red: row[0], green: row[1], blue: row[2])
            return DensityStatistics(
                filmBaseLinear: base, maximumDensityLinear: base.scaled(by: 0.04),
                apertureSampleCount: 1000, filmBaseSampleCount: 100, filmBaseSource: .filmBorder,
                scanSession: DensityScanSession(camera: "Camera", exposureTimeSeconds: 1 / row[3], isoSpeed: row[4]),
                rollBaseRevision: DensityStatistics.currentRollBaseRevision)
        }
    }

    private static func range(_ frames: [DensityStatistics]) -> SharedDensityRange? {
        let scans = frames.enumerated().map { index, stats in RollScan(id: UUID(), number: index + 1, statistics: stats) }
        return SharedDensityRange(scans, flatFieldRevision: nil)
    }

    @Test("A and B retain their ranges, C can share only measured brightness")
    func measuredRolls() throws {
        for (name, rows, accepted) in [("A", Self.a, 35), ("B", Self.b, 31), ("C", Self.c, 15)] {
            let borders = Self.borders(rows)
            let old = Self.range(borders.map { stats in
                var old = stats
                old.rollBaseRevision = nil
                return old
            })
            #expect((old != nil) == (name != "C"))
            let shared = Self.range(borders)
            #expect(shared?.setups.first?.frames == accepted, "\(name)")
            guard let shared else { continue }
            for stats in borders {
                let anchors = shared.anchors(for: stats, isBlackAndWhite: false)
                if old?.anchors(for: stats, isBlackAndWhite: false) != nil { #expect(anchors != nil) }
                if let anchors { #expect(anchors.base.green == stats.filmBaseLinear.green) }
            }
            var crop = borders[0]
            crop.filmBaseSource = .frameHighlight
            crop.filmBaseSampleCount = 0
            crop.scanSession?.exposureTimeSeconds = 1 / 70
            crop.apertureHighlightLinear = RGBValue(red: 0.03, green: 0.02, blue: 0.006)
            crop.maximumDensityLinear = RGBValue(red: 0.015, green: 0.01, blue: 0.003)
            let analyses = borders.map { stats -> FilmAnalysis in
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = stats
                return analysis
            }
            let ref = RollDensityReference.make(from: analyses, flatFieldRevision: nil, scanSession: crop.scanSession)
            let automatic = ref?.base(for: crop, flatFieldRevision: nil)
            #expect((automatic != nil) == (name != "C"))
            #expect(shared.anchors(for: crop, isBlackAndWhite: false)?.base == automatic)
            if name == "C" {
                // The explicit range needs a valid whole-series fit,
                // including for crops at repeated shutter settings.
                for session in Set(borders.compactMap(\.scanSession)) {
                    crop.scanSession = session
                    #expect(shared.anchors(for: crop, isBlackAndWhite: false) == nil)
                }
            }
        }
    }

    @Test("An exact shutter median survives a failed cross-exposure fit")
    func exactSessionWithoutQuorum() throws {
        let borders = Self.borders(Self.c)
        let analyses = borders.map { stats -> FilmAnalysis in
            var value = FilmAnalysis.fallback
            value.densityStatistics = stats
            return value
        }
        let exact = try #require(borders.first?.scanSession)
        let same = analyses.filter { $0.densityStatistics?.scanSession == exact }
        #expect(same.count == 3)
        let original = try #require(RollDensityReference.make(from: same, flatFieldRevision: nil, scanSession: exact))
        let whole = try #require(RollDensityReference.make(from: analyses, flatFieldRevision: nil, scanSession: exact))
        var crop = borders[0]
        crop.filmBaseSource = .frameHighlight
        crop.filmBaseSampleCount = 0
        crop.apertureHighlightLinear = RGBValue(red: 0.7, green: 0.2, blue: 0.15)
        for rule in [DensityStatistics.currentRollBaseRevision, nil] {
            crop.rollBaseRevision = rule
            let base = try #require(whole.base(for: crop, flatFieldRevision: nil))
            #expect(base.red.bitPattern == original.filmBaseLinear.red.bitPattern)
            #expect(base.green.bitPattern == original.filmBaseLinear.green.bitPattern)
            #expect(base.blue.bitPattern == original.filmBaseLinear.blue.bitPattern)
        }
        crop.rollBaseRevision = DensityStatistics.currentRollBaseRevision
        crop.scanSession?.exposureTimeSeconds = 1 / 70
        let other = RollDensityReference.make(from: analyses, flatFieldRevision: nil, scanSession: crop.scanSession)
        #expect(other?.base(for: crop, flatFieldRevision: nil) == nil)
    }

    @Test("A colour outlier that passed the old range keeps its old anchor")
    func legacyOutlier() throws {
        var rows = Self.borders([
            [0.30, 0.20, 0.10, 100, 100], [0.60, 0.40, 0.20, 50, 100],
            [0.15, 0.10, 0.05, 200, 100], [0.30, 0.20, 0.10, 100, 100],
            [0.282, 0.212, 0.10, 100, 100]
        ])
        let range = try #require(Self.range(rows))
        let outlier = try #require(rows.last)
        // Red and green are within 6% separately, but R/G differs by 11%.
        #expect(range.setups.first?.exposure?.measuredBase(outlier) == nil)
        let after = try #require(range.anchors(for: outlier, isBlackAndWhite: false))
        for index in rows.indices { rows[index].rollBaseRevision = nil }
        let old = try #require(Self.range(rows))
        let before = try #require(old.anchors(for: rows[4], isBlackAndWhite: false))
        #expect(after.base == before.base && after.maximum == before.maximum)
    }

    @Test("Predict each green signal from the remaining borders only")
    func leaveOneOut() throws {
        func summary(_ values: [Double]) -> [Double] {
            let ordered = values.sorted()
            return [LinearDensityAnalyzer.median(values), ordered[Int(ceil(Double(values.count) * 0.9)) - 1], ordered.last!]
        }
        let cases: [(String, [[Double]], [Double])] = [
            ("A", Self.a, [5.154639, 15.437003, 19.506463, 0.022160, 0.062345, 0.077391]),
            ("B", Self.b, [5.095023, 12.657196, 16.904302, 0.021582, 0.055952, 0.067830])
        ]
        for (name, rows, expected) in cases {
            let borders = Self.borders(rows)
            var ratios = [Double]()
            for index in borders.indices {
                var others = borders
                let held = others.remove(at: index)
                let base = try #require(RollExposure(others)?.predictedBase(held.scanSession))
                ratios.append(base.green / held.filmBaseLinear.green)
            }
            let errors = summary(ratios.map { abs($0 - 1) * 100 }) + summary(ratios.map { abs(log10($0)) })
            for (value, reference) in zip(errors, expected) { #expect(abs(value - reference) < 0.000001, "\(name)") }
        }
    }
}
