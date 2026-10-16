import Foundation

/// Arbitrary-angle straightening for scans photographed slightly tilted.
///
/// Straightening is the last geometric step of a render: the oriented image
/// (after quarter turns and flip) rotates about its center and is cropped to
/// the largest centered rectangle of the same aspect ratio that contains no
/// empty corners. Positive angles rotate clockwise on screen, as in common
/// photo editors.
public enum StraightenGeometry {
    public static let maximumDegrees = 45.0

    /// A finite angle limited to ±`maximumDegrees`; nil and non-finite are 0.
    public static func clampedDegrees(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 0 }
        return min(maximumDegrees, max(-maximumDegrees, value))
    }

    /// Linear scale of the centered same-aspect crop that fits inside an image
    /// of `aspect` (width / height) rotated by `degrees`. 1 means no crop.
    public static func cropScale(aspect: Double, degrees: Double) -> Double {
        let angle = clampedDegrees(degrees) * .pi / 180
        guard angle != 0 else { return 1 }
        let safeAspect = aspect.isFinite && aspect > 0 ? aspect : 1
        let cosine = abs(cos(angle))
        let sine = abs(sin(angle))
        let widthLimit = 1 / (cosine + sine / safeAspect)
        let heightLimit = 1 / (safeAspect * sine + cosine)
        return max(0.01, min(1, widthLimit, heightLimit))
    }

    /// Angle that makes a line drawn on the straightened display level (or
    /// plumb, when it is closer to vertical), given the angle already applied.
    /// `dx`/`dy` are the line's on-screen extent with y pointing down.
    public static func levelingDegrees(currentDegrees: Double, dx: Double, dy: Double) -> Double? {
        guard dx.isFinite, dy.isFinite, hypot(dx, dy) > 0 else { return nil }
        let correction: Double
        if abs(dx) >= abs(dy) {
            correction = -atan(dy / dx) * 180 / .pi
        } else {
            correction = atan(dx / dy) * 180 / .pi
        }
        return clampedDegrees(clampedDegrees(currentDegrees) + correction)
    }
}

extension FilmAdjustments {
    /// The straightening angle actually rendered.
    public var resolvedStraightenDegrees: Double {
        StraightenGeometry.clampedDegrees(straightenDegrees)
    }
}
