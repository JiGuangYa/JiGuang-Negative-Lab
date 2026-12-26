import Foundation

/// A point in source-image space. Like `NormalizedRect`, the origin is at the
/// bottom-left so the same values can be passed to Core Image and Windows.
public struct NormalizedPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let center = NormalizedPoint(x: 0.5, y: 0.5)

    public func clamped() -> NormalizedPoint {
        NormalizedPoint(x: clampUnit(x), y: clampUnit(y))
    }

    public func verticallyFlipped() -> NormalizedPoint {
        let point = clamped()
        return NormalizedPoint(x: point.x, y: 1 - point.y)
    }

    public func oriented(quarterTurns: Int, horizontallyFlipped: Bool) -> NormalizedPoint {
        let point = clamped()
        let turns = ((quarterTurns % 4) + 4) % 4
        var rotated: NormalizedPoint
        switch turns {
        case 1:
            rotated = NormalizedPoint(x: 1 - point.y, y: point.x)
        case 2:
            rotated = NormalizedPoint(x: 1 - point.x, y: 1 - point.y)
        case 3:
            rotated = NormalizedPoint(x: point.y, y: 1 - point.x)
        default:
            rotated = point
        }
        if horizontallyFlipped { rotated.x = 1 - rotated.x }
        return rotated.clamped()
    }

    public func unoriented(quarterTurns: Int, horizontallyFlipped: Bool) -> NormalizedPoint {
        var point = clamped()
        if horizontallyFlipped { point.x = 1 - point.x }
        return point.oriented(quarterTurns: -quarterTurns, horizontallyFlipped: false)
    }

    /// `unoriented` without clamping, for points slightly outside the frame.
    func unclampedUnoriented(quarterTurns: Int, horizontallyFlipped: Bool) -> NormalizedPoint {
        var point = self
        if horizontallyFlipped { point.x = 1 - point.x }
        switch ((-quarterTurns % 4) + 4) % 4 {
        case 1: return NormalizedPoint(x: 1 - point.y, y: point.x)
        case 2: return NormalizedPoint(x: 1 - point.x, y: 1 - point.y)
        case 3: return NormalizedPoint(x: point.y, y: 1 - point.x)
        default: return point
        }
    }
}

/// Maps the rendered macOS/Windows preview back to JNL's persisted source
/// coordinates. A preview cropped to the aperture uses a different viewport
/// from a full film scan, so that distinction lives here instead of in UI code.
/// Display coordinates have a top-left origin and cover the rendered preview:
/// after orientation, keystone, straightening and, when given, `crop`.
public struct PreviewCoordinateMapper: Hashable, Sendable {
    public var sourceViewport: NormalizedRect
    public var quarterTurns: Int
    public var horizontallyFlipped: Bool
    /// Clockwise fine rotation applied after orientation, with auto-crop.
    public var straightenDegrees: Double
    /// Width / height of the oriented and corrected picture before `crop`.
    /// Rotation happens in pixel space, so normalized coordinates need it.
    public var displayAspect: Double
    /// Keystone correction applied before straightening (−1...1).
    public var keystoneVertical: Double
    public var keystoneHorizontal: Double
    /// The picture crop applied last (top-left, normalized to the corrected
    /// picture), or nil when the preview shows the whole picture.
    public var crop: NormalizedRect?
    /// The turn of the whole scan, for photos whose frame is cut from the
    /// upright scan. The viewport then lies on that, and the three angles
    /// above are zero.
    public let level: ScanLevel?
    private let canvas: ScanCanvas?
    private var correction: GeometryCorrection

