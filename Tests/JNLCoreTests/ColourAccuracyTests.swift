import Foundation
import JNLCore
import Testing

/// Synthetic classes. Kodak E-4051, E-4046 and E-7022 motivate the
/// contrast scale and orange mask (see docs/colour-accuracy.md).
enum ChartStock: String, CaseIterable {
    case portrait = "人像"
    case landscape = "风光"
    case consumer = "民用"
    case expired = "过期"

    var film: SimulatedFilm {
        switch self {
        case .portrait:
            // Gentler midtones and a higher shoulder for latitude.
            SimulatedFilm(
                gamma: [0.51, 0.55, 0.59], speedOffset: [0, 0.03, -0.03],
                toeWidth: 0.20, shoulder: 2.8, base: [0.86, 0.57, 0.36]
            )
        case .landscape:
            // Steeper, with half the original off-axis dye absorption.
            SimulatedFilm(
                gamma: [0.68, 0.74, 0.80], speedOffset: [0.01, 0.04, -0.04],
                toeWidth: 0.18, shoulder: 2.25,
                dyes: ([1, 0.05, 0.015], [0.04, 1, 0.07], [0.01, 0.06, 1])
            )
        case .consumer:
            // Stress the separation of overlapping dyes under a deeper mask.
            SimulatedFilm(
                base: [0.78, 0.46, 0.26],
                dyes: ([1, 0.13, 0.04], [0.10, 1, 0.18], [0.03, 0.16, 1])
            )
        case .expired:
            // Storage stress: extra fog and unequal speed loss, most in blue.
            SimulatedFilm(
                gamma: [0.50, 0.60, 0.67], speedOffset: [0.12, 0.24, 0.46],
                toeWidth: 0.28, shoulder: 2.1, fog: [0.10, 0.16, 0.22]
            )
        }
    }
}

enum ChartLight: String, CaseIterable {
    case white = "白光"
    case led = "绿 LED"
    case tungsten = "暖钨丝灯"

    var gains: (red: Double, green: Double, blue: Double) {
        switch self {
        case .white: (1, 1, 1)
        case .led: (0.82, 1.12, 0.76)
        case .tungsten: (1.22, 0.98, 0.62)
        }
    }
}

/// Use uniform blocks so both the calibration sample and the measured
/// positive come from exactly the same Float32 signal as the anchors.
private struct ChartFrame {
    let patches: [RGBValue]
    let analysis: FilmAnalysis

    init(film: SimulatedFilm) {
        let size = 8, rebate = 6, margin = rebate + 2
        let width = ColorChecker.columns * size + 2 * margin
        let height = ColorChecker.rows * size + 2 * margin
        let border = film.unexposed
        let surround = film.scan(RGBValue(red: 0.18, green: 0.18, blue: 0.18))
        let chart = film.chart
        var pixels: [Float] = []
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let pixel: RGBValue
                let edge = min(x, y, width - 1 - x, height - 1 - y)
                if edge >= margin {
                    let row = (y - margin) / size, column = (x - margin) / size
                    pixel = chart[row * ColorChecker.columns + column]
                } else if edge >= rebate {
                    pixel = surround
                } else {
                    pixel = border
                }
                pixels.append(Float(pixel.red))
                pixels.append(Float(pixel.green))
                pixels.append(Float(pixel.blue))
                pixels.append(1)
            }
        }
        let bytes = pixels.map { UInt8(($0 * 255).rounded()) }
        var frame = FilmFrameAnalyzer.analyze(
            rgba8: bytes, width: width, height: height, transferFunction: .linearSRGB, rowOrder: .topToBottom
        )
        frame.densityStatistics = LinearDensityAnalyzer.analyze(
            rgba: pixels, width: width, height: height, aperture: frame.aperture,
            rowOrder: .topToBottom, searchesFilmBorder: frame.hasDetectedAperture
        )
        analysis = frame
        patches = chart.indices.map { i in
            let x = margin + (i % ColorChecker.columns) * size + size / 2
            let y = margin + (i / ColorChecker.columns) * size + size / 2
            let p = (y * width + x) * 4
            return RGBValue(red: Double(pixels[p]), green: Double(pixels[p + 1]), blue: Double(pixels[p + 2]))
        }
    }

    func calibrate() throws -> DensityCalibration {
        let anchors = DensityDevelopmentProfile(analysis: analysis)
        let fit = try ColorCheckerCalibrator.solve(
            patchSignals: patches, base: anchors.baseLinear, dense: anchors.denseLinear, grade: ChartDevelopment.grade
        )
        return ChartDevelopment.calibration(fit)
    }
}

