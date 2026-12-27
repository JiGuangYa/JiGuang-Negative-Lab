import Foundation
import JNLCore

public struct RenderSize: Equatable, Sendable {
    public let width, height: Int
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public struct RenderRect: Equatable, Sendable {
    public let x, y, width, height: Double
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var isEmpty: Bool { !(width > 0 && height > 0 && maxX.isFinite && maxY.isFinite) }
    public static let unit = RenderRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
    init(x: Int, y: Int, width: Int, height: Int) {
        self.init(x: Double(x), y: Double(y), width: Double(width), height: Double(height))
    }

    var integral: Self {
        Self(x: floor(x), y: floor(y), width: ceil(maxX) - floor(x), height: ceil(maxY) - floor(y))
    }
    func shrunk(_ by: Double) -> Self {
        Self(x: x + by, y: y + by, width: width - 2 * by, height: height - 2 * by)
    }
    func intersection(_ other: Self) -> Self {
        let l = max(x, other.x)
        let b = max(y, other.y)
        return Self(x: l, y: b, width: min(maxX, other.maxX) - l, height: min(maxY, other.maxY) - b)
    }

    func scaled(_ sx: Double, _ sy: Double) -> Self {
        Self(x: x * sx, y: y * sy, width: width * sx, height: height * sy)
    }

    /// The viewport includes a quarter-screen pan margin on each side.
    public var detailWindow: Self {
        Self(x: x - width / 4, y: y - height / 4, width: 1.5 * width, height: 1.5 * height).intersection(.unit)
    }

    public func limitedLongEdge(_ target: Double, size: RenderSize) -> Double {
        let longest = Double(max(size.width, size.height))
        if longest <= 0 { return 0 }
        let cap = min(longest, target)
        let scale = cap / longest
        let w = Double(size.width) * width * scale
        let h = Double(size.height) * height * scale
        let budget = 4096.0 * 4096
        if (w + 4) * (h + 4) <= budget { return cap }
        let sum = 2 * (w + h)
        let factor = (budget - 16) / (sqrt(sum * sum + w * h * (budget - 16)) + sum)
        return floor(cap * factor)
    }
}

extension FilmAdjustments {
    var turns: Int { ((rotationQuarterTurns ?? 0) % 4 + 4) % 4 }
}

struct CropWindow: Sendable {
    let corners: [SIMD2<Double>]
    let bounds: RenderRect
    init?(_ scan: RenderRect, _ a: FilmAdjustments, _ aperture: NormalizedRect) {
        let w = scan.width
        let h = scan.height
        let aw = w * aperture.width
        let ah = h * aperture.height
        let aspect = a.turns % 2 == 0 ? aw / ah : ah / aw
        guard a.crop != nil, aw > 1, ah > 1, let c = a.effectiveCrop(frameAspect: aspect) else { return nil }
        bounds = RenderRect(x: aperture.x * w - 2, y: aperture.y * h - 2, width: aw + 4, height: ah + 4)
        let mapper = PreviewCoordinateMapper(
            sourceViewport: aperture, quarterTurns: a.turns,
            horizontallyFlipped: a.isHorizontallyFlipped == true, straightenDegrees: a.resolvedStraightenDegrees,
            displayAspect: aspect, keystoneVertical: a.resolvedKeystoneVertical,
            keystoneHorizontal: a.resolvedKeystoneHorizontal)
        corners = [(c.x, c.y), (c.maxX, c.y), (c.maxX, c.maxY), (c.x, c.maxY)].map { x, y in
            let p = mapper.unclampedSourcePoint(forDisplayPoint: NormalizedPoint(x: x, y: y))
            return SIMD2(p.x * w, p.y * h)
        }
    }

    func masks(_ x: Float, _ y: Float) -> Bool {
        let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
        if p.x < bounds.x || p.x > bounds.maxX || p.y < bounds.y || p.y > bounds.maxY { return false }
        var positive = false
        var negative = false
        for i in 0..<4 {
            let v = corners[(i + 1) % 4] - corners[i]
            let d = p - corners[i]
            let cross = v.x * d.y - v.y * d.x
            if cross > 0 { positive = true }
            if cross < 0 { negative = true }
        }
        return positive && negative
    }
}

struct Geometry: Sendable {
    let source: RenderRect
    /// The part of `source` that is shown, where it is not turned any more.
    let picture: RenderRect
    let turns: Int
    let flip: Bool
    let correction: GeometryCorrection
    let orientedWidth, orientedHeight: Double
    let offsetX, offsetY: Double
    let width, height: Int
    let crop: NormalizedRect?
    let originX, originY: Double