    public init(
        sourceViewport: NormalizedRect = NormalizedRect(x: 0, y: 0, width: 1, height: 1),
        quarterTurns: Int = 0,
        horizontallyFlipped: Bool = false,
        straightenDegrees: Double = 0,
        displayAspect: Double = 1,
        keystoneVertical: Double = 0,
        keystoneHorizontal: Double = 0,
        crop: NormalizedRect? = nil,
        level: ScanLevel? = nil
    ) {
        self.level = level
        canvas = level.map(ScanCanvas.init)
        let viewport = sourceViewport.clamped()
        self.sourceViewport = viewport.width > 0.000_001 && viewport.height > 0.000_001
            ? viewport
            : NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.horizontallyFlipped = horizontallyFlipped
        self.straightenDegrees = StraightenGeometry.clampedDegrees(straightenDegrees)
        self.displayAspect = displayAspect.isFinite && displayAspect > 0 ? displayAspect : 1
        self.keystoneVertical = GeometryCorrection.clampedKeystone(keystoneVertical)
        self.keystoneHorizontal = GeometryCorrection.clampedKeystone(keystoneHorizontal)
        if let crop,
           crop.width.isFinite, crop.height.isFinite, crop.x.isFinite, crop.y.isFinite,
           crop.width > 0.000_001, crop.height > 0.000_001,
           crop.width < 0.999_999 || crop.height < 0.999_999 || crop.x != 0 || crop.y != 0 {
            self.crop = crop
        } else {
            self.crop = nil
        }
        correction = GeometryCorrection(
            aspect: self.displayAspect,
            straightenDegrees: self.straightenDegrees,
            keystoneVertical: self.keystoneVertical,
            keystoneHorizontal: self.keystoneHorizontal
        )
    }

    /// Linear crop scale introduced by straightening and keystone (1 when
    /// no geometry correction is applied).
    public var straightenScale: Double {
        correction.cropScale
    }

    /// Picture aspect before `crop` for a rendered preview of
    /// `renderedAspect` (width / height) that was cut to `crop`.
    public static func frameAspect(renderedAspect: Double, crop: NormalizedRect?) -> Double {
        let aspect = renderedAspect.isFinite && renderedAspect > 0 ? renderedAspect : 1
        guard let crop, crop.width > 0.000_001, crop.height > 0.000_001 else { return aspect }
        return aspect * crop.height / crop.width
    }

    /// The whole way from the scan (bottom-left origin) to the displayed
    /// picture (top-left origin) and back, as row-major projective transforms.
    public var matrices: (toPicture: [Double], toScan: [Double]) {
        // Scan corners can lie beyond the aperture. Going from the four
        // display corners avoids snapping them onto the edges of the frame.
        let corners = [(0.0, 0.0), (1, 0), (1, 1), (0, 1)].map { corner -> (x: Double, y: Double) in
            let p = unclampedSourcePoint(forDisplayPoint: NormalizedPoint(x: corner.0, y: corner.1))
            return (x: p.x, y: p.y)
        }
        let inverse = Homography.unitSquare(to: corners)
        return (inverse.inverted.m, inverse.m)
    }

    /// Width / height of the source image in pixels, derived from the
    /// displayed aspect, the viewport and the quarter turns.
    public var sourceAspect: Double {
        if let level { return level.aspect }
        let oriented = quarterTurns % 2 == 0 ? displayAspect : 1 / displayAspect
        return oriented * sourceViewport.height / sourceViewport.width
    }

    /// Normalized source radii (x of the width, y of the height) of a circle
    /// whose radius is `fraction` of the source's shorter side, as heal
    /// spots store it.
    public func sourceRadii(forShortSideFraction fraction: Double) -> NormalizedPoint {
        let aspect = sourceAspect
        let value = max(0, fraction.isFinite ? fraction : 0)
        // Short side / width and short side / height.
        return aspect >= 1
            ? NormalizedPoint(x: value / aspect, y: value)
            : NormalizedPoint(x: value, y: value * aspect)
    }

    /// Inverse of `sourceRadii(forShortSideFraction:)`: `displayRadius` is
    /// horizontal, as a fraction of the rendered preview's width.
    public func shortSideFraction(
        forDisplayRadius displayRadius: Double,
        at sourceCenter: NormalizedPoint? = nil
    ) -> Double {
        let unit = displayRadii(forSourceRadii: sourceRadii(forShortSideFraction: 1), at: sourceCenter)
        // Both radii expressed as fractions of the preview width; keystone
        // can make them differ slightly, so average.
        let reference = max(0.000_001, (unit.x + unit.y / displayAspectAfterCrop) / 2)
        return max(0, displayRadius) / reference
    }

    /// Width / height of the rendered preview (after `crop`).
    public var displayAspectAfterCrop: Double {
        guard let crop else { return displayAspect }
        return displayAspect * crop.width / crop.height
    }

    public var hasKeystone: Bool {
        correction.hasKeystone
    }

