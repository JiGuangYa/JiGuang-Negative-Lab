import Foundation
import JNLCore

/// DensityDevelopmentProfile selects anchors, roll provenance and chart
/// calibration. Its uncoupled case reduces to three scalar functions.
struct Developer: Sendable {
    let density: DensityDevelopmentProfile?
    let grade: Double
    let paperResponse: ColorPaperResponse
    let denseLimit: RGB
    let legacy: Bool
    let r, g, b: Curve
    let saturation: Float

    init(_ analysis: FilmAnalysis, _ a: FilmAdjustments, _ revision: UUID?, _ roll: RollDensityReference?) {
        let profile = DensityDevelopmentProfile(
            analysis: analysis, calibration: a.densityCalibration,
            sourceFlatFieldRevision: revision, rollReference: roll, decoder: .portable)
        let settings = NegativeDevelopmentSettings(
            gammaScale: a.gamma, conversionMethod: a.resolvedNegativeConversionMethod,
            paperResponse: a.paperResponse)
        let response = a.paperResponse ?? .neutral
        let useDensity = a.resolvedNegativeConversionMethod == .densityV1 && profile.isValid
        legacy = !useDensity
        denseLimit = useDensity ? RGB(profile.denseLinear) : .zero
        grade = a.gamma
        paperResponse = response
        saturation = Float(settings.saturation)
        density = useDensity && profile.crosstalkStrength != 0 ? profile : nil
        let base = RGB(profile.baseLinear)
        let range = RGB(profile.densityRange)
        let high = RGB(analysis.high)
        let low = RGB(analysis.low)
        let gamma = RGB(analysis.channelGamma)
        func curve(_ j: Int) -> Curve {
            if useDensity {
                let anchor = max(0.000001, base[j])
                let span = max(0.025, range[j])
                let grade = min(8, max(0.001, Float(a.gamma)))
                return Curve(4096, upper: sqrt(anchor)) { x in
                    let d = min(1, max(0, log10(anchor / max(0.000001, x * x)) / span))
                    if a.paperResponse == nil || response == .neutral {
                        let denominator = pow(10, grade) - 1
                        return (pow(10, d * grade) - 1) / denominator
                    }
                    return Float(response.applying(to: Double(d), baseGrade: Double(grade)))
                }
            }
            let span = max(0.001, high[j] - low[j])
            return Curve(4096, upper: 2) { x in
                let v = pow(min(1, max(0, (high[j] - RGBColor.encode(x * x)) / span)), gamma[j] * Float(a.gamma))
                return v * v * (3 - 2 * v)
            }
        }
        r = curve(0)
        g = curve(1)
        b = curve(2)
    }

    @inline(__always) func apply(_ raw: RGB) -> RGB {
        if let density {
            let d = density.normalizedDensity(forLinearRGB: raw.value)
            func paper(_ value: Double) -> Float {
                paperResponse == .neutral
                    ? Float(DensityDevelopmentProfile.paperCurve(value, grade: grade))
                    : Float(paperResponse.applying(to: value, baseGrade: grade))
            }
            return RGB(paper(d.red), paper(d.green), paper(d.blue))
        }
        func sample(_ x: Float, _ curve: Curve, _ dense: Float) -> Float {
            if !legacy && x <= dense { return 1 }
            let t = sqrt(max(0, x)) * curve.scale
            if t >= 4096 { return curve.samples[4096] }
            let i = Int(t)
            return curve.samples[i] + (curve.samples[i + 1] - curve.samples[i]) * (t - Float(i))
        }
        let c = RGB(sample(raw.x, r, denseLimit.x), sample(raw.y, g, denseLimit.y), sample(raw.z, b, denseLimit.z))
        if !legacy { return c }
        let y = c.luma
        return Curve.decode((y + (c - y) * saturation).bounded)
    }
}

