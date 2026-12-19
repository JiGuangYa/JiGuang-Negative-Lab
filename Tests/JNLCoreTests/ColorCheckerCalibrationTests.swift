import Foundation
import JNLCore
import Testing

/// A C-41 negative of a ColorChecker that is not the converter's own inverse:
/// layers differ in contrast and speed, have a soft toe and shoulder, the
/// dyes absorb in neighbouring channels and the camera filters overlap.
private struct SimulatedFilm {
    var light = (red: 1.0, green: 1.0, blue: 1.0)
    var exposureStops = 0.0
    let base = RGBValue(red: 0.85, green: 0.55, blue: 0.35)
    private let gamma = [0.58, 0.64, 0.70]
    private let speedOffset = [0.0, 0.06, -0.05]
    private let sensitivity = [[0.86, 0.12, 0.02], [0.08, 0.84, 0.08], [0.02, 0.10, 0.88]]
    private let dyes = [[1.0, 0.10, 0.03], [0.08, 1.0, 0.14], [0.02, 0.12, 1.0]]
    private let camera = [[0.90, 0.09, 0.01], [0.05, 0.89, 0.06], [0.01, 0.10, 0.89]]

    private func mix(_ m: [[Double]], _ v: [Double]) -> [Double] {
        m.map { $0[0] * v[0] + $0[1] * v[1] + $0[2] * v[2] }
    }

    /// Linear camera signal of the backlit negative for a scene colour.
    func scan(_ scene: RGBValue) -> RGBValue {
        let lit = [scene.red * light.red, scene.green * light.green, scene.blue * light.blue]
        let exposure = mix(sensitivity, lit).map { $0 * pow(2, exposureStops) }
        let dye = exposure.indices.map { channel -> Double in
            let logE = log10(max(exposure[channel], 1e-7) / 0.18) + 1.5 - speedOffset[channel]
            let toe = 0.22 * log(1 + exp(logE / 0.22))
            return 2.4 * tanh(gamma[channel] * toe / 2.4)
        }
        let density = mix(dyes, dye)
        let transmitted = [base.red, base.green, base.blue].enumerated().map { $0.element * pow(10, -density[$0.offset]) }
        let signal = mix(camera, transmitted)
        return RGBValue(red: signal[0], green: signal[1], blue: signal[2])
    }

    var unexposed: RGBValue {
        let signal = mix(camera, [base.red, base.green, base.blue])
        return RGBValue(red: signal[0], green: signal[1], blue: signal[2])
    }

    var chart: [RGBValue] { ColorChecker.referenceLinear.map(scan) }
}

@Suite("JNLCore ColorChecker calibration")
struct ColorCheckerCalibrationTests {
    private let grade = 0.88

