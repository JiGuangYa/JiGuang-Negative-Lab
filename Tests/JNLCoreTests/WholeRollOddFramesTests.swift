import Foundation
import Testing
@testable import JNLCore

/// Whole-roll probes use a scanner exposure factor that multiplies every
/// signal. `SimulatedFilm.exposureStops` remains the exposure when the picture
/// was taken and is kept at zero for scanner-exposure experiments.
@Suite("Whole-roll odd-frame probes")
struct WholeRollOddFramesTests {
    private static let grade = 0.88
    private static let scenes: [RGBValue] = [
        ColorChecker.referenceLinear[18], ColorChecker.referenceLinear[19],
        ColorChecker.referenceLinear[20], ColorChecker.referenceLinear[21],
        ColorChecker.referenceLinear[22], ColorChecker.referenceLinear[23],
        ColorChecker.referenceLinear[0], ColorChecker.referenceLinear[6],
        ColorChecker.referenceLinear[11], ColorChecker.referenceLinear[14],
        ColorChecker.referenceLinear[15], ColorChecker.referenceLinear[2]
    ]
    private static let neutralWhite = ColorChecker.referenceLinear[18]
    private static let warmLight = (red: 1.22, green: 0.98, blue: 0.62)

    private struct Frame {
        var film: SimulatedFilm
        var analysis: FilmAnalysis
        var scanGain: Double
        var border: Bool
        var scene: RGBValue
        var clippedRed: Bool
        var blank: Bool
        var label: String

        func scan(_ scene: RGBValue) -> RGBValue {
            if blank { return film.unexposed.scaled(by: scanGain) }
            var value = film.scan(scene).scaled(by: scanGain)
            if clippedRed { value.red = min(1, value.red) }
            return value
        }
    }

    private struct Probe {
        var goodMean: Double
        var goodMax: Double
        var oddMean: Double
        var oddMax: Double
        var autoMean: Double
        var autoMax: Double
        var baseContributors: Int
        var whiteContributors: Int
        var castConfidence: Double
        var shared: Bool
    }