struct Grade: Sendable {
    let dark, mid, light: RGB
    init?(_ grade: ThreeWayColorGrading) {
        if grade.isNeutral { return nil }
        func tint(_ control: TonalColorAdjustment) -> RGB {
            RGB(ThreeWayColorGrader.tintVector(for: control.clamped)) * Float(0.18 * control.clamped.amount)
        }
        dark = tint(grade.shadows)
        mid = tint(grade.midtones)
        light = tint(grade.highlights)
    }
    func apply(_ color: RGB) -> RGB {
        let encoded = Curve.encode(color.clamped(lowerBound: .zero, upperBound: RGB(repeating: .infinity)))
        let l = min(1, encoded.luma)
        let tint = dark * ((1 - l) * (1 - l)) + mid * (4 * l * (1 - l)) + light * (l * l)
        return Curve.decode((encoded + tint).bounded)
    }
}

struct Local: Sendable {
    let center, radii: SIMD2<Float>
    let linear: Bool
    let feather, ev, contrast, saturation: Float
    let shift: RGB
    let composite: RadialLocalAdjustment?
    let aspect: Double

    init(_ entry: RadialLocalAdjustment, aspect: Double = 1) {
        let safe = entry.clamped
        composite = safe.usesSingleEllipse ? nil : safe
        self.aspect = aspect
        let m = safe.mask
        let t = safe.tone
        center = SIMD2(Float(m.center.x), Float(m.center.y))
        radii = SIMD2(Float(m.radiusX), Float(m.radiusY))
        linear = t.resolvedExposureModel == .linearV1
        feather = Float(m.feather)
        ev = Float(t.exposure)
        contrast = Float(t.contrast)
        saturation = Float(t.saturation)
        let warmth = Float(t.temperature) * 0.12
        let tint = Float(t.tint) * 0.08
        shift = RGB(warmth + tint * 0.5, -tint, -warmth + tint * 0.5)
    }

    func apply(_ c: RGB, at point: SIMD2<Float>, protection: Float) -> RGB {
        let weight: Float
        if let composite {
            let p = NormalizedPoint(x: Double(point.x), y: Double(point.y))
            weight = Float(composite.weight(at: p, color: Curve.encode(c.bounded).value, aspect: aspect))
            if weight <= 0 { return c }
        } else {
            let delta = (point - center) / radii
            let d = (delta * delta).sum()
            if d >= 1 { return c }
            let t = feather <= 0.000001 ? 1 : min(1, (1 - sqrt(d)) / feather)
            weight = t * t * (3 - 2 * t)
        }
        var colorWeight = weight
        if protection > 0 {
            colorWeight *=
                1 - protection * Float(SkinToneProtection.confidence(for: Curve.encode(c.bounded).value))
        }
        let gain = exp2(ev * weight)
        var encoded =
            linear
            ? Curve.encode(c * gain)
            : Curve.encode(c.clamped(lowerBound: .zero, upperBound: RGB(repeating: .infinity))) * gain
        encoded = (encoded - 0.5) * (1 + contrast * weight) + 0.5 + shift * colorWeight
        let y = encoded.luma
        encoded = y + (encoded - y) * (1 + saturation * colorWeight)
        return Curve.decode(linear ? encoded : encoded.bounded)
    }
}

/// Black and white behind a lens filter, and the toning of its print. The
/// steps are those of MonochromePrint and the two GPU kernels.
struct Monochrome: Sendable {
    let weights: RGB
    let toned: Bool
    let tint, paper: RGB
    let density: Float
    let balance: SIMD2<Float>
    init(_ settings: MonochromeSettings) {
        weights = RGB(settings.weights)
        let print = settings.print
        toned = print != nil
        tint = print.map { RGB($0.tint) } ?? .zero
        paper = print.map { RGB($0.paper) } ?? .one
        density = Float(print?.density ?? 0)
        balance = SIMD2(Float(print?.balance.x ?? 0), Float(print?.balance.y ?? 0))
    }

    @inline(__always) func filter(_ c: RGB) -> RGB { RGB(repeating: max(0, (c * weights).sum())) }