    /// Oriented → display scale per axis around `sourceCenter`.
    private func localScale(at sourceCenter: NormalizedPoint?) -> (x: Double, y: Double) {
        guard let sourceCenter, correction.hasKeystone else {
            return (x: 1 / straightenScale, y: 1 / straightenScale)
        }
        let oriented = orientedPoint(forSourcePoint: sourceCenter)
        return correction.localScale(atOrientedPoint: (x: oriented.x, y: oriented.y))
    }

    public var straightenRadians: Double {
        straightenDegrees * .pi / 180
    }

    public func displayPoint(forSourcePoint sourcePoint: NormalizedPoint) -> NormalizedPoint {
        displayPoint(forOrientedPoint: orientedPoint(forSourcePoint: sourcePoint))
    }

    /// Source (bottom-left) → oriented (top-left, pre-correction) point.
    public func orientedPoint(forSourcePoint sourcePoint: NormalizedPoint) -> NormalizedPoint {
        let viewport = sourceViewport
        let source = canvas?.point(forScanPoint: sourcePoint.clamped()) ?? sourcePoint.clamped()
        let local = NormalizedPoint(
            x: (source.x - viewport.x) / viewport.width,
            y: (source.y - viewport.y) / viewport.height
        ).clamped()
        return local
            .verticallyFlipped()
            .oriented(
                quarterTurns: quarterTurns,
                horizontallyFlipped: horizontallyFlipped
            )
    }

    public func sourcePoint(forDisplayPoint displayPoint: NormalizedPoint) -> NormalizedPoint {
        let local = orientedPoint(forDisplayPoint: displayPoint)
            .clamped()
            .unoriented(
                quarterTurns: quarterTurns,
                horizontallyFlipped: horizontallyFlipped
            )
            .verticallyFlipped()
        let viewport = sourceViewport
        let point = NormalizedPoint(
            x: viewport.x + local.x * viewport.width,
            y: viewport.y + local.y * viewport.height
        )
        return (canvas?.scanPoint(for: point) ?? point).clamped()
    }

    /// Oriented (top-left, pre-correction) → displayed point. Points in the
    /// cropped-away areas land outside 0...1.
    public func displayPoint(forOrientedPoint oriented: NormalizedPoint) -> NormalizedPoint {
        let display = correction.displayPoint(forOrientedPoint: (x: oriented.x, y: oriented.y))
        return croppedPoint(forFramePoint: NormalizedPoint(x: display.x, y: display.y))
    }

    /// Displayed → oriented (top-left, pre-correction) point.
    public func orientedPoint(forDisplayPoint display: NormalizedPoint) -> NormalizedPoint {
        let frame = framePoint(forCroppedPoint: display)
        let oriented = correction.orientedPoint(forDisplayPoint: (x: frame.x, y: frame.y))
        return NormalizedPoint(x: oriented.x, y: oriented.y)
    }

    /// Corrected-picture point → rendered point after `crop`.
    public func croppedPoint(forFramePoint point: NormalizedPoint) -> NormalizedPoint {
        guard let crop else { return point }
        return NormalizedPoint(x: (point.x - crop.x) / crop.width, y: (point.y - crop.y) / crop.height)
    }

    /// Rendered point after `crop` → corrected-picture point.
    public func framePoint(forCroppedPoint point: NormalizedPoint) -> NormalizedPoint {
        guard let crop else { return point }
        return NormalizedPoint(x: crop.x + point.x * crop.width, y: crop.y + point.y * crop.height)
    }

    /// Source point of a display point without clamping to the viewport, for
    /// geometry such as crop corners that can reach the frame edge.
    public func unclampedSourcePoint(forDisplayPoint displayPoint: NormalizedPoint) -> NormalizedPoint {
        let local = orientedPoint(forDisplayPoint: displayPoint)
            .unclampedUnoriented(quarterTurns: quarterTurns, horizontallyFlipped: horizontallyFlipped)
        let viewport = sourceViewport
        let point = NormalizedPoint(
            x: viewport.x + local.x * viewport.width,
            y: viewport.y + (1 - local.y) * viewport.height
        )
        return canvas?.scanPoint(for: point) ?? point
    }