    private func analysis(film: SimulatedFilm, scanGain: Double, border: Bool,
                          maximumScene: RGBValue, middleScene: RGBValue, darkScene: RGBValue,
                          baseOverride: RGBValue? = nil, clippedRed: Bool = false,
                          blank: Bool = false) -> FilmAnalysis {
        let scan: (RGBValue) -> RGBValue = { value in
            if blank { return film.unexposed.scaled(by: scanGain) }
            var result = film.scan(value).scaled(by: scanGain)
            if clippedRed { result.red = min(1, result.red) }
            return result
        }
        let base = baseOverride ?? scan(film.unexposed)
        let highlight = scan(maximumScene)
        let statistics = DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: highlight,
            apertureSampleCount: 1_000,
            filmBaseSampleCount: border ? 100 : 0,
            filmBaseSource: border ? .filmBorder : .frameHighlight,
            apertureHighlightLinear: border ? nil : scan(darkScene),
            shadowLinear: scan(darkScene),
            middleLinear: scan(middleScene)
        )
        return FilmAnalysis(
            aperture: NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            low: RGBValue(red: 0.1, green: 0.1, blue: 0.1),
            high: RGBValue(red: 0.9, green: 0.9, blue: 0.9),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 1_000,
            filmBaseSampleCount: border ? 100 : 0,
            densityStatistics: statistics
        )
    }

    private func frame(
        index: Int,
        border: Bool = true,
        stock: SimulatedFilm = SimulatedFilm(),
        scanGain: Double = 1,
        scene: RGBValue? = nil,
        maximumScene: RGBValue? = nil,
        darkScene: RGBValue = ColorChecker.referenceLinear[23],
        fog: Double = 0,
        light: (red: Double, green: Double, blue: Double) = (1, 1, 1),
        clippedRed: Bool = false, blank: Bool = false, label: String = "good"
    ) -> Frame {
        var film = stock
        film.exposureStops = 0
        film.light = light
        film.fog = .init(repeating: fog)
        let chosen = scene ?? Self.scenes[index % Self.scenes.count]
        let maxScene = maximumScene ?? (index % 3 == 0 ? Self.neutralWhite : chosen)
        var base = border ? film.unexposed.scaled(by: scanGain) : film.scan(darkScene).scaled(by: scanGain)
        if blank { base = film.unexposed.scaled(by: scanGain) }
        if clippedRed { base.red = min(1, base.red) }
        return Frame(
            film: film,
            analysis: analysis(film: film, scanGain: scanGain, border: border, maximumScene: maxScene,
                              middleScene: chosen, darkScene: darkScene, baseOverride: base,
                              clippedRed: clippedRed, blank: blank),
            scanGain: scanGain,
            border: border,
            scene: chosen,
            clippedRed: clippedRed,
            blank: blank,
            label: label
        )
    }

    private func render(_ frame: Frame, samples: [RGBValue] = Self.scenes,
                        roll: RollDensityReference? = nil, white: RollWhiteReference? = nil,
                        cast: RollCast? = nil, headroom: Double? = nil,
                        manualBase: RGBValue? = nil) -> [RGBValue] {
        var calibration = DensityCalibration()
        if let headroom { calibration.setHeadroom(headroom, isAutomatic: true) }
        if let manualBase { calibration.filmBase = DensityReference(linearRGB: manualBase) }
        var profile = DensityDevelopmentProfile(
            analysis: frame.analysis,
            calibration: calibration.isEmpty ? nil : calibration,
            rollReference: roll
        )
        if let white, let max = white.maximumDensity(for: profile) {
            var adjusted = frame.analysis
            adjusted.densityStatistics?.maximumDensityLinear = max
            profile = DensityDevelopmentProfile(
                analysis: adjusted,
                calibration: calibration.isEmpty ? nil : calibration,
                rollReference: roll
            )
        }
        let balance: NeutralWhiteBalance? = cast.flatMap { cast in
            frame.analysis.densityStatistics.flatMap { statistics in
                RollCast.Lean(statistics, profile).flatMap {
                    cast.whiteBalance(for: $0, headroom: headroom ?? 1, grade: Self.grade, flatFieldRevision: nil)
                }
            }
        }
        return samples.map { scene in
            let density = profile.normalizedDensity(forLinearRGB: frame.scan(scene))
            var output = RGBValue(
                red: DensityDevelopmentProfile.paperCurve(density.red, grade: Self.grade),
                green: DensityDevelopmentProfile.paperCurve(density.green, grade: Self.grade),
                blue: DensityDevelopmentProfile.paperCurve(density.blue, grade: Self.grade)
            )
            if let balance { output = LocalAdjustmentProcessor.applyNeutralWhiteBalance(to: output, correction: balance) }
            return output
        }
    }

    private func delta(_ a: [RGBValue], _ b: [RGBValue]) -> (Double, Double) {
        let values = zip(a, b).map {
            ColorScience.deltaE2000(ColorScience.lab(fromLinearSRGB: $0.0), ColorScience.lab(fromLinearSRGB: $0.1))
        }
        return (values.reduce(0, +) / Double(values.count), values.max() ?? 0)
    }

    private func references(_ frames: [Frame]) -> (
        base: RollDensityReference?, white: RollWhiteReference?, cast: RollCast?, shared: SharedDensityRange?
    ) {
        let base = RollDensityReference.make(from: frames.map(\.analysis), flatFieldRevision: nil)
        let profiles = frames.map { DensityDevelopmentProfile(analysis: $0.analysis) }
        let white = RollWhiteReference(profiles)
        let cast = RollCast(frames.compactMap { frame in
            frame.analysis.densityStatistics.flatMap {
                RollCast.Lean($0, DensityDevelopmentProfile(analysis: frame.analysis))
            }
        })
        let scans = frames.enumerated().map { index, frame in
            RollScan(id: UUID(), number: index + 1, statistics: frame.analysis.densityStatistics)
        }
        return (base, white, cast, SharedDensityRange(scans, flatFieldRevision: nil))
    }

    private func probe(_ baseline: [Frame], _ odd: [Frame], ideal: [Frame]? = nil,
                       useWhite: Bool = true, useCast: Bool = true) throws -> Probe {
        let base = references(baseline), changed = references(baseline + odd)
        let old = baseline.map {
            render($0, roll: base.base, white: useWhite ? base.white : nil, cast: useCast ? base.cast : nil)
        }
        let next = baseline.map {
            render($0, roll: changed.base, white: useWhite ? changed.white : nil, cast: useCast ? changed.cast : nil)
        }
        let moved = zip(old, next).map(delta)
        let oddValues = zip(odd, ideal ?? odd).map { actual, expected in
            delta(
                render(expected, samples: [expected.scene], roll: base.base,
                       white: useWhite ? base.white : nil, cast: useCast ? base.cast : nil),
                render(actual, samples: [actual.scene], roll: changed.base,
                       white: useWhite ? changed.white : nil, cast: useCast ? changed.cast : nil)
            )
        }
        let auto = baseline.map {
            delta(render($0, samples: Self.scenes), render($0, roll: base.base,
                white: useWhite ? base.white : nil, cast: useCast ? base.cast : nil))
        }
        return Probe(
            goodMean: moved.map(\.0).reduce(0, +) / Double(max(1, moved.count)),
            goodMax: moved.map(\.1).max() ?? 0,
            oddMean: oddValues.map(\.0).reduce(0, +) / Double(max(1, oddValues.count)),
            oddMax: oddValues.map(\.1).max() ?? 0,
            autoMean: auto.map(\.0).reduce(0, +) / Double(max(1, auto.count)),
            autoMax: auto.map(\.1).max() ?? 0,
            baseContributors: changed.base?.contributingFrameCount ?? 0,
            whiteContributors: changed.white?.contributingFrames ?? 0,
            castConfidence: changed.cast?.confidence ?? 0,
            shared: changed.shared != nil
        )
    }

    private func borderlessFactorSweep() throws -> (rows: [String], relations: [Bool]) {
        let scene = ColorChecker.referenceLinear[20]
        let border = frame(index: 0, border: true, scene: scene, maximumScene: Self.neutralWhite, light: Self.warmLight)
        let base = try #require(border.analysis.densityStatistics?.filmBaseLinear)
        let thresholds: [(String, RGBValue)] = [
            ("0.03", ColorChecker.referenceLinear[23]),
            ("0.09", ColorChecker.referenceLinear[22]),
            ("0.19", ColorChecker.referenceLinear[21])
        ]
        var rows = [
            "",
            "| darkest tone | fallback mean | fallback max | -0.5 mean | -0.5 max | -0.25 mean | -0.25 max | -0.1 mean | -0.1 max | +0.1 mean | +0.1 max | +0.25 mean | +0.25 max | +0.5 mean | +0.5 max |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
        ]
        var relations: [Bool] = []
        for (label, darkest) in thresholds {
            let crop = frame(index: 0, border: false, scene: scene, maximumScene: Self.neutralWhite,
                             darkScene: darkest, light: Self.warmLight)
            let samples = ColorChecker.referenceLinear.filter { $0.average >= darkest.average }
            let correct = render(crop, samples: samples, manualBase: base)
            let fallback = delta(render(crop, samples: samples), correct)
            let errors = [-0.5, -0.25, -0.1, 0.1, 0.25, 0.5].map { ev -> (Double, Double) in
                let wrong = base.scaled(by: pow(2, ev))
                return delta(render(crop, samples: samples, manualBase: wrong), correct)
            }
            relations.append(errors[0].0 * 3 < fallback.0 && errors[5].0 * 3 < fallback.0)
            let numbers = [fallback, errors[0], errors[1], errors[2], errors[3], errors[4], errors[5]]
                .flatMap { [String($0.0), String($0.1)] }
            rows.append("| \(label) | \(numbers.joined(separator: " | ")) |")
        }
        return (rows, relations)
    }

    @Test("Odd-frame matrix writes only when JNL_ODD_TABLES_REPORT is set")
    func oddFrameMatrix() throws {
        let baseline = (0..<30).map { index in
            frame(index: index, border: index % 3 != 0,
                  scene: Self.scenes[index % Self.scenes.count],
                  maximumScene: index % 4 == 0 ? Self.neutralWhite : Self.scenes[(index + 3) % Self.scenes.count],
                  light: Self.warmLight)
        }
        let testScene = ColorChecker.referenceLinear[20]
        let blank = frame(index: 0, border: true, scanGain: 0.8, scene: .init(red: 0, green: 0, blue: 0),
                          maximumScene: .init(red: 0, green: 0, blue: 0), darkScene: .init(red: 0, green: 0, blue: 0),
                          light: Self.warmLight, blank: true, label: "blank")
        let blank6 = (0..<6).map { _ in blank }
        let fogged = frame(index: 0, border: true, scanGain: 1, scene: testScene,
                           fog: 0.12, light: Self.warmLight, label: "fog")
        let leaked = frame(index: 0, border: true, scanGain: 1, scene: testScene,
                           fog: 0.24, light: Self.warmLight, label: "leak")
        let under = frame(index: 0, border: true, scanGain: 0.25, scene: testScene,
                          light: Self.warmLight, label: "under")
        let over = frame(index: 0, border: true, scanGain: 4, scene: testScene,
                         light: Self.warmLight, label: "over")
        let borderless = frame(index: 0, border: false, scanGain: 1, scene: testScene,
                               maximumScene: Self.neutralWhite, light: Self.warmLight, label: "crop")
        let clipped = frame(index: 0, border: true, scanGain: 1.4, scene: testScene,
                            light: Self.warmLight, clippedRed: true, label: "clip")
        let redScene = RGBValue(red: 0.95, green: 0.06, blue: 0.03)
        let red = frame(index: 0, border: true, scanGain: 1, scene: redScene,
                        maximumScene: RGBValue(red: 0.95, green: 0.06, blue: 0.03), light: Self.warmLight, label: "red")
        let nightScene = ColorChecker.referenceLinear[23]
        let night = frame(index: 0, border: true, scanGain: 1, scene: nightScene,
                          maximumScene: ColorChecker.referenceLinear[23], light: Self.warmLight, label: "night")
        let neutral = frame(index: 0, border: true, scanGain: 1, scene: testScene,
                            light: Self.warmLight, label: "ideal")
        let redIdeal = frame(index: 0, border: true, scanGain: 1, scene: redScene,
                             light: Self.warmLight, label: "red-ideal")
        let nightIdeal = frame(index: 0, border: true, scanGain: 1, scene: nightScene,
                               light: Self.warmLight, label: "night-ideal")
        let scenarios: [(String, [Frame], [Frame])] = [
            ("blank-1", [blank], [blank]), ("blank-6", blank6, Array(repeating: blank, count: 6)),
            ("fogged-leader", [fogged], [neutral]), ("light-leaked-leader", [leaked], [neutral]),
            ("under-2EV", [under], [neutral]), ("over-2EV", [over], [neutral]),
            ("borderless", [borderless], [neutral]), ("clipped-red-base", [clipped], [neutral]),
            ("red-fill", [red], [redIdeal]), ("night", [night], [nightIdeal])
        ]
        var rows = [
            "| case | GOOD mean ΔE00 | GOOD max ΔE00 | ODD mean ΔE00 | ODD max ΔE00 | auto mean | auto max | Dmin | white | cast | shared |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
        ]
        for (name, odd, ideal) in scenarios {
            let result = try probe(baseline, odd, ideal: ideal)
            rows.append("| \(name) | \(result.goodMean) | \(result.goodMax) | \(result.oddMean) | \(result.oddMax) | \(result.autoMean) | \(result.autoMax) | \(result.baseContributors) | \(result.whiteContributors) | \(result.castConfidence) | \(result.shared ? 1 : 0) |")
        }
        rows += [
            "",
            "| measured source | G/R | B/G or B/R |",
            "|---|---:|---:|",
            "| Roll 107 raw detector, partly picture area | 0.957–0.996 | B/G 0.348–0.392 |",
            "| Roll 107 Windows stored values | 0.44–0.45 | B/R 0.13–0.14 |"
        ]
        rows += try borderlessFactorSweep().rows
        if let path = ProcessInfo.processInfo.environment["JNL_ODD_TABLES_REPORT"] {
            try rows.joined(separator: "\n").appending("\n").write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        }
        #expect(rows.count > scenarios.count + 2)
    }

    @Test("Borderless chart error against the true linear colours at different scan exposures")
    func borderlessChartError() throws {
        let green = SimulatedFilm().unexposed.green
        // 10 crops in 30 scans. The second step has just one verified
        // border, so it cannot supply an absolute median on its own.
        let cases: [(name: String, gains: [Double], tags: Bool)] = [
            ("constant", Array(repeating: 0.6, count: 30), true),
            ("step", Array(repeating: 0.4, count: 24) + Array(repeating: 0.8, count: 6), true),
            ("variable", (0..<30).map { (0.15 + 0.33 * Double($0) / 29) / green }, true),
            ("untagged", (0..<30).map { (0.15 + 0.33 * Double($0) / 29) / green }, false)
        ]
        var rows = ["| scan | darkest patch | shared crops | mean ΔE00 | p95 ΔE00 |", "|---|---:|---:|---:|---:|"]
        let darkest = [23, 22, 21]
        for (name, gains, tags) in cases {
            for patch in darkest {
                let dark = ColorChecker.referenceLinear[patch]
                let truth = ColorChecker.referenceLinear.filter { $0.average >= dark.average }
                let frames = gains.enumerated().map { index, gain -> Frame in
                    let crop = index < 24 ? index % 5 == 1 : index != 29
                    var value = frame(index: index, border: !crop, scanGain: gain,
                                      maximumScene: Self.neutralWhite, darkScene: dark)
                    if tags {
                        let iso = name == "variable" && index.isMultiple(of: 2) ? 200.0 : 100.0
                        value.analysis.densityStatistics?.scanSession = DensityScanSession(
                            camera: "Camera", exposureTimeSeconds: gain / iso, apertureFNumber: 8, isoSpeed: iso)
                    }
                    return value
                }
                var errors: [Double] = [], shared = 0
                for crop in frames where !crop.border {
                    let reference = RollDensityReference.make(from: frames.map(\.analysis), flatFieldRevision: nil,
                                                              scanSession: crop.analysis.densityStatistics?.scanSession)
                    if DensityDevelopmentProfile(analysis: crop.analysis, rollReference: reference).filmBaseOrigin == .roll {
                        shared += 1
                    }
                    let actual = render(crop, samples: truth, roll: reference)
                    errors += zip(actual, truth).map {
                        ColorScience.deltaE2000(ColorScience.lab(fromLinearSRGB: $0), ColorScience.lab(fromLinearSRGB: $1))
                    }
                }
                let mean = errors.reduce(0, +) / Double(errors.count)
                let p95 = errors.sorted()[Int(ceil(0.95 * Double(errors.count))) - 1]
                let metrics = [mean, p95].map { String(format: "%.6f", $0) }.joined(separator: " | ")
                rows.append("| \(name) | \(patch) | \(shared)/10 | \(metrics) |")
                #expect(shared == (tags ? 10 : 0), "\(name), patch \(patch)")
            }
        }
        if let path = ProcessInfo.processInfo.environment["JNL_BASE_REPORT"] {
            try (rows.joined(separator: "\n") + "\n").write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        }
    }

    @Test("Known issue: a scanner exposure step loses one shared reference")
    func exposureStepKnownIssue() throws {
        let baseline = (0..<15).map { index in
            frame(index: index, border: index % 3 != 0, scene: Self.scenes[index % Self.scenes.count], light: Self.warmLight)
        }
        let odd = (15..<30).map { index in
            frame(index: index, border: index % 3 != 0, scanGain: 4,
                  scene: Self.scenes[index % Self.scenes.count], light: Self.warmLight, label: "scan-step")
        }
        let changed = references(baseline + odd)
        withKnownIssue("Frame-by-frame scan exposure changes currently reject the shared base") {
            #expect(changed.base != nil)
            #expect(changed.shared != nil)
        }
    }

    @Test("Real Windows base values compare by exposure factor and channel ratio")
    func realExposureEvidence() throws {
        let roll107 = [0.36, 0.32, 0.35, 0.39, 0.32, 0.33, 0.34, 0.35, 0.43, 0.31, 0.30, 0.31, 0.19, 0.19, 0.20, 0.32, 0.30, 0.30, 0.29, 0.29, 0.30, 0.32, 0.25, 0.27, 0.30, 0.34, 0.38, 0.26, 0.35, 0.34, 0.33, 0.28, 0.34, 0.25, 0.30]
        withKnownIssue("The real rolls span more than the 8% absolute-base rule") {
            #expect(RollDensityReference.make(
                from: (0..<roll107.count).map { index in
                    frame(index: index, border: true, scanGain: roll107[index] / SimulatedFilm().unexposed.green).analysis
                }, flatFieldRevision: nil
            ) != nil)
        }
    }

    @Test("Borderless factor error is measured against today's fallback")
    func borderlessFactorError() throws {
        #expect((try borderlessFactorSweep()).relations.allSatisfy { $0 })
    }

    @Test("5207 and 5219 proxies keep their measured base")
    func motionPictureStocks() throws {
        let stocks: [(String, SimulatedFilm)] = [
            ("5207", SimulatedFilm(gamma: [0.62, 0.67, 0.72], speedOffset: [0.05, 0.08, 0.02], toeWidth: 0.20, shoulder: 2.45, base: [0.84, 0.54, 0.34])),
            ("5219", SimulatedFilm(gamma: [0.48, 0.54, 0.60], speedOffset: [0.12, 0.18, 0.25], toeWidth: 0.28, shoulder: 2.05, base: [0.86, 0.58, 0.38], fog: [0.02, 0.03, 0.05]))
        ]
        for (_, stock) in stocks {
            let roll = (0..<30).map { frame(index: $0, border: $0 < 24, stock: stock, scene: Self.scenes[$0 % Self.scenes.count]) }
            let reference = RollDensityReference.make(from: roll.map(\.analysis), flatFieldRevision: nil)
            #expect(reference?.contributingFrameCount == 24)
        }
    }
}

private extension RGBValue {
    func scaled(by factor: Double) -> RGBValue {
        RGBValue(red: red * factor, green: green * factor, blue: blue * factor)
    }
}