    /// `scan` is upright and `a` holds what is still to be done to it.
    init(_ scan: RenderRect, _ a: FilmAdjustments, _ framing: ScanFraming, converted: Bool) {
        var frame = scan
        if !a.preserveSprockets || framing.canvas != nil {
            let window = framing.window
            let r = RenderRect(x: window.x, y: window.y, width: window.width, height: window.height)
                .scaled(frame.width, frame.height)
            let left = ceil(r.x - 0.001)
            let bottom = ceil(r.y - 0.001)
            let inner = RenderRect(
                x: left, y: bottom, width: floor(r.maxX + 0.001) - left, height: floor(r.maxY + 0.001) - bottom)
            frame = (inner.isEmpty ? r.integral : inner).intersection(frame)
        }
        source = frame
        turns = a.turns
        flip = a.isHorizontallyFlipped == true
        let w = turns % 2 == 0 ? frame.width : frame.height
        let h = turns % 2 == 0 ? frame.height : frame.width
        orientedWidth = w
        orientedHeight = h
        correction = w > 1 && h > 1 ? a.geometryCorrection(aspect: w / h) : GeometryCorrection(aspect: w / h)
        let cw = max(1, floor(w * correction.cropScale))
        let ch = max(1, floor(h * correction.cropScale))
        // CIImage.oriented rotates the origin too, even though the width
        // and height used for its internal translation exclude that origin.
        var ox = frame.x
        var oy = frame.y
        for _ in 0..<turns { (ox, oy) = (oy, -ox) }
        if flip { ox = -ox }
        if !correction.isIdentity {
            ox = 0
            oy = 0
        }
        if !(converted && a.preserveSprockets), cw > 1, ch > 1, let c = a.effectiveCrop(frameAspect: cw / ch) {
            let l = (ox + cw * c.x).rounded() - ox
            let r = (ox + cw * c.maxX).rounded() - ox
            let t = ch + oy - (oy + ch - ch * c.y).rounded()
            let b = ch + oy - (oy + ch - ch * c.maxY).rounded()
            width = max(1, Int(r - l))
            height = max(1, Int(b - t))
            offsetX = (w - cw) / 2 + l
            offsetY = (h - ch) / 2 + t
            originX = 0
            originY = 0
            crop = c
        } else {
            width = Int(cw)
            height = Int(ch)
            offsetX = (w - cw) / 2
            offsetY = (h - ch) / 2
            originX = ox
            originY = oy
            crop = nil
        }
        picture = correction.isIdentity
            ? Self.shown(frame, turns: turns, flip: flip, x: offsetX, y: offsetY, width: width, height: height) : frame
    }

    /// A cut from the turned photo, on the scan.
    private static func shown(
        _ frame: RenderRect, turns: Int, flip: Bool, x: Double, y: Double, width: Int, height: Int
    ) -> RenderRect {
        let (w, h) = turns % 2 == 0 ? (frame.width, frame.height) : (frame.height, frame.width)
        let right = w - x - Double(width), bottom = h - y - Double(height)
        // The margins on all four sides, in the photo's own order.
        let (l, r) = flip ? (right, x) : (x, right)
        let (left, top, far, low) = switch turns {
        case 1: (y, r, bottom, l)
        case 2: (r, bottom, l, y)
        case 3: (bottom, l, y, r)
        default: (l, y, r, bottom)
        }
        return RenderRect(x: frame.x + left, y: frame.y + low, width: frame.width - left - far, height: frame.height - top - low)
    }

