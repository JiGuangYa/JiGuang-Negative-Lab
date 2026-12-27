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
        var label: String

        func scan(_ scene: RGBValue) -> RGBValue {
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
                          maximumScene: RGBValue, middleScene: RGBValue,
                          baseOverride: RGBValue? = nil, clippedRed: Bool = false) -> FilmAnalysis {
        let scan: (RGBValue) -> RGBValue = { value in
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
            apertureHighlightLinear: border ? nil : highlight,
            shadowLinear: scan(ColorChecker.referenceLinear[23]),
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
        fog: Double = 0,
        light: (red: Double, green: Double, blue: Double) = (1, 1, 1),
        clippedRed: Bool = false, label: String = "good"
    ) -> Frame {
        var film = stock
        film.exposureStops = 0
        film.light = light
        film.fog = .init(repeating: fog)
        let chosen = scene ?? Self.scenes[index % Self.scenes.count]
        let maxScene = maximumScene ?? (index % 3 == 0 ? Self.neutralWhite : chosen)
        var base = border ? film.unexposed.scaled(by: scanGain) : film.scan(maxScene).scaled(by: scanGain)
        if clippedRed { base.red = min(1, base.red) }
        return Frame(
            film: film,
            analysis: analysis(film: film, scanGain: scanGain, border: border, maximumScene: maxScene,
                              middleScene: chosen, baseOverride: base, clippedRed: clippedRed),
            scanGain: scanGain,
            border: border,
            scene: chosen,
            clippedRed: clippedRed,
            label: label
        )
    }

    private func render(_ frame: Frame, samples: [RGBValue] = Self.scenes,
                        roll: RollDensityReference? = nil, white: RollWhiteReference? = nil,
                        cast: RollCast? = nil, headroom: Double? = nil) -> [RGBValue] {
        var calibration = DensityCalibration()
        if let headroom { calibration.setHeadroom(headroom, isAutomatic: true) }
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

    private func realExposureRows(_ values: [Double], name: String) -> String {
        let film = SimulatedFilm()
        let nominal = film.unexposed.green
        let frames = values.enumerated().map { index, green in
            frame(index: index, border: index % 3 != 0, scanGain: green / nominal,
                  scene: Self.scenes[index % Self.scenes.count], label: name)
        }
        let ref = references(frames)
        let bases = frames.filter(\.border).compactMap { $0.analysis.densityStatistics?.filmBaseLinear }
        let normalized = bases.map { $0.scaled(by: 1 / $0.green) }
        let medians = [normalized.map(\.red), normalized.map(\.green), normalized.map(\.blue)].map { values in
            values.sorted()[values.count / 2]
        }
        let median = RGBValue(red: medians[0], green: medians[1], blue: medians[2])
        let ratioError = bases.map { base in
            max(abs(base.red / base.green - median.red), abs(base.blue / base.green - median.blue))
        }.max() ?? 0
        let borderless = frames.filter { !$0.border }
        let baseApplied = borderless.count { ref.base?.applies(to: $0.analysis.densityStatistics!, flatFieldRevision: nil) == true }
        return "| \(name) | \(values.count) | \(values.min()!) | \(values.max()!) | \(ref.base?.contributingFrameCount ?? 0) | \(ref.shared == nil ? 0 : 1) | \(ratioError) | \(baseApplied)/\(borderless.count) |"
    }

    @Test("Odd-frame matrix writes only when JNL_ODD_REPORT is set")
    func oddFrameMatrix() throws {
        let baseline = (0..<30).map { index in
            frame(index: index, border: index % 3 != 0,
                  scene: Self.scenes[index % Self.scenes.count],
                  maximumScene: index % 4 == 0 ? Self.neutralWhite : Self.scenes[(index + 3) % Self.scenes.count],
                  light: Self.warmLight)
        }
        let testScene = ColorChecker.referenceLinear[20]
        let blank = frame(index: 0, border: true, scanGain: 0.8, scene: testScene,
                          maximumScene: SimulatedFilm().unexposed, light: Self.warmLight, label: "blank")
        let blank6 = (0..<6).map { _ in blank }
        let fogged = frame(index: 0, border: true, scanGain: 1, scene: testScene,
                           fog: 0.12, light: Self.warmLight, label: "fog")
        let leaked = frame(index: 0, border: true, scanGain: 1, scene: testScene,
                           fog: -0.12, light: Self.warmLight, label: "leak")
        let under = frame(index: 0, border: true, scanGain: 0.25, scene: testScene,
                          light: Self.warmLight, label: "under")
        let over = frame(index: 0, border: true, scanGain: 4, scene: testScene,
                         light: Self.warmLight, label: "over")
        let borderless = frame(index: 0, border: false, scanGain: 1, scene: testScene,
                               maximumScene: Self.neutralWhite, light: Self.warmLight, label: "crop")
        let clipped = frame(index: 0, border: true, scanGain: 1.4, scene: testScene,
                            light: Self.warmLight, clippedRed: true, label: "clip")
        let red = frame(index: 0, border: true, scanGain: 1, scene: RGBValue(red: 0.95, green: 0.06, blue: 0.03),
                        maximumScene: RGBValue(red: 0.95, green: 0.06, blue: 0.03), light: Self.warmLight, label: "red")
        let night = frame(index: 0, border: true, scanGain: 1, scene: ColorChecker.referenceLinear[23],
                          maximumScene: ColorChecker.referenceLinear[23], light: Self.warmLight, label: "night")
        let neutral = frame(index: 0, border: true, scanGain: 1, scene: testScene,
                            light: Self.warmLight, label: "ideal")
        let scenarios: [(String, [Frame], [Frame])] = [
            ("blank-1", [blank], [neutral]), ("blank-6", blank6, Array(repeating: neutral, count: 6)),
            ("fogged-leader", [fogged], [neutral]), ("light-leaked-leader", [leaked], [neutral]),
            ("under-2EV", [under], [neutral]), ("over-2EV", [over], [neutral]),
            ("borderless", [borderless], [neutral]), ("clipped-red-base", [clipped], [neutral]),
            ("red-fill", [red], [neutral]), ("night", [night], [neutral])
        ]
        var rows = [
            "| case | GOOD mean ΔE00 | GOOD max ΔE00 | ODD mean ΔE00 | ODD max ΔE00 | auto mean | auto max | Dmin | white | cast | shared |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
        ]
        for (name, odd, ideal) in scenarios {
            let result = try probe(baseline, odd, ideal: ideal)
            rows.append("| \(name) | \(result.goodMean) | \(result.goodMax) | \(result.oddMean) | \(result.oddMax) | \(result.autoMean) | \(result.autoMax) | \(result.baseContributors) | \(result.whiteContributors) | \(result.castConfidence) | \(result.shared ? 1 : 0) |")
        }
        if let path = ProcessInfo.processInfo.environment["JNL_ODD_REPORT"] {
            let url = URL(fileURLWithPath: path)
            let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let separator = previous.isEmpty ? "" : "\n"
            try (previous + separator + rows.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        #expect(rows.count == scenarios.count + 2)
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
        let roll100 = [0.47, 0.47, 0.48, 0.39, 0.38, 0.38, 0.26, 0.17, 0.19, 0.19, 0.20, 0.20, 0.15, 0.20, 0.19]
        let roll107 = [0.36, 0.32, 0.35, 0.39, 0.32, 0.33, 0.34, 0.35, 0.43, 0.31, 0.30, 0.31, 0.19, 0.19, 0.20, 0.32, 0.30, 0.30, 0.29, 0.29, 0.30, 0.32, 0.25, 0.27, 0.30, 0.34, 0.38, 0.26, 0.35, 0.34, 0.33, 0.28, 0.34, 0.25, 0.30]
        let rows = [
            "| roll | frames | green min | green max | Dmin contributors | shared range | max ratio error | borderless using Dmin |",
            "|---|---:|---:|---:|---:|---:|---:|---:|",
            realExposureRows(roll100, name: "100"), realExposureRows(roll107, name: "107")
        ]
        if let path = ProcessInfo.processInfo.environment["JNL_ODD_REPORT"] {
            let url = URL(fileURLWithPath: path)
            let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try (previous + "\n" + rows.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        withKnownIssue("The real rolls span more than the 8% absolute-base rule") {
            #expect(RollDensityReference.make(
                from: (0..<roll107.count).map { index in
                    frame(index: index, border: true, scanGain: roll107[index] / SimulatedFilm().unexposed.green).analysis
                }, flatFieldRevision: nil
            ) != nil)
        }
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