typealias ChartMetrics = (
    grayMean: Double, grayMax: Double, deltaMean: Double, deltaMax: Double,
    darkHue: Double, lightHue: Double, highlights: Int, shadows: Int
)

enum ChartPath: String, CaseIterable {
    case automatic = "自动"
    case roll = "整卷"
    case frame = "逐张"
}

typealias ChartExcursion = (amount: Double, patch: Int?)

private extension ChartFrame {
    func measure(calibration: DensityCalibration?, label: String) throws -> (ChartMetrics, ChartExcursion) {
        let profile = DensityDevelopmentProfile(analysis: analysis, calibration: calibration)
        try #require(profile.isValid, "\(label)")
        #expect(profile.filmBaseOrigin == .filmBorder, "\(label)")
        #expect((profile.channelSlope != nil) == (calibration != nil), "\(label)")

        let densities = patches.map { profile.unboundedNormalizedDensity(forLinearRGB: $0) }
        try #require(densities.allSatisfy { $0.red.isFinite && $0.green.isFinite && $0.blue.isFinite }, "\(label)")
        // An exact Dmax maps to 1 by design. Count only information lost to clamping.
        let highlights = densities.filter { max($0.red, $0.green, $0.blue) > 1 + 1e-6 }.count
        let shadows = densities.filter { min($0.red, $0.green, $0.blue) < -1e-6 }.count
        // Record even sub-threshold excursions. Patch numbers follow the published chart (1–24).
        var peak: ChartExcursion = (0, nil)
        for (index, density) in densities.enumerated() {
            let high = max(density.red, density.green, density.blue) - 1
            let low = -min(density.red, density.green, density.blue)
            if max(high, low) > peak.amount { peak = (max(high, low), index + 1) }
        }
        let rendered = patches.map { ChartDevelopment.paper(profile.normalizedDensity(forLinearRGB: $0)) }
        let ramp = ColorChecker.grayPatchIndices.map { rendered[$0].average }
        #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $0 > $1 }, "\(label) gray order")
        let chroma = ColorChecker.grayPatchIndices.map { ChartDevelopment.grayChroma(rendered[$0], index: $0) }

        let truth = ColorChecker.referenceLinear
        let matched = ColorScience.toneMatched(rendered, toGrays: truth)
        let reference = truth.map(ColorScience.lab)
        let measured = matched.map(ColorScience.lab)
        let errors = truth.indices.map { ColorScience.deltaE2000(reference[$0], measured[$0]) }
        // Hue has no meaning if the rendering loses all skin chroma.
        #expect(measured.prefix(2).allSatisfy { hypot($0.a, $0.b) > 1 }, "\(label) skin chroma")
        func hueError(_ i: Int) -> Double {
            let actual = measured[i], target = reference[i]
            let radians = atan2(actual.b, actual.a) - atan2(target.b, target.a)
            return abs(radians.remainder(dividingBy: 2 * .pi)) * 180 / .pi
        }
        let metrics: ChartMetrics = (
            chroma.reduce(0, +) / Double(chroma.count), chroma.max()!,
            errors.reduce(0, +) / Double(errors.count), errors.max()!,
            hueError(0), hueError(1), highlights, shadows
        )
        return (metrics, peak)
    }
}

@Suite("JNLCore C-41 colour accuracy")
struct ColourAccuracyTests {
    private func check(_ actual: ChartMetrics, against baseline: ChartMetrics, label: String) {
        // A small floor keeps near-zero reference errors portable across libm implementations.
        func limit(_ value: Double) -> Double { value * 1.15 + 0.3 }
        #expect(actual.grayMean <= limit(baseline.grayMean), "\(label) mean C*")
        #expect(actual.grayMax <= limit(baseline.grayMax), "\(label) max C*")
        #expect(actual.deltaMean <= limit(baseline.deltaMean), "\(label) mean ΔE00")
        #expect(actual.deltaMax <= limit(baseline.deltaMax), "\(label) max ΔE00")
        #expect(actual.darkHue <= limit(baseline.darkHue), "\(label) dark skin Δh°")
        #expect(actual.lightHue <= limit(baseline.lightHue), "\(label) light skin Δh°")
        #expect(actual.highlights <= baseline.highlights, "\(label) highlights")
        #expect(actual.shadows <= baseline.shadows, "\(label) shadows")
    }

    private func checkReferenceExposure(_ result: ChartMetrics, label: String) {
        #expect(result.deltaMean < 2.5, "\(label)")
        #expect(result.deltaMax < 5, "\(label)")
        #expect(result.grayMax < 2, "\(label)")
        #expect(max(result.darkHue, result.lightHue) < 5, "\(label)")
        #expect(result.highlights == 0 && result.shadows == 0, "\(label)")
    }