    /// Top-first output pixel centres to bottom-first scan pixel indices.
    func inverse(_ x: Double, _ y: Double) -> (Double, Double) {
        var u = x + offsetX
        var v = y + offsetY
        if !correction.isIdentity {
            let point = correction.orientedPoint(
                forDisplayPoint: (
                    (u / orientedWidth - 0.5) / correction.cropScale + 0.5,
                    (v / orientedHeight - 0.5) / correction.cropScale + 0.5
                ))
            u = point.x * orientedWidth
            v = point.y * orientedHeight
        }
        if flip { u = orientedWidth - u }
        switch turns {
        case 1: return (source.x + v - 0.5, source.y + u - 0.5)
        case 2: return (source.maxX - u - 0.5, source.y + v - 0.5)
        case 3: return (source.maxX - v - 0.5, source.maxY - u - 0.5)
        default: return (source.x + u - 0.5, source.maxY - v - 0.5)
        }
    }
}

struct OutputPlan: Sendable {
    let scale: Double
    let full: RenderSize
    let rect: RenderRect
    let target: Double
    let startX, startY, width, height: Int
    let shiftX, shiftY: Double
    let recipe: ExportRecipe?

    init(_ g: Geometry, _ output: RenderTarget, captionLines: Int = 0, canvas: RenderSize? = nil) throws {
        let longest = Double(max(g.width, g.height))
        // On the film of its roll the photo is smaller than what is limited.
        let whole = canvas ?? RenderSize(width: g.width, height: g.height), share = longest / Double(max(whole.width, whole.height))
        let size = RenderSize(width: g.width, height: g.height)
        var region: RenderRect?
        var ox = 0.0
        var oy = 0.0
        var export: ExportRecipe?
        switch output {
        case .detail(let edge, let rect):
            if let rect {
                guard !rect.isEmpty else { throw RenderError.invalidRegion }
                region = rect
                target = rect.limitedLongEdge(edge, size: size)
            } else {
                target = edge
            }
        case .export(let settings):
            export = settings.normalized
            if let export, export.frame != nil || canvas != nil {
                target = longest * export.downscaleFactor(
                    width: Double(whole.width), height: Double(whole.height), captionLines: captionLines)
            } else {
                target = Double(export?.longEdgeLimit(width: Double(g.width), height: Double(g.height)) ?? Int(longest))
            }
        case .preview(let edge), .thumbnail(let edge):
            target = max(1, Double(edge) * share)
            ox = g.originX
            oy = g.originY
        }
        guard target.isFinite, target >= 1 else { throw RenderError.invalidRegion }
        recipe = export
        scale = min(1, target / longest)
        let w = Double(g.width) * scale
        let h = Double(g.height) * scale
        if export != nil {
            full = RenderSize(width: max(1, Int(w.rounded())), height: max(1, Int(h.rounded())))
            shiftX = 0
            shiftY = h - Double(full.height)
        } else {
            var bounds = RenderRect(x: ox * scale, y: oy * scale, width: w, height: h)
            // A cut that starts between two pixels would touch one more than
            // the limit allows.
            let pixels = bounds.shrunk(1e-6).integral
            if scale < 1, max(pixels.width, pixels.height) > target {
                ox = 0
                oy = 0
                bounds = RenderRect(x: 0, y: 0, width: w, height: h).shrunk(1e-6)
            }
            bounds = bounds.integral
            full = RenderSize(width: Int(bounds.width), height: Int(bounds.height))
            shiftX = bounds.x - ox * scale
            shiftY = h + oy * scale - bounds.maxY
        }
        let fw = Double(full.width)
        let fh = Double(full.height)
        // CGRect.applying computes both transformed corners before it
        // derives the size. Preserve its rounding at exact pixel edges.
        let view = region ?? .unit
        let draw = RenderRect(
            x: view.x * fw, y: view.y * fh, width: view.maxX * fw - view.x * fw,
            height: view.maxY * fh - view.y * fh
        ).integral
            .intersection(RenderRect(x: 0, y: 0, width: fw, height: fh))
        guard !draw.isEmpty else { throw RenderError.invalidRegion }
        if case .detail = output, draw.width * draw.height > (region == nil ? 67_108_864 : 16_777_216) {
            throw RenderError.invalidRegion
        }
        startX = Int(draw.x)
        startY = Int(draw.y)
        width = Int(draw.width)
        height = Int(draw.height)
        rect = draw.scaled(1 / fw, 1 / fh)
    }
}