    /// Ellipse radii in top-left rendered-preview coordinates, measured along
    /// the ellipse's own axes (which are rotated by `straightenDegrees`).
    /// Keystone stretches the frame unevenly, so pass the mask's center to
    /// size the ellipse for where it sits.
    public func displayRadii(
        forSourceRadii sourceRadii: NormalizedPoint,
        at sourceCenter: NormalizedPoint? = nil
    ) -> NormalizedPoint {
        let scale = localScale(at: sourceCenter)
        let radii = canvas?.radii(forScanRadii: sourceRadii, at: sourceCenter ?? .center) ?? sourceRadii
        let horizontal = max(0, radii.x) / sourceViewport.width
        let vertical = max(0, radii.y) / sourceViewport.height
        let cropWidth = crop?.width ?? 1
        let cropHeight = crop?.height ?? 1
        return quarterTurns % 2 == 0
            ? NormalizedPoint(x: horizontal * scale.x / cropWidth, y: vertical * scale.y / cropHeight)
            : NormalizedPoint(x: vertical * scale.x / cropWidth, y: horizontal * scale.y / cropHeight)
    }

    public func sourceRadii(
        forDisplayRadii displayRadii: NormalizedPoint,
        at sourceCenter: NormalizedPoint? = nil
    ) -> NormalizedPoint {
        let scale = localScale(at: sourceCenter)
        let horizontal = max(0, displayRadii.x) * (crop?.width ?? 1) / scale.x
        let vertical = max(0, displayRadii.y) * (crop?.height ?? 1) / scale.y
        let radii = quarterTurns % 2 == 0
            ? NormalizedPoint(x: horizontal * sourceViewport.width, y: vertical * sourceViewport.height)
            : NormalizedPoint(x: vertical * sourceViewport.width, y: horizontal * sourceViewport.height)
        return canvas?.scanRadii(forRadii: radii, at: sourceCenter ?? .center) ?? radii
    }
}

/// A sampled neutral patch and its deterministic RGB correction. Storing the
/// gains makes a photograph render identically even if the picker improves in
/// a later JNL release.
public struct NeutralWhiteBalance: Codable, Hashable, Sendable {
    public var point: NormalizedPoint
    public var sampledColor: RGBValue
    public var gains: RGBValue
    public var strength: Double
    public var sampleRadius: Double
    public var sourceFlatFieldRevision: UUID?
    /// Worked out from the roll while developing, see `RollCast`, instead of
    /// being sampled by hand: `point` then means nothing. Absent otherwise.
    public var isAutomatic: Bool?

    public init(
        point: NormalizedPoint,
        sampledColor: RGBValue,
        gains: RGBValue,
        strength: Double = 1,
        sampleRadius: Double = 0.012,
        sourceFlatFieldRevision: UUID? = nil
    ) {
        self.point = point.clamped()
        self.sampledColor = sampledColor.clamped
        self.gains = gains.clamped(to: 0.25...4)
        self.strength = clampUnit(strength)
        self.sampleRadius = min(0.08, max(0.002, finiteOr(sampleRadius, fallback: 0.012)))
        self.sourceFlatFieldRevision = sourceFlatFieldRevision
    }

    public var effectiveGains: RGBValue {
        let amount = clampUnit(strength)
        return RGBValue(
            red: 1 + (gains.red - 1) * amount,
            green: 1 + (gains.green - 1) * amount,
            blue: 1 + (gains.blue - 1) * amount
        )
    }
}

public enum NeutralWhiteBalanceSampler {
    /// Returns nil for clipped or nearly black patches because those samples do
    /// not contain enough chroma information for a stable neutral correction.
    public static func correction(
        at point: NormalizedPoint,
        sampledColor: RGBValue,
        strength: Double = 1,
        sampleRadius: Double = 0.012,
        sourceFlatFieldRevision: UUID? = nil
    ) -> NeutralWhiteBalance? {
        let color = sampledColor.clamped
        guard color.average > 0.025, max(color.red, color.green, color.blue) < 0.985 else {
            return nil
        }

        let floor = 0.015
        let target = pow(
            max(floor, color.red) * max(floor, color.green) * max(floor, color.blue),
            1.0 / 3.0
        )
        let gains = RGBValue(
            red: target / max(floor, color.red),
            green: target / max(floor, color.green),
            blue: target / max(floor, color.blue)
        ).clamped(to: 0.25...4)

        return NeutralWhiteBalance(
            point: point,
            sampledColor: color,
            gains: gains,
            strength: strength,
            sampleRadius: sampleRadius,
            sourceFlatFieldRevision: sourceFlatFieldRevision
        )
    }
}