    func tone(_ color: RGB) -> RGB {
        var c = Curve.encode(color.clamped(lowerBound: .zero, upperBound: RGB(repeating: .infinity)))
        let y = min(1, max(0, c.luma))
        c *= 1 - density * (1 - y) * (1 - y)
        c += tint * (y * (1 - y) * (balance.x + balance.y * y))
        return Curve.decode((c * paper).clamped(lowerBound: .zero, upperBound: RGB(repeating: .infinity)))
    }
}

/// Source-space operations. All mask tests use bottom-left pixel centres.
/// The legacy developer inserts its matte before the global tone controls.
struct Processing: Sendable {
    let development: Developer?
    let wb: RGB?
    let tone: GlobalTone
    let masks: [Local]
    let mixer: ColorMixer?
    let grade: Grade?
    let monochrome: Monochrome?
    let curve: ToneTable?
    let look: ColorCube?
    let protection: Float
    let chromaNoise: Float
    let apertureMin, apertureMax: SIMD2<Float>
    let border, paper, clearFilm: RGB
    let rollEdgeSource: FilmEdgeSourceSnapshot?
    let rollEdgeAperture: NormalizedRect
    let edge, finalMatte: Bool
    let window: CropWindow?
    let width, height: Float

    private let lastX, lastY: Int

    init(_ request: RenderRequest, upright: UprightScan, analysis: FilmAnalysis?, aperture: NormalizedRect) {
        let a = upright.canvas == nil ? request.adjustments : request.adjustments.afterLevelling
        let revision = upright.repairs.scan.field?.revision
        width = Float(upright.width)
        height = Float(upright.height)
        lastX = upright.width - 1
        lastY = upright.height - 1
        // A slide has no film around the picture that has to be left alone.
        let developed = analysis != nil || request.isSlide
        if request.isSlide {
            apertureMin = SIMD2(repeating: -.infinity)
            apertureMax = SIMD2(repeating: .infinity)
        } else {
            apertureMin = SIMD2(Float(aperture.x), Float(aperture.y))
            apertureMax = apertureMin + SIMD2(Float(aperture.width), Float(aperture.height))
        }
        development = analysis.map { Developer($0, a, revision, request.rollReference) }
        if let balance = a.neutralWhiteBalance, developed, balance.sourceFlatFieldRevision == revision {
            wb = RGB(balance.effectiveGains)
        } else {
            wb = nil
        }
        tone = GlobalTone(a)
        let maskAspect = Double(width) / Double(height)
        masks =
            !developed
            ? [] : a.localAdjustments(on: upright.canvas).filter { $0.isEnabled && !$0.tone.isNeutral }.map { Local($0, aspect: maskAspect) }
        protection = !developed ? 0 : Float(a.resolvedSkinProtection)
        chromaNoise = Float(a.chromaNoiseReduction ?? 0)
        mixer = a.activeMixer.map(ColorMixer.init)
        grade = Grade(a.resolvedColorGrading)
        monochrome = a.activeMonochrome.map(Monochrome.init)
        curve = a.toneCurveTable.map(ToneTable.init)
        look = request.colorLook.map(ColorCube.init)
        let color = NegativeBorderTone(rawValue: a.borderTone.rawValue)!
        border = RGB(color.linearBorderColor)
        paper = RGB(color.linearPaperColor)
        rollEdgeSource = request.adjustments.resolvedFilmEdgeChoice == .roll
            ? request.filmEdgeSource : nil
        rollEdgeAperture = aperture
        if let analysis {
            let base = analysis.densityStatistics.flatMap { statistics in
                statistics.hasOwnFilmBorder ? statistics.filmBaseLinear : nil
            } ?? RGBValue(
                red: Double(RGBColor.decode(Float(analysis.filmBase.red))),
                green: Double(RGBColor.decode(Float(analysis.filmBase.green))),
                blue: Double(RGBColor.decode(Float(analysis.filmBase.blue)))
            )
            clearFilm = RGB(base)
        } else {
            clearFilm = .zero
        }
        edge = a.preserveSprockets && analysis != nil
        finalMatte = edge && a.resolvedNegativeConversionMethod == .densityV1
        window = edge ? CropWindow(upright.extent, a, aperture) : nil
    }

