import Foundation

/// Keystone (perspective) and straightening applied to the oriented frame,
/// followed by the largest centered same-aspect crop with no empty areas.
///
/// Coordinates: "oriented" points are normalized (0...1) with a top-left
/// origin and y pointing down, after quarter turns and flip. Internally the
/// frame is measured in "aspect space" (x in 0...aspect, y in 0...1) so that
/// rotation is isotropic. Keystone moves the frame corners symmetrically:
/// a positive vertical value widens the top edge and narrows the bottom
/// (correcting verticals that converge upwards); a positive horizontal value
/// lengthens the left edge and shortens the right.
public struct GeometryCorrection: Hashable, Sendable {
    /// Corner travel at full strength, as a fraction of the frame size.
    public static let maximumKeystoneShift = 0.4

    public let aspect: Double
    public let straightenDegrees: Double
    public let keystoneVertical: Double
    public let keystoneHorizontal: Double
    /// Linear scale of the final centered crop relative to the frame.
    public let cropScale: Double
    private let homography: Homography?
    private let inverseHomography: Homography?

    public init(
        aspect: Double,
        straightenDegrees: Double = 0,
        keystoneVertical: Double = 0,
        keystoneHorizontal: Double = 0
    ) {
        let safeAspect = aspect.isFinite && aspect > 0 ? aspect : 1
        let degrees = StraightenGeometry.clampedDegrees(straightenDegrees)
        let vertical = Self.clampedKeystone(keystoneVertical)
        let horizontal = Self.clampedKeystone(keystoneHorizontal)
        self.aspect = safeAspect
        self.straightenDegrees = degrees
        self.keystoneVertical = vertical
        self.keystoneHorizontal = horizontal
        if vertical == 0 && horizontal == 0 {
            homography = nil
            inverseHomography = nil
            cropScale = StraightenGeometry.cropScale(aspect: safeAspect, degrees: degrees)
        } else {
            let corners = Self.keystoneCorners(aspect: safeAspect, vertical: vertical, horizontal: horizontal)
            let forward = Homography.unitSquare(to: corners)
            homography = forward
            inverseHomography = forward.inverted
            cropScale = Self.solveCropScale(
                aspect: safeAspect,
                quad: corners.map { Self.rotate($0, degrees: degrees, aspect: safeAspect) }
            )
        }
    }

    public static func clampedKeystone(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 0 }
        return min(1, max(-1, value))
    }

    public var isIdentity: Bool {
        straightenDegrees == 0 && keystoneVertical == 0 && keystoneHorizontal == 0
    }

    public var hasKeystone: Bool {
        keystoneVertical != 0 || keystoneHorizontal != 0
    }

    /// Where the frame's corners land after keystone, in aspect space
    /// (top-left, top-right, bottom-right, bottom-left; y down).
    public static func keystoneCorners(
        aspect: Double,
        vertical: Double,
        horizontal: Double
    ) -> [(x: Double, y: Double)] {
        let dx = clampedKeystone(vertical) * maximumKeystoneShift * aspect / 2
        let dy = clampedKeystone(horizontal) * maximumKeystoneShift / 2
        return [
            (x: -dx, y: -dy),
            (x: aspect + dx, y: dy),
            (x: aspect - dx, y: 1 - dy),
            (x: dx, y: 1 + dy)
        ]
    }

    /// Oriented (top-left normalized) → displayed point after correction and
    /// crop. Points in removed areas land outside 0...1.
    public func displayPoint(forOrientedPoint point: (x: Double, y: Double)) -> (x: Double, y: Double) {
        guard !isIdentity else { return point }
        var p = (x: point.x * aspect, y: point.y)
        if let homography {
            p = homography.apply((x: point.x, y: point.y))
        }
        p = Self.rotate(p, degrees: straightenDegrees, aspect: aspect)
        return (
            x: (p.x - aspect / 2) / (aspect * cropScale) + 0.5,
            y: (p.y - 0.5) / cropScale + 0.5
        )
    }

    /// On-screen length per unit of oriented length along the oriented x and
    /// y axes at `point`, both measured in frame heights. Uniformly
    /// 1 / cropScale without keystone; perspective makes it vary locally.
    public func localScale(atOrientedPoint point: (x: Double, y: Double)) -> (x: Double, y: Double) {
        guard hasKeystone else { return (x: 1 / cropScale, y: 1 / cropScale) }
        let step = 0.001
        func span(_ from: (x: Double, y: Double), _ to: (x: Double, y: Double)) -> Double {
            let a = displayPoint(forOrientedPoint: from)
            let b = displayPoint(forOrientedPoint: to)
            return hypot((b.x - a.x) * aspect, b.y - a.y)
        }
        return (
            x: span((x: point.x - step, y: point.y), (x: point.x + step, y: point.y)) / (2 * step * aspect),
            y: span((x: point.x, y: point.y - step), (x: point.x, y: point.y + step)) / (2 * step)
        )
    }

    /// Displayed → oriented (top-left normalized) point.
    public func orientedPoint(forDisplayPoint point: (x: Double, y: Double)) -> (x: Double, y: Double) {
        guard !isIdentity else { return point }
        var p = (
            x: (point.x - 0.5) * aspect * cropScale + aspect / 2,
            y: (point.y - 0.5) * cropScale + 0.5
        )
        p = Self.rotate(p, degrees: -straightenDegrees, aspect: aspect)
        if let inverseHomography {
            let unit = inverseHomography.apply(p)
            return (x: unit.x, y: unit.y)
        }
        return (x: p.x / aspect, y: p.y)
    }

    /// Clockwise on screen (y down) about the frame center.
    static func rotate(_ point: (x: Double, y: Double), degrees: Double, aspect: Double) -> (x: Double, y: Double) {
        guard degrees != 0 else { return point }
        let angle = degrees * .pi / 180
        let cx = aspect / 2
        let x = point.x - cx
        let y = point.y - 0.5
        return (
            x: x * cos(angle) - y * sin(angle) + cx,
            y: x * sin(angle) + y * cos(angle) + 0.5
        )
    }

    /// Largest scale s so the centered rect (s·aspect × s) fits in `quad`.
    static func solveCropScale(aspect: Double, quad: [(x: Double, y: Double)]) -> Double {
        func fits(_ scale: Double) -> Bool {
            let halfWidth = aspect * scale / 2
            let halfHeight = scale / 2
            let corners = [
                (x: aspect / 2 - halfWidth, y: 0.5 - halfHeight),
                (x: aspect / 2 + halfWidth, y: 0.5 - halfHeight),
                (x: aspect / 2 + halfWidth, y: 0.5 + halfHeight),
                (x: aspect / 2 - halfWidth, y: 0.5 + halfHeight)
            ]
            return corners.allSatisfy { contains(quad, $0) }
        }
        var low = 0.0
        var high = 1.0
        if fits(high) { return 1 }
        for _ in 0..<48 {
            let mid = (low + high) / 2
            if fits(mid) { low = mid } else { high = mid }
        }
        return max(0.01, low)
    }

    /// Point-in-convex-polygon test with a hair of tolerance for points on
    /// an edge.
    static func contains(_ polygon: [(x: Double, y: Double)], _ point: (x: Double, y: Double)) -> Bool {
        var sign = 0.0
        for index in polygon.indices {
            let a = polygon[index]
            let b = polygon[(index + 1) % polygon.count]
            let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
            if abs(cross) < 1e-12 { continue }
            if sign == 0 { sign = cross > 0 ? 1 : -1 } else if (cross > 0 ? 1 : -1) != sign { return false }
        }
        return true
    }
}