    private func profile(_ film: SimulatedFilm, calibration: DensityCalibration? = nil) -> DensityDevelopmentProfile {
        let statistics = DensityStatistics(
            filmBaseLinear: film.unexposed,
            // The white patch is the frame's densest neutral, as the automatic
            // Dmax anchor finds it on a normal scene.
            maximumDensityLinear: film.scan(ColorChecker.referenceLinear[18]),
            apertureSampleCount: 10_000,
            filmBaseSampleCount: 1_000
        )
        let analysis = FilmAnalysis(
            aperture: NormalizedRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9),
            low: RGBValue(red: 0.1, green: 0.1, blue: 0.1),
            high: RGBValue(red: 0.9, green: 0.9, blue: 0.9),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 10_000,
            filmBaseSampleCount: 1_000,
            densityStatistics: statistics
        )
        return DensityDevelopmentProfile(analysis: analysis, calibration: calibration)
    }

    private func render(_ profile: DensityDevelopmentProfile, _ signal: RGBValue) -> RGBValue {
        let x = profile.normalizedDensity(forLinearRGB: signal)
        return RGBValue(
            red: DensityDevelopmentProfile.paperCurve(x.red, grade: grade),
            green: DensityDevelopmentProfile.paperCurve(x.green, grade: grade),
            blue: DensityDevelopmentProfile.paperCurve(x.blue, grade: grade)
        )
    }

    /// Mean CIEDE2000 of `colours` after the tone curve fitted on the chart's
    /// grays: what remains is colour error, not exposure or contrast.
    private func meanDeltaE(_ film: SimulatedFilm, _ profile: DensityDevelopmentProfile, colours: [RGBValue]? = nil) -> Double {
        let chart = ColorChecker.referenceLinear
        let truth = chart + (colours ?? [])
        let rendered = truth.map { render(profile, film.scan($0)) }
        let toned = ColorScience.toneMatched(rendered, toGrays: truth)
        let indices = colours == nil ? Array(chart.indices) : Array(chart.count..<truth.count)
        let errors = indices.map {
            ColorScience.deltaE2000(ColorScience.lab(fromLinearSRGB: truth[$0]), ColorScience.lab(fromLinearSRGB: toned[$0]))
        }
        return errors.reduce(0, +) / Double(errors.count)
    }

    private func calibrated(_ result: ColorCheckerCalibrator.Result) -> DensityCalibration {
        DensityCalibration().settingColorChart(
            matrix: result.matrix,
            channelSlope: result.channelSlope,
            strength: 1,
            fit: result.fit
        )
    }

    private var naturalColours: [RGBValue] {
        var seed: UInt64 = 0x5EED
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        return (0..<40).map { _ in
            let level = 0.05 + 0.6 * random()
            let hue = random() * 2 * .pi
            let chroma = 0.15 + 0.5 * random()
            func channel(_ offset: Double) -> Double {
                min(0.95, max(0.004, level * (1 + chroma * cos(hue + offset))))
            }
            return RGBValue(red: channel(0), green: channel(-2.094), blue: channel(2.094))
        }
    }

    @Test("Patch centers follow the four labelled corners in chart order")
    func patchGrid() {
        let corners = [
            NormalizedPoint(x: 0.2, y: 0.3), NormalizedPoint(x: 0.7, y: 0.3),
            NormalizedPoint(x: 0.7, y: 0.6), NormalizedPoint(x: 0.2, y: 0.6)
        ]
        let centers = ColorChecker.patchCenters(corners: corners)
        #expect(centers.count == 24)
        for (handle, patch) in ColorChecker.cornerPatchIndices.enumerated() {
            #expect(abs(centers[patch].x - corners[handle].x) < 1e-12)
            #expect(abs(centers[patch].y - corners[handle].y) < 1e-12)
        }
        #expect(abs(centers[1].x - 0.3) < 1e-12 && abs(centers[6].y - 0.4) < 1e-12)
        // A chart photographed sideways: dark skin at the bottom-left.
        let sideways = [corners[3], corners[0], corners[1], corners[2]]
        #expect(ColorChecker.patchCenters(corners: sideways)[0] == corners[3])
        #expect(ColorChecker.patchCenters(corners: []).isEmpty)
    }

    @Test("Patch centers of a chart seen at an angle are projected, not evenly spaced")
    func patchGridInPerspective() {
        // The chart plane seen by a camera above its near edge: a point at
        // (u, v) on the chart lands at depth 1 + 2v, so the far edge is a
        // third as wide as the near one.
        func project(_ u: Double, _ v: Double) -> NormalizedPoint {
            let depth = 1 + 2 * v
            return NormalizedPoint(x: 0.5 + (u - 0.5) * 0.6 / depth, y: 0.2 + 0.9 * v / depth)
        }
        let corners = [project(0, 0), project(1, 0), project(1, 1), project(0, 1)]
        let centers = ColorChecker.patchCenters(corners: corners)
        for row in 0..<ColorChecker.rows {
            for column in 0..<ColorChecker.columns {
                let expected = project(Double(column) / 5, Double(row) / 3)
                let center = centers[row * ColorChecker.columns + column]
                #expect(abs(center.x - expected.x) < 1e-9 && abs(center.y - expected.y) < 1e-9)
            }
        }
        // Even spacing would put the second row a third of the way down the
        // image of the chart; the near rows take more room and it sits at
        // three fifths, nearer where even spacing puts the third row.
        let secondRow = (centers[6].y - corners[0].y) / (corners[3].y - corners[0].y)
        #expect(abs(secondRow - 0.6) < 1e-9)

        // Corners in a line span no quadrilateral: still 24 finite points.
        let degenerate = [
            NormalizedPoint(x: 0.1, y: 0.1), NormalizedPoint(x: 0.5, y: 0.5),
            NormalizedPoint(x: 0.9, y: 0.9), NormalizedPoint(x: 0.3, y: 0.3)
        ]
        let fallback = ColorChecker.patchCenters(corners: degenerate)
        #expect(fallback.count == 24 && fallback.allSatisfy { $0.x.isFinite && $0.y.isFinite })

        // Three corners in a line with the fourth below: the projection is
        // finite but folds the grid; the corners are spaced evenly instead,
        // so the bottom row still runs between the two bottom handles.
        let folded = [
            NormalizedPoint(x: 0.2, y: 0.3), NormalizedPoint(x: 0.5, y: 0.3),
            NormalizedPoint(x: 0.8, y: 0.3), NormalizedPoint(x: 0.5, y: 0.7)
        ]
        let spaced = ColorChecker.patchCenters(corners: folded)
        #expect(abs(spaced[20].x - (0.5 + 0.3 * 0.4)) < 1e-12 && abs(spaced[20].y - (0.7 - 0.4 * 0.4)) < 1e-12)
        // Crossed-over corners are not a chart either.
        let crossed = [corners[0], corners[2], corners[1], corners[3]]
        let crossedCenters = ColorChecker.patchCenters(corners: crossed)
        #expect(crossedCenters.count == 24 && crossedCenters.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    @Test("Calibration fixes crosstalk on the chart and on colours it never saw")
    func calibrationImprovesColour() throws {
        let film = SimulatedFilm()
        let plain = profile(film)
        let result = try ColorCheckerCalibrator.solve(
            patchSignals: film.chart,
            base: plain.baseLinear,
            dense: plain.denseLinear,
            grade: grade
        )
        #expect(result.fit.uncalibratedMeanDeltaE > 6)
        #expect(result.fit.meanDeltaE < 2.5)
        #expect(result.fit.maxDeltaE < 5)
        // The matrix stays physically modest and in the renderer's form.
        for row in [result.matrix.row0, result.matrix.row1, result.matrix.row2] {
            #expect(abs(row.red + row.green + row.blue - 1) < 1e-9)
        }
        #expect(abs(result.channelSlope.green - 1) < 1e-12)

        let corrected = profile(film, calibration: calibrated(result))
        #expect(corrected.channelSlope != nil)
        let chartError = meanDeltaE(film, corrected)
        #expect(abs(chartError - result.fit.meanDeltaE) < 0.05)
        let unseenBefore = meanDeltaE(film, plain, colours: naturalColours)
        let unseenAfter = meanDeltaE(film, corrected, colours: naturalColours)
        #expect(unseenBefore > 5 && unseenAfter < 2.5)
    }

    @Test("A roll calibration holds for other exposures and a different light")
    func calibrationTransfersAcrossFrames() throws {
        let chartFrame = SimulatedFilm()
        let anchors = profile(chartFrame)
        let result = try ColorCheckerCalibrator.solve(
            patchSignals: chartFrame.chart,
            base: anchors.baseLinear,
            dense: anchors.denseLinear,
            grade: grade
        )
        var under = SimulatedFilm()
        under.exposureStops = -1.5
        var over = SimulatedFilm()
        over.exposureStops = 2
        var tungsten = SimulatedFilm()
        tungsten.light = (red: 1.22, green: 0.98, blue: 0.62)
        for frame in [under, over, tungsten] {
            let before = meanDeltaE(frame, profile(frame))
            let after = meanDeltaE(frame, profile(frame, calibration: calibrated(result)))
            #expect(after < 3)
            #expect(after < before / 2)
        }
    }

    @Test("Strength blends to the uncalibrated render and old JSON stays uncalibrated")
    func strengthAndCompatibility() throws {
        let film = SimulatedFilm()
        let plain = profile(film)
        let result = try ColorCheckerCalibrator.solve(
            patchSignals: film.chart, base: plain.baseLinear, dense: plain.denseLinear, grade: grade
        )
        var off = calibrated(result)
        off.crosstalkStrength = 0
        let sample = film.scan(ColorChecker.referenceLinear[13])
        #expect(profile(film, calibration: off).normalizedDensity(forLinearRGB: sample) == plain.normalizedDensity(forLinearRGB: sample))

        let legacy = Data(#"{"crosstalkStrength":0.5,"crosstalkMatrix":{"row0":{"red":1,"green":0,"blue":0},"row1":{"red":0,"green":1,"blue":0},"row2":{"red":0,"green":0,"blue":1}}}"#.utf8)
        let decoded = try JSONDecoder().decode(DensityCalibration.self, from: legacy)
        #expect(!decoded.hasColorChartCalibration && decoded.channelSlope == nil)
        #expect(profile(film, calibration: decoded).channelSlope == nil)

        let roundTrip = try JSONDecoder().decode(
            DensityCalibration.self,
            from: JSONEncoder().encode(calibrated(result))
        )
        #expect(roundTrip.hasColorChartCalibration && roundTrip.colorChart?.meanDeltaE == result.fit.meanDeltaE)

        // Clearing the chart keeps Dmin/Dmax references.
        let reference = DensityReference(linearRGB: film.unexposed)
        let withBase = DensityCalibration(filmBase: reference).settingColorChart(
            matrix: result.matrix, channelSlope: result.channelSlope, strength: 1, fit: result.fit
        )
        let cleared = withBase.settingColorChart(matrix: nil, channelSlope: nil, strength: nil, fit: nil)
        #expect(cleared.filmBase == reference && !cleared.hasColorChartCalibration && !cleared.isEmpty)
        #expect(DensityCalibration().isEmpty)
    }

    @Test("Misplaced or reversed charts are rejected with a reason")
    func rejectsBadSamples() {
        let film = SimulatedFilm()
        let plain = profile(film)
        let chart = film.chart
        // Handles placed on a mirrored chart: white and black trade places.
        let mirrored = chart.indices.map { chart[($0 / 6) * 6 + 5 - $0 % 6] }
        #expect(throws: ColorCheckerCalibrationError.grayRampReversed) {
            try ColorCheckerCalibrator.solve(
                patchSignals: mirrored, base: plain.baseLinear, dense: plain.denseLinear, grade: grade
            )
        }
        // Handles rotated by 180°: the gray row reads coloured patches.
        #expect(throws: ColorCheckerCalibrationError.grayRampNotMonotonic) {
            try ColorCheckerCalibrator.solve(
                patchSignals: Array(chart.reversed()), base: plain.baseLinear, dense: plain.denseLinear, grade: grade
            )
        }
        var scrambled = chart
        scrambled.swapAt(19, 22)
        #expect(throws: ColorCheckerCalibrationError.grayRampNotMonotonic) {
            try ColorCheckerCalibrator.solve(
                patchSignals: scrambled, base: plain.baseLinear, dense: plain.denseLinear, grade: grade
            )
        }
        let flat = Array(repeating: film.scan(RGBValue(red: 0.18, green: 0.18, blue: 0.18)), count: 24)
        #expect(throws: (any Error).self) {
            try ColorCheckerCalibrator.solve(
                patchSignals: flat, base: plain.baseLinear, dense: plain.denseLinear, grade: grade
            )
        }
        #expect(throws: ColorCheckerCalibrationError.invalidSamples) {
            try ColorCheckerCalibrator.solve(
                patchSignals: Array(chart.prefix(10)), base: plain.baseLinear, dense: plain.denseLinear, grade: grade
            )
        }
    }
}
