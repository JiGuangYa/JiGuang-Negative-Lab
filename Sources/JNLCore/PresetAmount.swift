import Foundation

public extension FilmAdjustments {
    static let presetAmounts = 0.0...200.0

    func applyingPreset(_ preset: Self, amount: Double) -> Self {
        guard amount.isFinite, amount > 0 else { return self }
        var result = applyingPreset(preset)
        if amount == 100 { return result }
        let t = min(amount, Self.presetAmounts.upperBound) / 100
        func mix(_ a: Double, _ b: Double, _ range: ClosedRange<Double> = 0...1) -> Double {
            min(range.upperBound, max(range.lowerBound, a + t * (b - a)))
        }
        for (key, range) in SharedRecipe.ranges {
            result[keyPath: key] = mix(self[keyPath: key], preset[keyPath: key], range)
        }
        for key in [\Self.highlightRollOff, \Self.shadowRollOff] {
            let value = mix(self[keyPath: key] ?? 0, preset[keyPath: key] ?? 0)
            result[keyPath: key] = value == 0 ? nil : value
        }
        // Interpolate the position on each wheel, including across the hue seam.
        var wheels = ThreeWayColorGrading()
        for range in TonalRange.allCases {
            func vector(_ wheel: TonalColorAdjustment) -> SIMD2<Double> {
                let angle = wheel.hueDegrees * .pi / 180
                return SIMD2(cos(angle), sin(angle)) * wheel.amount
            }
            let a = vector(resolvedColorGrading[range])
            let v = a + t * (vector(preset.resolvedColorGrading[range]) - a)
            wheels[range] = TonalColorAdjustment(hueDegrees: atan2(v.y, v.x) * 180 / .pi,
                                                 amount: hypot(v.x, v.y)).clamped
        }
        result.colorGrading = wheels.isNeutral ? nil : wheels
        if var mono = preset.monochrome {
            let start = monochrome ?? MonochromeSettings()
            mono.filterStrength = mix(start.filterStrength, mono.filterStrength)
            mono.toningStrength = mix(start.toningStrength, mono.toningStrength)
            mono.paperWarmth = mix(start.paperWarmth, mono.paperWarmth, -1...1)
            let highlights = mix(start.highlightPaperGrade, mono.highlightPaperGrade, -1...5)
            mono.setPaperGrade(mix(start.shadowPaperGrade, mono.shadowPaperGrade, -1...5))
            if mono.isSplitGrade || start.isSplitGrade { mono.highlightGrade = PaperGrade.nearest(to: highlights) }
            result.monochrome = mono
        }
        if colorMixer != nil || preset.colorMixer != nil {
            result.colorMixer = zip(mixerBands, preset.mixerBands).map { a, b in
                MixerBand(hue: mix(a.hue, b.hue, -1...1), saturation: mix(a.saturation, b.saturation, -1...1),
                          luminance: mix(a.luminance, b.luminance, -1...1))
            }
            result.colorMixer = result.activeMixer
        }
        var curve = ToneCurve()
        for channel in CurveChannel.allCases {
            let a = toneCurve?[channel] ?? ToneCurve.line
            let b = preset.toneCurve?[channel] ?? ToneCurve.line
            if a == b { curve[channel] = a; continue }
            // Keep the knots of both curves, blending their offsets from the diagonal.
            let xs = ToneCurve.normalized(a + b).map(\.x)
            let before = ToneCurve.values(a, at: xs), after = ToneCurve.values(b, at: xs)
            curve[channel] = xs.indices.map { CurvePoint(xs[$0], mix(before[$0], after[$0])) }
        }
        result.toneCurve = curve.isNeutral ? nil : curve
        return result
    }
}