/// Row-major 3×3 projective transform.
struct Homography: Hashable, Sendable {
    var m: [Double]

    func apply(_ point: (x: Double, y: Double)) -> (x: Double, y: Double) {
        let w = m[6] * point.x + m[7] * point.y + m[8]
        let safeW = abs(w) < 1e-12 ? 1e-12 : w
        return (
            x: (m[0] * point.x + m[1] * point.y + m[2]) / safeW,
            y: (m[3] * point.x + m[4] * point.y + m[5]) / safeW
        )
    }

    var inverted: Homography {
        let a = m
        let c00 = a[4] * a[8] - a[5] * a[7]
        let c01 = a[5] * a[6] - a[3] * a[8]
        let c02 = a[3] * a[7] - a[4] * a[6]
        let determinant = a[0] * c00 + a[1] * c01 + a[2] * c02
        let d = abs(determinant) < 1e-15 ? 1e-15 : determinant
        return Homography(m: [
            c00 / d, (a[2] * a[7] - a[1] * a[8]) / d, (a[1] * a[5] - a[2] * a[4]) / d,
            c01 / d, (a[0] * a[8] - a[2] * a[6]) / d, (a[2] * a[3] - a[0] * a[5]) / d,
            c02 / d, (a[1] * a[6] - a[0] * a[7]) / d, (a[0] * a[4] - a[1] * a[3]) / d
        ])
    }

    /// Maps the unit square (0,0)(1,0)(1,1)(0,1) onto `quad` in that order.
    static func unitSquare(to quad: [(x: Double, y: Double)]) -> Homography {
        let (x0, y0) = quad[0]
        let (x1, y1) = quad[1]
        let (x2, y2) = quad[2]
        let (x3, y3) = quad[3]
        let sx = x0 - x1 + x2 - x3
        let sy = y0 - y1 + y2 - y3
        if abs(sx) < 1e-15 && abs(sy) < 1e-15 {
            return Homography(m: [x1 - x0, x3 - x0, x0, y1 - y0, y3 - y0, y0, 0, 0, 1])
        }
        let dx1 = x1 - x2
        let dx2 = x3 - x2
        let dy1 = y1 - y2
        let dy2 = y3 - y2
        let denominator = dx1 * dy2 - dx2 * dy1
        let g = (sx * dy2 - dx2 * sy) / denominator
        let h = (dx1 * sy - sx * dy1) / denominator
        return Homography(m: [
            x1 - x0 + g * x1, x3 - x0 + h * x3, x0,
            y1 - y0 + g * y1, y3 - y0 + h * y3, y0,
            g, h, 1
        ])
    }
}

extension FilmAdjustments {
    public var resolvedKeystoneVertical: Double {
        GeometryCorrection.clampedKeystone(keystoneVertical)
    }

    public var resolvedKeystoneHorizontal: Double {
        GeometryCorrection.clampedKeystone(keystoneHorizontal)
    }

    /// The full geometric correction for an oriented frame of `aspect`.
    public func geometryCorrection(aspect: Double) -> GeometryCorrection {
        GeometryCorrection(
            aspect: aspect,
            straightenDegrees: resolvedStraightenDegrees,
            keystoneVertical: resolvedKeystoneVertical,
            keystoneHorizontal: resolvedKeystoneHorizontal
        )
    }

    public var hasGeometryCorrection: Bool {
        resolvedStraightenDegrees != 0 || resolvedKeystoneVertical != 0 || resolvedKeystoneHorizontal != 0
    }
}