    /// Returns the stable two-tone edge from the roll snapshot.  The source
    /// is sampled in its own frame coordinates, then mapped through the
    /// target aperture.  A missing snapshot deliberately returns nil so the
    /// caller keeps the existing own-edge behaviour and can show a warning.
    func rollEdge(_ x: Float, _ y: Float) -> RGB? {
        guard let source = rollEdgeSource, let matte = source.matte,
              source.corners.count == 4 else { return nil }
        let uv = NormalizedPoint(
            x: (Double(x) + 0.5) / Double(width),
            y: (Double(y) + 0.5) / Double(height)
        )
        guard uv.x < rollEdgeAperture.x || uv.y < rollEdgeAperture.y
                || uv.x > rollEdgeAperture.maxX || uv.y > rollEdgeAperture.maxY else { return nil }
        let u = (uv.x - rollEdgeAperture.x) / max(1e-9, rollEdgeAperture.width)
        let v = (uv.y - rollEdgeAperture.y) / max(1e-9, rollEdgeAperture.height)
        let c = source.corners
        let sourcePoint = NormalizedPoint(
            x: c[0].x * ((1 - u) * (1 - v)) + c[1].x * (u * (1 - v))
                + c[2].x * (u * v) + c[3].x * ((1 - u) * v),
            y: c[0].y * ((1 - u) * (1 - v)) + c[1].y * (u * (1 - v))
                + c[2].y * (u * v) + c[3].y * ((1 - u) * v)
        )
        let coverage = matte.coverage(at: sourcePoint, feather: 1.5)
        return border + (paper - border) * Float(coverage)
    }

    /// The nearest pixel of the picture.
    @inline(__always) func within(_ x: Int, _ y: Int) -> (Int, Int) {
        (min(lastX, max(0, x)), min(lastY, max(0, y)))
    }

    func matte(_ raw: RGB) -> RGB {
        FilmHole.isIlluminated(raw.value, above: clearFilm.value) ? paper : border
    }

    @inline(__always) func apply(_ raw: RGB, _ x: Float, _ y: Float) -> RGB {
        if let window, window.masks(x, y) { return border }
        return picture(raw, x, y)
    }

    /// The stage before local masks, channel mixing and monochrome. Chroma
    /// suppression is inserted here to match the macOS pipeline.
    @inline(__always) func preChroma(_ raw: RGB, _ x: Float, _ y: Float) -> RGB {
        let uv = SIMD2((x + 0.5) / width, (y + 0.5) / height)
        let inside =
            uv.x >= apertureMin.x && uv.y >= apertureMin.y && uv.x <= apertureMax.x && uv.y <= apertureMax.y
        var c = !inside && edge && development?.legacy == true ? matte(raw) : development?.apply(raw) ?? raw
        if inside, let wb { c = Curve.decode((Curve.encode(c) * wb).bounded) }
        return tone.apply(c)
    }

    @inline(__always) func postChroma(_ input: RGB, _ x: Float, _ y: Float) -> RGB {
        let uv = SIMD2((x + 0.5) / width, (y + 0.5) / height)
        let inside =
            uv.x >= apertureMin.x && uv.y >= apertureMin.y && uv.x <= apertureMax.x && uv.y <= apertureMax.y
        var c = input
        if inside { for mask in masks { c = mask.apply(c, at: uv, protection: protection) } }
        if let mixer, inside || !edge { c = mixer.apply(c) }
        if let monochrome, inside || !edge { c = monochrome.filter(c) }
        return c
    }

    @inline(__always) func picture(_ raw: RGB, _ x: Float, _ y: Float) -> RGB {
        let uv = SIMD2((x + 0.5) / width, (y + 0.5) / height)
        let inside =
            uv.x >= apertureMin.x && uv.y >= apertureMin.y && uv.x <= apertureMax.x && uv.y <= apertureMax.y
        if !inside && finalMatte { return matte(raw) }
        return creative(base(raw, x, y), inside)
    }