public struct RadialMask: Codable, Hashable, Sendable {
    public var center: NormalizedPoint
    public var radiusX: Double
    public var radiusY: Double
    public var feather: Double

    public init(
        center: NormalizedPoint = .center,
        radiusX: Double = 0.24,
        radiusY: Double = 0.32,
        feather: Double = 0.55
    ) {
        self.center = center.clamped()
        self.radiusX = min(1, max(0.015, finiteOr(radiusX, fallback: 0.24)))
        self.radiusY = min(1, max(0.015, finiteOr(radiusY, fallback: 0.32)))
        self.feather = clampUnit(feather)
    }

    public var clamped: RadialMask {
        RadialMask(center: center, radiusX: radiusX, radiusY: radiusY, feather: feather)
    }

    /// Smooth elliptical weight in source-image coordinates.
    public func weight(at point: NormalizedPoint) -> Double {
        let safe = clamped
        let dx = (point.x - safe.center.x) / safe.radiusX
        let dy = (point.y - safe.center.y) / safe.radiusY
        let distance = sqrt(dx * dx + dy * dy)
        guard distance < 1 - 0.000_000_001 else { return 0 }
        let innerEdge = 1 - safe.feather
        guard safe.feather > 0.000_001, distance > innerEdge else { return 1 }
        let t = clampUnit((1 - distance) / safe.feather)
        return t * t * (3 - 2 * t)
    }
}

public enum LocalExposureModel: String, CaseIterable, Codable, Hashable, Sendable {
    case encodedLegacy
    case linearV1
}

public struct LocalToneAdjustment: Codable, Hashable, Sendable {
    public var exposure: Double
    public var contrast: Double
    public var saturation: Double
    /// Normalized warm/cool correction in -1...1.
    public var temperature: Double
    /// Normalized green/magenta correction in -1...1.
    public var tint: Double
    /// Missing on masks saved before 0.22, including masks on otherwise current photos.
    public var exposureModel: LocalExposureModel?

    public init(
        exposure: Double = 0.5,
        contrast: Double = 0,
        saturation: Double = 0,
        temperature: Double = 0,
        tint: Double = 0,
        exposureModel: LocalExposureModel? = .linearV1
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.saturation = saturation
        self.temperature = temperature
        self.tint = tint
        self.exposureModel = exposureModel
    }

    public static let neutral = LocalToneAdjustment(exposure: 0)

    public var resolvedExposureModel: LocalExposureModel {
        exposureModel ?? .encodedLegacy
    }

    public var exposureRange: ClosedRange<Double> {
        resolvedExposureModel == .linearV1 ? -4...4 : -2...2
    }

    public var clamped: LocalToneAdjustment {
        let range = exposureRange
        return LocalToneAdjustment(
            exposure: min(range.upperBound, max(range.lowerBound, finiteOr(exposure))),
            contrast: min(1, max(-1, finiteOr(contrast))),
            saturation: min(1, max(-1, finiteOr(saturation))),
            temperature: min(1, max(-1, finiteOr(temperature))),
            tint: min(1, max(-1, finiteOr(tint))),
            exposureModel: exposureModel
        )
    }

    public var isNeutral: Bool {
        let safe = clamped
        return safe.exposure == 0
            && safe.contrast == 0
            && safe.saturation == 0
            && safe.temperature == 0
            && safe.tint == 0
    }
}

public enum MaskKind: String, Codable, CaseIterable, Sendable {
    case radial, linear, luminance, color
}

/// Positions are on the original scan. The ellipse centre is also the
/// full-strength end of a gradient. Range samples are display RGB.
public struct MaskComponent: Codable, Hashable, Sendable {
    public static let limit = 8
    public var kind: MaskKind
    public var subtract: Bool
    public var shape: RadialMask
    public var end: NormalizedPoint
    public var sample: RGBValue
    public var tolerance: Double