    private func checkExcursion(_ actual: ChartExcursion, against baseline: ChartExcursion, label: String) {
        let limit = baseline.amount < 1e-4 ? baseline.amount + 1e-4 : baseline.amount * 1.05
        #expect(actual.amount <= limit, "\(label) peak excursion, patch \(actual.patch ?? 0)")
        // A disappearing clip is fine. Moving a counted clip to another patch is not.
        if actual.amount > 1e-6 {
            #expect(actual.patch == baseline.patch, "\(label) peak patch")
        }
    }

    @Test("Automatic, one chart per roll, and one per frame across film, light and exposure")
    func matrix() throws {
        #expect(ChartCondition.baselines.count == 72)
        var rows = [
            "| 胶片 | 光源 | EV | 路径 | 灰 C* 均 | 灰 C* 最高 | ΔE 均 | ΔE 最高 | 深肤° | 浅肤° | 高光 | 暗部 |",
            "|---|---|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|"
        ]
        var excursions = [
            "| 胶片 | 光源 | EV | 路径 | 最大超界量 | 色块编号 |",
            "|---|---|---:|---|---:|---:|"
        ]
        var aggregates = [
            "| 胶片 | 路径 | 18 个条件平均 ΔE₀₀ | < 2.5 的条件数 |",
            "|---|---|---:|---:|"
        ]
        for stock in ChartStock.allCases {
            let roll = try ChartFrame(film: stock.film).calibrate()
            var deltas: [ChartPath: [Double]] = [:]
            for light in ChartLight.allCases {
                for ev in -2...3 {
                    var film = stock.film
                    film.light = light.gains
                    film.exposureStops = Double(ev)
                    let frame = ChartFrame(film: film)
                    let label = "\(stock.rawValue) / \(light.rawValue) / \(ev) EV"
                    try #require(frame.analysis.densityStatistics?.filmBaseSource == .filmBorder, "\(label)")
                    #expect(frame.analysis.densityStatistics?.maximumDensitySource == .densestRegion, "\(label)")
                    let condition = ChartCondition(stock, light, ev)
                    let baseline = try #require(ChartCondition.baselines[condition], "\(label)")
                    let paths: [(ChartPath, DensityCalibration?, ChartMetrics)] = [
                        (.automatic, nil, baseline.automatic),
                        (.roll, roll, baseline.roll),
                        (.frame, try frame.calibrate(), baseline.frame)
                    ]
                    for (path, calibration, reference) in paths {
                        let pathLabel = "\(label) / \(path.rawValue)"
                        let (result, peak) = try frame.measure(calibration: calibration, label: pathLabel)
                        check(result, against: reference, label: pathLabel)
                        let expected = ChartCondition.excursions[condition]?[path] ?? (0, nil)
                        checkExcursion(peak, against: expected, label: pathLabel)
                        deltas[path, default: []].append(result.deltaMean)
                        if light == .white, ev == 0, calibration != nil {
                            checkReferenceExposure(result, label: pathLabel)
                        }
                        let values = [
                            result.grayMean, result.grayMax, result.deltaMean, result.deltaMax,
                            result.darkHue, result.lightHue
                        ].map { String(format: "%.3f", $0) }.joined(separator: " | ")
                        let key = "\(stock.rawValue) | \(light.rawValue) | \(ev) | \(path.rawValue)"
                        rows.append("| \(key) | \(values) | \(result.highlights) | \(result.shadows) |")
                        if let patch = peak.patch {
                            excursions.append("| \(key) | \(String(format: "%.10g", peak.amount)) | \(patch) |")
                        }
                    }
                }
            }
            for path in ChartPath.allCases {
                let label = "\(stock.rawValue) / \(path.rawValue)"
                let values = try #require(deltas[path], "\(label)")
                try #require(values.count == 18, "\(label)")
                let mean = values.reduce(0, +) / Double(values.count)
                let below = values.filter { $0 < 2.5 }.count
                let baseline = try #require(ChartCondition.aggregates[stock]?[path], "\(label)")
                #expect(mean <= baseline.mean * 1.05, "\(label) overall mean ΔE00")
                if path != .automatic {
                    #expect(below >= baseline.below, "\(label) conditions below 2.5")
                }
                aggregates.append("| \(stock.rawValue) | \(path.rawValue) | \(String(format: "%.9f", mean)) | \(below) |")
            }
        }
        #expect(rows.count == 216 + 2)
        if let path = ProcessInfo.processInfo.environment["JNL_COLOUR_REPORT"] {
            rows += ["", "### 非零超界量", ""] + excursions + ["", "### 分组结果", ""] + aggregates
            try (rows.joined(separator: "\n") + "\n").write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        }
    }
}