    func base(_ raw: RGB, _ x: Float, _ y: Float) -> RGB {
        let uv = SIMD2((Float(x) + 0.5) / width, (Float(y) + 0.5) / height)
        let inside =
            uv.x >= apertureMin.x && uv.y >= apertureMin.y && uv.x <= apertureMax.x && uv.y <= apertureMax.y
        var c = !inside && edge && development?.legacy == true ? matte(raw) : development?.apply(raw) ?? raw
        if inside, let wb { c = Curve.decode((Curve.encode(c) * wb).bounded) }
        c = tone.apply(c)
        if inside { for mask in masks { c = mask.apply(c, at: uv, protection: protection) } }
        if let mixer, inside || !edge { c = mixer.apply(c) }
        if let monochrome, inside || !edge { c = monochrome.filter(c) }
        return c
    }

    func creative(_ input: RGB, _ inside: Bool, graded: RGB? = nil) -> RGB {
        var c = input
        if (inside || !edge) && (grade != nil || look != nil) {
            let original = c
            if let graded { c = graded } else if let grade { c = grade.apply(c) }
            if let look { c = Curve.decode(look.sample(Curve.encode(c))) }
            if inside && protection > 0 {
                let skin = SkinToneProtection.confidence(for: Curve.encode(original.bounded).value)
                c += (original - c) * (protection * Float(skin))
            }
        }
        if let curve, inside || !edge { c = curve.apply(c) }
        if let monochrome, monochrome.toned, inside || !edge { c = monochrome.tone(c) }
        return c
    }
}

/// The tone curves as a table of display values. Same steps as
/// `jnlToneCurve` in the macOS renderer.
struct ToneTable: Sendable {
    let values: [RGB]
    let steps: Float
    let below, above: RGB

    init(_ table: [RGBValue]) {
        values = table.map { RGB($0) }
        steps = Float(table.count - 1)
        let outside = ToneCurve.keepsLight(outside: table)
        below = RGB(outside.below)
        above = RGB(outside.above)
    }

    func apply(_ input: RGB) -> RGB {
        let bounded = input.bounded
        let position = Curve.encode(bounded) * steps
        func channel(_ c: Int) -> Float {
            let i = min(values.count - 2, max(0, Int(position[c])))
            let low = values[i][c]
            return low + (values[i + 1][c] - low) * (position[c] - Float(i))
        }
        let rest = input - bounded
        let kept = pointwiseMin(rest, .zero) * below + pointwiseMax(rest, .zero) * above
        return Curve.decode(RGB(channel(0), channel(1), channel(2))) + kept
    }
}

/// A bounded CIColorCube uses an 8-bit normalized grid, with 8 fractional
/// bits per texture coordinate. Keep extended grids at Float precision.
struct ColorCube: Sendable {
    let size: Int
    let cells: [RGB]
    let offset, scale: RGB
    init(_ cube: CubeLUT) {
        size = cube.size
        offset = RGB(cube.domainMin)
        scale = Float(size - 1) / (RGB(cube.domainMax) - offset)
        let bounded = cube.values.allSatisfy { $0 == $0.clamped }
        cells = cube.values.map { bounded ? (RGB($0) * 255).rounded(.toNearestOrEven) / 255 : RGB($0) }
    }

    func sample(_ color: RGB) -> RGB {
        let position: RGB = (color - offset) * scale
        let bounded = position.clamped(lowerBound: .zero, upperBound: RGB(repeating: Float(size - 1)))
        let p: RGB = (bounded * 256).rounded(.toNearestOrEven) / 256
        let x = min(size - 2, Int(p.x))
        let y = min(size - 2, Int(p.y))
        let z = min(size - 2, Int(p.z))
        let d = p - RGB(Float(x), Float(y), Float(z))
        let index = x + size * (y + size * z)
        func row(_ i: Int) -> RGB { cells[i] + (cells[i + 1] - cells[i]) * d.x }
        func plane(_ i: Int) -> RGB { row(i) * (1 - d.y) + row(i + size) * d.y }
        return plane(index) * (1 - d.z) + plane(index + size * size) * d.z
    }
}