    public init(kind: MaskKind = .radial, subtract: Bool = false, shape: RadialMask = RadialMask(),
                end: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.2),
                sample: RGBValue = RGBValue(red: 0.5, green: 0.5, blue: 0.5), tolerance: Double = 0.25) {
        self.kind = kind
        self.subtract = subtract
        self.shape = shape.clamped
        self.end = end.clamped()
        self.sample = sample.clamped
        self.tolerance = min(1, max(0.01, finiteOr(tolerance, fallback: 0.25)))
    }

    public var clamped: Self {
        Self(kind: kind, subtract: subtract, shape: shape, end: end, sample: sample, tolerance: tolerance)
    }

    public func weight(at point: NormalizedPoint, color: RGBValue, aspect: Double) -> Double {
        switch kind {
        case .radial: return shape.weight(at: point)
        case .linear:
            let x = (end.x - shape.center.x) * aspect, y = end.y - shape.center.y
            let projection = (point.x - shape.center.x) * aspect * x + (point.y - shape.center.y) * y
            return clampUnit(1 - projection / max(1e-10, x * x + y * y))
        case .luminance, .color:
            let r = color.red - sample.red, g = color.green - sample.green, b = color.blue - sample.blue
            let distance = kind == .luminance ? abs(0.2126 * r + 0.7152 * g + 0.0722 * b)
                : sqrt((r * r + g * g + b * b) / 3)
            let v = clampUnit(1 - distance / max(0.01, tolerance))
            return v * v * (3 - 2 * v)
        }
    }
}

public struct RadialLocalAdjustment: Codable, Hashable, Identifiable, Sendable {
    public static let maximumCount = 8

    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var mask: RadialMask
    public var tone: LocalToneAdjustment
    /// Absent on a single ellipse from an older library.
    public var components: [MaskComponent]?
    public var amount: Double?
    public var inverted: Bool?

    public var parts: [MaskComponent] {
        if let components, !components.isEmpty { return components }
        return [MaskComponent(shape: mask)]
    }

    public var usesSingleEllipse: Bool {
        components == nil && (amount ?? 1) == 1 && inverted != true
    }

    public func weight(at point: NormalizedPoint, color: RGBValue, aspect: Double = 1) -> Double {
        var result = 0.0
        if let components, !components.isEmpty {
            for part in components.prefix(MaskComponent.limit) {
                let value = part.weight(at: point, color: color, aspect: aspect)
                result = part.subtract ? result * (1 - value) : max(result, value)
            }
        } else {
            result = mask.weight(at: point)
        }
        return (inverted == true ? 1 - result : result) * clampUnit(amount ?? 1)
    }

    public init(
        id: UUID = UUID(),
        name: String = "径向蒙版",
        isEnabled: Bool = true,
        mask: RadialMask = RadialMask(),
        tone: LocalToneAdjustment = LocalToneAdjustment(),
        components: [MaskComponent]? = nil, amount: Double? = nil, inverted: Bool? = nil
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "径向蒙版" : name
        self.isEnabled = isEnabled
        self.mask = mask.clamped
        self.tone = tone.clamped
        self.components = components?.prefix(MaskComponent.limit).map(\.clamped)
        self.amount = amount.map(clampUnit)
        self.inverted = inverted
    }

    public var clamped: RadialLocalAdjustment {
        RadialLocalAdjustment(id: id, name: name, isEnabled: isEnabled, mask: mask, tone: tone,
                              components: components, amount: amount, inverted: inverted)
    }
}

/// A deliberately conservative, continuous skin-likelihood estimate. It is a
/// protection mask, not face recognition: no image or biometric data leaves JNL.
public enum SkinToneProtection {
    public static func confidence(for input: RGBValue) -> Double {
        let color = input.clamped
        let maximum = max(color.red, color.green, color.blue)
        let minimum = min(color.red, color.green, color.blue)
        let chroma = maximum - minimum
        guard maximum > 0.06, maximum < 0.985, chroma > 0.015 else { return 0 }

        let hue: Double
        if maximum == color.red {
            hue = 60 * ((color.green - color.blue) / chroma).truncatingRemainder(dividingBy: 6)
        } else if maximum == color.green {
            hue = 60 * ((color.blue - color.red) / chroma + 2)
        } else {
            hue = 60 * ((color.red - color.green) / chroma + 4)
        }
        let wrappedHue = hue < 0 ? hue + 360 : hue
        let hueDistance = min(abs(wrappedHue - 24), 360 - abs(wrappedHue - 24))
        let hueScore = smoothDescending(hueDistance, fullUntil: 12, zeroAt: 48)

        let saturation = chroma / max(maximum, 0.000_001)
        let saturationScore = smoothBand(saturation, lowerZero: 0.025, lowerFull: 0.09, upperFull: 0.68, upperZero: 0.92)
        let luma = color.red * 0.2126 + color.green * 0.7152 + color.blue * 0.0722
        let lumaScore = smoothBand(luma, lowerZero: 0.035, lowerFull: 0.10, upperFull: 0.88, upperZero: 0.98)

        let cb = 0.5 - 0.168_736 * color.red - 0.331_264 * color.green + 0.5 * color.blue
        let cr = 0.5 + 0.5 * color.red - 0.418_688 * color.green - 0.081_312 * color.blue
        let ellipse = sqrt(pow((cb - 0.42) / 0.16, 2) + pow((cr - 0.595) / 0.13, 2))
        let chromaScore = smoothDescending(ellipse, fullUntil: 0.42, zeroAt: 1.18)

        return clampUnit(hueScore * saturationScore * lumaScore * chromaScore)
    }
}

