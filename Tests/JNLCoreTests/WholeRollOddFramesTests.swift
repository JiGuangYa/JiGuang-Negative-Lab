import Foundation
import Testing
@testable import JNLCore

/// Deterministic whole-roll probes for frames that are hard to scan. These are
/// intentionally data-only tests. They exercise the same simulator and anchor
/// implementations used by the colour-accuracy suite, without touching a library.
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

    private struct Frame {
        var film: SimulatedFilm
        var analysis: FilmAnalysis
        var border: Bool
        var monochrome = false
        var scene: RGBValue
        var label: String
    }

    private struct Probe {
        var mean: Double
        var max: Double
        var oddMean: Double
        var oddMax: Double
        var detail: String
    }

    private func analysis(film: SimulatedFilm, border: Bool, maximumScene: RGBValue,
                          baseOverride: RGBValue? = nil, session: DensityScanSession? = nil) -> FilmAnalysis {
        let base = baseOverride ?? film.unexposed
        let highlight = film.scan(maximumScene)
        let statistics = DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: highlight,
            apertureSampleCount: 1000,
            filmBaseSampleCount: border ? 100 : 0,
            filmBaseSource: border ? .filmBorder : .frameHighlight,
            apertureHighlightLinear: border ? nil : highlight,
            shadowLinear: film.scan(ColorChecker.referenceLinear[23]),
            middleLinear: film.scan(ColorChecker.referenceLinear[20]),
            scanSession: session
        )
        return FilmAnalysis(
            aperture: NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            low: RGBValue(red: 0.1, green: 0.1, blue: 0.1),
            high: RGBValue(red: 0.9, green: 0.9, blue: 0.9),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 1000,
            filmBaseSampleCount: border ? 100 : 0,
            densityStatistics: statistics
        )
    }

    private func frame(index: Int, border: Bool = true, exposure: Double = 0,
                      stock: SimulatedFilm = SimulatedFilm(), baseScale: Double = 1, scene: RGBValue? = nil, maximumScene: RGBValue? = nil,
                      fog: Double = 0, clippedRed: Bool = false, light: (red: Double, green: Double, blue: Double) = (1, 1, 1),
                      session: DensityScanSession? = nil, label: String = "good") -> Frame {
        var film = stock
        film.exposureStops = exposure
        film.light = light
        let chosen = scene ?? Self.scenes[index % Self.scenes.count]
        let maxScene = maximumScene ?? Self.scenes[0]
        var base = (border ? film.unexposed : film.scan(maxScene)).scaled(by: baseScale)
        if fog != 0 { base = RGBValue(red: base.red * pow(10, -fog), green: base.green * pow(10, -fog), blue: base.blue * pow(10, -fog)) }
        if clippedRed { base.red = min(1, base.red * 1.5) }
        return Frame(film: film, analysis: analysis(film: film, border: border, maximumScene: maxScene, baseOverride: base, session: session), border: border, scene: chosen, label: label)
    }

    private func render(_ frame: Frame, samples: [RGBValue] = Self.scenes, roll: RollDensityReference? = nil, calibration: DensityCalibration? = nil,
                        white: RollWhiteReference? = nil, cast: RollCast? = nil) -> [RGBValue] {
        var profile = DensityDevelopmentProfile(analysis: frame.analysis, calibration: calibration, rollReference: roll)
        if let white, let max = white.maximumDensity(for: profile) {
            var adjusted = frame.analysis
            adjusted.densityStatistics?.maximumDensityLinear = max
            profile = DensityDevelopmentProfile(analysis: adjusted, calibration: calibration, rollReference: roll)
        }
        var balance: NeutralWhiteBalance?
        if let cast, let lean = RollCast.Lean(frame.analysis.densityStatistics!, profile) {
            balance = cast.whiteBalance(for: lean, headroom: 1, grade: Self.grade, flatFieldRevision: nil)
        }
        return samples.map { scene in
            let density = profile.normalizedDensity(forLinearRGB: frame.film.scan(scene))
            var output = RGBValue(red: DensityDevelopmentProfile.paperCurve(density.red, grade: Self.grade),
                                  green: DensityDevelopmentProfile.paperCurve(density.green, grade: Self.grade),
                                  blue: DensityDevelopmentProfile.paperCurve(density.blue, grade: Self.grade))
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

    private func rollReference(_ frames: [Frame]) -> RollDensityReference? {
        RollDensityReference.make(from: frames.map(\.analysis), flatFieldRevision: nil)
    }

    private func probe(_ baseline: [Frame], _ odd: [Frame], ideal: [Frame]? = nil,
                       useWhite: Bool = false, useCast: Bool = false) throws -> Probe {
        let all = baseline + odd
        let baseRoll = rollReference(baseline)
        let oddRoll = rollReference(all)
        let baseWhite = RollWhiteReference(baseline.map { DensityDevelopmentProfile(analysis: $0.analysis) })
        let oddWhite = RollWhiteReference(all.map { DensityDevelopmentProfile(analysis: $0.analysis) })
        let baseCast = RollCast(baseline.compactMap { frame in
            let profile = DensityDevelopmentProfile(analysis: frame.analysis)
            return frame.analysis.densityStatistics.flatMap { RollCast.Lean($0, profile) }
        })
        let oddCast = RollCast(all.compactMap { frame in
            let profile = DensityDevelopmentProfile(analysis: frame.analysis)
            return frame.analysis.densityStatistics.flatMap { RollCast.Lean($0, profile) }
        })
        let baseShared = SharedDensityRange(baseline.enumerated().map { index, frame in
            RollScan(id: UUID(), number: index + 1, statistics: frame.analysis.densityStatistics)
        }, flatFieldRevision: nil)
        let oddShared = SharedDensityRange(all.enumerated().map { index, frame in
            RollScan(id: UUID(), number: index + 1, statistics: frame.analysis.densityStatistics)
        }, flatFieldRevision: nil)
        let old = baseline.map { render($0, roll: baseRoll, white: useWhite ? baseWhite : nil, cast: useCast ? baseCast : nil) }
        let next = baseline.map { render($0, roll: oddRoll, white: useWhite ? oddWhite : nil, cast: useCast ? oddCast : nil) }
        let values = zip(old, next).map(delta)
        let mean = values.map(\.0).reduce(0, +) / Double(values.count)
        let maximum = values.map(\.1).max() ?? 0
        let oddValues = zip(odd, ideal ?? odd).map { frame, expectedFrame -> (Double, Double) in
            // Compare an odd frame with the same scene if it had reliable
            // anchors from the baseline roll.
            let expected = render(expectedFrame, samples: [expectedFrame.scene], roll: baseRoll, white: useWhite ? baseWhite : nil, cast: useCast ? baseCast : nil)
            let actual = render(frame, samples: [frame.scene], roll: oddRoll, white: useWhite ? oddWhite : nil, cast: useCast ? oddCast : nil)
            return delta(expected, actual)
        }
        let oddMean = oddValues.map(\.0).reduce(0, +) / Double(max(1, oddValues.count))
        let oddMax = oddValues.map(\.1).max() ?? 0
        let detail = "baseRoll=\(baseRoll?.contributingFrameCount ?? 0) oddRoll=\(oddRoll?.contributingFrameCount ?? 0) baseWhite=\(baseWhite?.contributingFrames ?? 0) oddWhite=\(oddWhite?.contributingFrames ?? 0) cast=\(oddCast?.confidence ?? 0) shared=\(baseShared != nil ? 1 : 0)->\(oddShared != nil ? 1 : 0)"
        return Probe(mean: mean, max: maximum, oddMean: oddMean, oddMax: oddMax, detail: detail)
    }

    @Test("Roll odd-frame matrix prints reproducible movement numbers")
    func oddFrameMatrix() throws {
        let baseline = (0..<24).map { frame(index: $0, border: $0 < 18, scene: Self.scenes[$0 % Self.scenes.count]) }
        let scenes = Self.scenes
        let testScene = ColorChecker.referenceLinear[20]
        let blankIdeal = frame(index: 0, border: true, scene: testScene, maximumScene: scenes[0])
        let scenarios: [(String, [Frame], [Frame])] = [
            ("blank-1", [frame(index: 0, border: true, scene: testScene, maximumScene: SimulatedFilm().unexposed, label: "blank")], [blankIdeal]),
            ("blank-6", (0..<6).map { frame(index: $0, border: true, scene: testScene, maximumScene: SimulatedFilm().unexposed, label: "blank") }, (0..<6).map { _ in blankIdeal }),
            ("fogged-leader", [frame(index: 0, border: true, baseScale: 0.55, label: "fog")], [frame(index: 0, border: true, scene: testScene, label: "ideal")]),
            ("light-leaked-leader", [frame(index: 0, border: true, baseScale: 1.4, scene: testScene, maximumScene: RGBValue(red: 0.95, green: 0.95, blue: 0.95), label: "leak")], [frame(index: 0, border: true, scene: testScene, label: "ideal")]),
            ("under-2EV", [frame(index: 0, border: true, exposure: -2, baseScale: 0.25, label: "under")], [frame(index: 0, border: true, scene: testScene, label: "ideal")]),
            ("over-2EV", [frame(index: 0, border: true, exposure: 2, baseScale: 4, label: "over")], [frame(index: 0, border: true, scene: testScene, label: "ideal")]),
            ("under-2EV-3", (0..<3).map { _ in frame(index: 0, border: true, exposure: -2, baseScale: 0.25, scene: testScene, label: "under") }, (0..<3).map { _ in frame(index: 0, border: true, scene: testScene, label: "ideal") }),
            ("over-2EV-3", (0..<3).map { _ in frame(index: 0, border: true, exposure: 2, baseScale: 4, scene: testScene, label: "over") }, (0..<3).map { _ in frame(index: 0, border: true, scene: testScene, label: "ideal") }),
            ("borderless", [frame(index: 0, border: false, scene: testScene, label: "crop")], [frame(index: 0, border: true, scene: testScene, label: "ideal")]),
            ("clipped-red-base", [frame(index: 0, border: true, scene: testScene, clippedRed: true, label: "clip")], [frame(index: 0, border: true, scene: testScene, label: "ideal")]),
            ("red-fill", [frame(index: 0, border: true, scene: RGBValue(red: 0.95, green: 0.06, blue: 0.03), maximumScene: RGBValue(red: 0.95, green: 0.06, blue: 0.03), label: "red")], [frame(index: 0, border: true, scene: RGBValue(red: 0.95, green: 0.06, blue: 0.03), label: "ideal")]),
            ("night", [frame(index: 0, border: true, exposure: -2.5, scene: ColorChecker.referenceLinear[23], maximumScene: ColorChecker.referenceLinear[23], label: "night")], [frame(index: 0, border: true, exposure: -2.5, scene: ColorChecker.referenceLinear[23], label: "ideal")]),
            ("black-white", [frame(index: 0, border: true, scene: testScene, label: "bw")], [frame(index: 0, border: true, scene: testScene, label: "ideal")]),
            ("slide", [frame(index: 0, border: true, scene: testScene, label: "slide")], [frame(index: 0, border: true, scene: testScene, label: "ideal")])
        ]
        print("scenario | good mean ΔE00 | good max ΔE00 | odd mean | odd max | detail")
        for (name, odd, ideal) in scenarios {
            let p = try probe(baseline, odd, ideal: ideal, useWhite: true, useCast: true)
            print("\(name) | \(p.mean) | \(p.max) | \(p.oddMean) | \(p.oddMax) | \(p.detail)")
        }
        #expect(true) // Known-issue probes print their measured values; they never gate the suite.
    }

    @Test("A camera exposure step quantifies borderless-frame fallout")
    func exposureStepFallout() throws {
        let canonical = (0..<30).map { frame(index: $0, border: $0 < 18, scene: Self.scenes[$0 % Self.scenes.count]) }
        let stepped = (0..<30).map { index in
            index < 15
                ? frame(index: index, border: index < 9, scene: Self.scenes[index % Self.scenes.count])
                : frame(index: index, border: index < 24, exposure: 2, baseScale: 4, scene: Self.scenes[index % Self.scenes.count])
        }
        let canonicalRoll = rollReference(canonical)
        let steppedRoll = rollReference(stepped)
        let values = zip(canonical, stepped).map { expected, actual in
            delta(render(expected, samples: [expected.scene], roll: canonicalRoll),
                  render(actual, samples: [actual.scene], roll: steppedRoll))
        }
        print("exposure-step-fallout | good mean=\(values.map(\.0).reduce(0, +) / Double(values.count)) max=\(values.map(\.1).max() ?? 0) | stepped roll base=\(steppedRoll?.contributingFrameCount ?? 0)")
        // Known issue probe: the two exposure populations are rejected as one
        // shared base, so borderless frames lose the cross-frame anchor.
        #expect(steppedRoll == nil)
    }

    @Test("Cast correction and short-roll thresholds are explicit")
    func castAndShortRollThresholds() throws {
        let tungsten = (0..<24).map {
            frame(index: $0, border: true, scene: Self.scenes[$0 % Self.scenes.count], maximumScene: Self.scenes[$0 % Self.scenes.count],
                  light: (1.22, 0.98, 0.62))
        }
        let odd = frame(index: 0, border: true, scene: ColorChecker.referenceLinear[20],
                        maximumScene: ColorChecker.referenceLinear[20], light: (1.22, 0.98, 0.62))
        let p = try probe(tungsten, [odd], ideal: [odd], useWhite: true, useCast: true)
        let leans = tungsten.compactMap { frame in
            let profile = DensityDevelopmentProfile(analysis: frame.analysis)
                return frame.analysis.densityStatistics.flatMap { RollCast.Lean($0, profile) }
        }
        let cast = RollCast(leans)
        print("tungsten-cast | leans=\(leans.count) confidence=\(cast?.confidence ?? 0) good mean=\(p.mean) max=\(p.max) odd mean=\(p.oddMean)")

        for count in 1...3 {
            let short = (0..<count).map { frame(index: $0, border: true, scene: Self.scenes[$0]) }
            let roll = rollReference(short)
            let white = RollWhiteReference(short.map { DensityDevelopmentProfile(analysis: $0.analysis) })
            let range = SharedDensityRange(short.enumerated().map { index, f in
                RollScan(id: UUID(), number: index + 1, statistics: f.analysis.densityStatistics)
            }, flatFieldRevision: nil)
            print("short-roll-\(count) | Dmin=\(roll?.contributingFrameCount ?? 0) white=\(white?.contributingFrames ?? 0) shared=\(range != nil)")
        }
    }

    @Test("5207 and 5219 stress stocks keep a measured roll base")
    func motionPictureStocks() throws {
        let stocks: [(String, SimulatedFilm)] = [
            ("5207", SimulatedFilm(gamma: [0.62, 0.67, 0.72], speedOffset: [0.05, 0.08, 0.02], toeWidth: 0.20, shoulder: 2.45, base: [0.84, 0.54, 0.34])),
            ("5219", SimulatedFilm(gamma: [0.48, 0.54, 0.60], speedOffset: [0.12, 0.18, 0.25], toeWidth: 0.28, shoulder: 2.05, base: [0.86, 0.58, 0.38], fog: [0.02, 0.03, 0.05]))
        ]
        for (name, stock) in stocks {
            let roll = (0..<30).map { frame(index: $0, border: $0 < 24, stock: stock, scene: Self.scenes[$0 % Self.scenes.count]) }
            let ref = rollReference(roll)
            let profile = DensityDevelopmentProfile(analysis: roll[29].analysis, rollReference: ref)
            print("stock-\(name) | contributors=\(ref?.contributingFrameCount ?? 0) valid=\(profile.isValid) range=\(profile.densityRange.mean)")
            #expect(ref?.contributingFrameCount == 24 && profile.isValid)
        }
    }

    @Test("Camera exposure step leaves no shared base when two halves disagree")
    func exposureStepKnownIssue() throws {
        let first = (0..<15).map { frame(index: $0, border: $0 < 12, baseScale: 1, label: "first") }
        let second = (0..<15).map { frame(index: $0, border: $0 < 12, exposure: 2, baseScale: 4, label: "second") }
        let all = first + second
        let reference = RollDensityReference.make(from: all.map { $0.analysis }, flatFieldRevision: nil)
        print("exposure-step | roll base contributors=\(reference?.contributingFrameCount ?? 0)")
        // Known issue reproduction: borderless frames in the second exposure
        // have no safe roll base once the two halves disagree.
        #expect(reference == nil)
    }
}

private extension RGBValue {
    func scaled(by factor: Double) -> RGBValue {
        RGBValue(red: red * factor, green: green * factor, blue: blue * factor)
    }
}