public enum LocalAdjustmentProcessor {
    public static func applyNeutralWhiteBalance(
        to input: RGBValue,
        correction: NeutralWhiteBalance?
    ) -> RGBValue {
        guard let correction else { return input.clamped }
        let gains = correction.effectiveGains
        return RGBValue(
            red: input.red * gains.red,
            green: input.green * gains.green,
            blue: input.blue * gains.blue
        ).clamped
    }

    public static func apply(
        to input: RGBValue,
        at point: NormalizedPoint,
        adjustments: [RadialLocalAdjustment],
        skinProtection: Double = 0
    ) -> RGBValue {
        let masks = adjustments.prefix(RadialLocalAdjustment.maximumCount).lazy.filter {
            $0.isEnabled && !$0.tone.isNeutral
        }
        // A legacy-only stack historically clips even outside the masks.
        let extended = masks.contains { $0.tone.resolvedExposureModel == .linearV1 }
        var result = extended ? input : input.clamped
        let protection = clampUnit(skinProtection)

        for entry in masks {
            let safe = entry.clamped
            let weight = safe.weight(at: point, color: result.clamped)
            guard weight > 0 else { continue }
            let colorWeight = weight * (
                1 - protection * SkinToneProtection.confidence(for: result)
            )
            switch safe.tone.resolvedExposureModel {
            case .linearV1:
                result = applyLinear(safe.tone, to: result, toneWeight: weight, colorWeight: colorWeight)
            case .encodedLegacy:
                // Match the legacy kernel's input floor after a linear mask.
                let original = extended ? result.clamped(to: 0...Double.greatestFiniteMagnitude) : result
                result = apply(
                    safe.tone,
                    to: original,
                    toneWeight: weight,
                    colorWeight: colorWeight
                )
            }
        }
        return result
    }

    public static func blendCreativeEffect(
        original: RGBValue,
        transformed: RGBValue,
        skinProtection: Double
    ) -> RGBValue {
        guard skinProtection > 0 else { return transformed }
        let restore = clampUnit(skinProtection) * SkinToneProtection.confidence(for: original)
        guard restore > 0 else { return transformed }
        let originalLinear = decodedExtendedSRGB(original)
        let transformedLinear = decodedExtendedSRGB(transformed)
        return RGBValue(
            red: extendedSRGBEncode(
                transformedLinear.red + (originalLinear.red - transformedLinear.red) * restore
            ),
            green: extendedSRGBEncode(
                transformedLinear.green + (originalLinear.green - transformedLinear.green) * restore
            ),
            blue: extendedSRGBEncode(
                transformedLinear.blue + (originalLinear.blue - transformedLinear.blue) * restore
            )
        )
    }

    private static func decodedExtendedSRGB(_ color: RGBValue) -> RGBValue {
        RGBValue(
            red: extendedSRGBDecode(color.red),
            green: extendedSRGBDecode(color.green),
            blue: extendedSRGBDecode(color.blue)
        )
    }

    private static func extendedSRGBDecode(_ encoded: Double) -> Double {
        let value = finiteOr(encoded)
        let magnitude = abs(value)
        guard magnitude > 0.040_45 else { return value / 12.92 }
        let linear = pow((magnitude + 0.055) / 1.055, 2.4)
        return value < 0 ? -linear : linear
    }

    private static func extendedSRGBEncode(_ linear: Double) -> Double {
        let value = finiteOr(linear)
        let magnitude = abs(value)
        guard magnitude > 0.003_130_8 else { return value * 12.92 }
        let encoded = 1.055 * pow(magnitude, 1 / 2.4) - 0.055
        return value < 0 ? -encoded : encoded
    }

    /// Inputs and outputs of the portable processor are extended sRGB.
    private static func applyLinear(
        _ tone: LocalToneAdjustment,
        to input: RGBValue,
        toneWeight: Double,
        colorWeight: Double
    ) -> RGBValue {
        let scale = pow(2, tone.exposure * toneWeight)
        let contrast = 1 + tone.contrast * toneWeight
        func exposed(_ channel: Double) -> Double {
            let encoded = extendedSRGBEncode(extendedSRGBDecode(channel) * scale)
            return (encoded - 0.5) * contrast + 0.5
        }
        let warmth = tone.temperature * colorWeight * 0.12
        let magenta = tone.tint * colorWeight * 0.08
        let red = exposed(input.red) + (warmth + magenta * 0.5)
        let green = exposed(input.green) - magenta
        let blue = exposed(input.blue) - (warmth - magenta * 0.5)
        let luma = red * 0.2126 + green * 0.7152 + blue * 0.0722
        let saturation = 1 + tone.saturation * colorWeight
        return RGBValue(
            red: luma + (red - luma) * saturation,
            green: luma + (green - luma) * saturation,
            blue: luma + (blue - luma) * saturation
        )
    }

    private static func apply(
        _ adjustment: LocalToneAdjustment,
        to input: RGBValue,
        toneWeight: Double,
        colorWeight: Double
    ) -> RGBValue {
        let safe = adjustment.clamped
        let toneAmount = clampUnit(toneWeight)
        let colorAmount = clampUnit(colorWeight)
        let exposureScale = pow(2, safe.exposure * toneAmount)
        var color = RGBValue(
            red: input.red * exposureScale,
            green: input.green * exposureScale,
            blue: input.blue * exposureScale
        )

        let contrast = 1 + safe.contrast * toneAmount
        color = RGBValue(
            red: (color.red - 0.5) * contrast + 0.5,
            green: (color.green - 0.5) * contrast + 0.5,
            blue: (color.blue - 0.5) * contrast + 0.5
        )

        let warmth = safe.temperature * colorAmount * 0.12
        let magenta = safe.tint * colorAmount * 0.08
        color.red += warmth + magenta * 0.5
        color.green -= magenta
        color.blue -= warmth - magenta * 0.5

        let luma = color.red * 0.2126 + color.green * 0.7152 + color.blue * 0.0722
        let saturation = 1 + safe.saturation * colorAmount
        return RGBValue(
            red: luma + (color.red - luma) * saturation,
            green: luma + (color.green - luma) * saturation,
            blue: luma + (color.blue - luma) * saturation
        ).clamped
    }
}

public extension RGBValue {
    var clamped: RGBValue { clamped(to: 0...1) }

    func clamped(to range: ClosedRange<Double>) -> RGBValue {
        RGBValue(
            red: min(range.upperBound, max(range.lowerBound, finiteOr(red))),
            green: min(range.upperBound, max(range.lowerBound, finiteOr(green))),
            blue: min(range.upperBound, max(range.lowerBound, finiteOr(blue)))
        )
    }
}

private func finiteOr(_ value: Double, fallback: Double = 0) -> Double {
    value.isFinite ? value : fallback
}

private func clampUnit(_ value: Double) -> Double {
    min(1, max(0, finiteOr(value)))
}

private func smoothStep(_ value: Double) -> Double {
    let t = clampUnit(value)
    return t * t * (3 - 2 * t)
}

private func smoothDescending(_ value: Double, fullUntil: Double, zeroAt: Double) -> Double {
    guard zeroAt > fullUntil else { return value <= fullUntil ? 1 : 0 }
    return 1 - smoothStep((value - fullUntil) / (zeroAt - fullUntil))
}

private func smoothBand(
    _ value: Double,
    lowerZero: Double,
    lowerFull: Double,
    upperFull: Double,
    upperZero: Double
) -> Double {
    let rising = smoothStep((value - lowerZero) / max(0.000_001, lowerFull - lowerZero))
    let falling = 1 - smoothStep((value - upperFull) / max(0.000_001, upperZero - upperFull))
    return clampUnit(min(rising, falling))
}
