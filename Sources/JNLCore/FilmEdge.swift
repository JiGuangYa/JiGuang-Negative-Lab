import Foundation

/// The single control that replaces the old sprocket toggle.
/// `nil` keeps the pre-edge libraries source-compatible.
public enum FilmEdgeChoice: String, Codable, Hashable, CaseIterable, Sendable {
    case none
    case own
    case roll
}

/// A quarter-turn followed by an optional horizontal mirror in the displayed
/// image. Both renderers use this same source-to-output convention.
public struct FilmEdgeOrientation: Equatable, Hashable, Sendable {
    public let quarterTurns: Int
    public let horizontallyMirrored: Bool

    public init(quarterTurns: Int = 0, horizontallyMirrored: Bool = false) {
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.horizontallyMirrored = horizontallyMirrored
    }

    public func outputSize(for source: FilmEdgePixelSize) -> FilmEdgePixelSize {
        quarterTurns % 2 == 0 ? source : FilmEdgePixelSize(width: source.height, height: source.width)
    }

    public func outputPoint(for sourcePoint: (x: Double, y: Double)) -> (x: Double, y: Double) {
        let point = NormalizedPoint(x: sourcePoint.x, y: sourcePoint.y)
        let turned = point.oriented(quarterTurns: quarterTurns, horizontallyFlipped: horizontallyMirrored)
        return (turned.x, turned.y)
    }

    public func sourcePoint(for outputPoint: (x: Double, y: Double)) -> (x: Double, y: Double) {
        let point = NormalizedPoint(x: outputPoint.x, y: outputPoint.y)
        let source = inversePoint(point)
        return (source.x, source.y)
    }

    func inversePoint(_ point: NormalizedPoint) -> NormalizedPoint {
        point.unoriented(quarterTurns: quarterTurns, horizontallyFlipped: horizontallyMirrored)
    }
}

public struct FilmEdgePixelSize: Codable, Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var isValid: Bool { width > 0 && height > 0 }
    public var aspect: Double { height > 0 ? Double(width) / Double(height) : 1 }
}

/// A small cached matte for an edge source. Values are coverage from film
/// (0) to bare light in a hole (255). It is deliberately independent of the
/// source photo's colour so an offline source can still render the same
/// two-tone edge with the target photo's border tone.
public struct FilmEdgeMatte: Codable, Equatable, Hashable, Sendable {
    public let size: FilmEdgePixelSize
    public let values: Data

    public init(size: FilmEdgePixelSize, values: Data) {
        self.size = size
        self.values = values
    }

    public var isValid: Bool {
        size.isValid && size.width <= 512 && size.height <= 512
            && values.count == size.width * size.height
    }

    public func coverage(x: Int, y: Int) -> Double {
        guard isValid else { return 0 }
        let px = min(size.width - 1, max(0, x))
        let py = min(size.height - 1, max(0, y))
        return Double(values[py * size.width + px]) / 255
    }
}

/// The roll-level reference needed to reproduce a selected edge. The source
/// ID and fingerprint make a changed or missing source visible to the caller.
/// Four corners are bottom-left, bottom-right, top-right, top-left in source
/// coordinates. A small cached matte keeps the two-tone edge available while
/// the original scan is offline.
public struct FilmEdgeSourceSnapshot: Codable, Equatable, Hashable, Sendable {
    public let assetID: UUID
    public var fingerprint: String
    public var corners: [NormalizedPoint]
    public var sourceSize: FilmEdgePixelSize
    public var matte: FilmEdgeMatte?

    public init(
        assetID: UUID,
        fingerprint: String,
        corners: [NormalizedPoint],
        sourceSize: FilmEdgePixelSize,
        matte: FilmEdgeMatte? = nil
    ) {
        self.assetID = assetID
        self.fingerprint = fingerprint
        self.corners = corners
        self.sourceSize = sourceSize
        self.matte = matte
    }

    public var isValid: Bool {
        sourceSize.isValid && corners.count == 4 && corners.allSatisfy { point in
            point.x.isFinite && point.y.isFinite
        } && (matte == nil || matte?.isValid == true)
    }
}

/// The shared pixel geometry used by portable and Core Image renderers.
/// Coordinates use a bottom-left origin. The corners may be tilted, so the
/// opening is a bilinear quadrilateral instead of an axis-aligned rectangle.
public struct FilmEdgeGeometry: Equatable, Hashable, Sendable {
    public let edgeSize: FilmEdgePixelSize
    public let pictureSize: FilmEdgePixelSize
    public let corners: [NormalizedPoint]
    public let edgeOrientation: FilmEdgeOrientation
    public let pictureOrientation: FilmEdgeOrientation
    public let outputSize: FilmEdgePixelSize
    /// Fraction of the opening by which the picture overlaps the edge. This
    /// hides a filtered seam without making a visible black line.
    public let overlap: Double
    /// Crop in the picture after its orientation, before mapping to the opening.
    public let pictureCrop: NormalizedRect

    public init(
        edgeSize: FilmEdgePixelSize,
        corners: [NormalizedPoint],
        pictureSize: FilmEdgePixelSize,
        edgeOrientation: FilmEdgeOrientation = .init(),
        pictureOrientation: FilmEdgeOrientation = .init(),
        overlap: Double = 0.0025
    ) throws {
        guard edgeSize.isValid, pictureSize.isValid, corners.count == 4,
            corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
            overlap.isFinite, overlap >= 0, overlap <= 0.02 else { throw FilmEdgeGeometryError.invalid }
        self.edgeSize = edgeSize
        self.pictureSize = pictureSize
        self.corners = corners
        self.edgeOrientation = edgeOrientation
        self.pictureOrientation = pictureOrientation
        self.overlap = overlap
        outputSize = edgeOrientation.quarterTurns % 2 == 0
            ? edgeSize : FilmEdgePixelSize(width: edgeSize.height, height: edgeSize.width)

        let left = Self.distance(corners[0], corners[3])
        let right = Self.distance(corners[1], corners[2])
        let bottom = Self.distance(corners[0], corners[1])
        let top = Self.distance(corners[3], corners[2])
        let openingAspect = ((bottom + top) * 0.5) / max(0.000_001, (left + right) * 0.5)
        let turns = pictureOrientation.quarterTurns
        let orientedAspect = turns % 2 == 0 ? pictureSize.aspect : 1 / pictureSize.aspect
        if orientedAspect > openingAspect {
            let visible = openingAspect / orientedAspect
            pictureCrop = NormalizedRect(x: (1 - visible) / 2, y: 0, width: visible, height: 1)
        } else {
            let visible = orientedAspect / openingAspect
            pictureCrop = NormalizedRect(x: 0, y: (1 - visible) / 2, width: 1, height: visible)
        }
    }

    public func source(forOutputPixelX x: Int, yTopFirst y: Int) -> FilmEdgeGeometrySource {
        let outputUnit = NormalizedPoint(
            x: (Double(x) + 0.5) / Double(outputSize.width),
            y: (Double(outputSize.height - 1 - y) + 0.5) / Double(outputSize.height)
        )
        let edgeUnit = edgeOrientation.inversePoint(outputUnit)
        let edgePoint = NormalizedPoint(x: edgeUnit.x, y: edgeUnit.y)
        guard let uv = inverseBilinear(edgePoint),
              uv.x >= -overlap, uv.x <= 1 + overlap, uv.y >= -overlap, uv.y <= 1 + overlap else {
            return .edge(edgePoint)
        }
        let cropped = NormalizedPoint(
            x: pictureCrop.x + uv.x * pictureCrop.width,
            y: pictureCrop.y + uv.y * pictureCrop.height
        )
        return .picture(pictureOrientation.inversePoint(cropped))
    }

    private func inverseBilinear(_ point: NormalizedPoint) -> NormalizedPoint? {
        var u = 0.5, v = 0.5
        for _ in 0..<10 {
            let p = bilinear(u, v)
            let duLeft = corners[1] * (1 - v)
            let duRight = corners[2] * v
            let duBottom = corners[0] * (1 - v)
            let duTop = corners[3] * v
            let du = duLeft + duRight - duBottom - duTop
            let dvLeft = corners[3] * (1 - u)
            let dvRight = corners[2] * u
            let dvBottom = corners[0] * (1 - u)
            let dvTop = corners[1] * u
            let dv = dvLeft + dvRight - dvBottom - dvTop
            let det = du.x * dv.y - du.y * dv.x
            guard abs(det) > 1e-12 else { return nil }
            let dx = p.x - point.x, dy = p.y - point.y
            let stepU = (dx * dv.y - dy * dv.x) / det
            let stepV = (du.x * dy - du.y * dx) / det
            u -= stepU
            v -= stepV
            if abs(stepU) + abs(stepV) < 1e-9 { break }
        }
        return NormalizedPoint(x: u, y: v)
    }

    private func bilinear(_ u: Double, _ v: Double) -> NormalizedPoint {
        corners[0] * ((1 - u) * (1 - v))
            + corners[1] * (u * (1 - v))
            + corners[2] * (u * v)
            + corners[3] * ((1 - u) * v)
    }

    private static func distance(_ a: NormalizedPoint, _ b: NormalizedPoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }
}

public enum FilmEdgeGeometrySource: Equatable, Hashable, Sendable {
    case edge(NormalizedPoint)
    case picture(NormalizedPoint)

    public var isPicture: Bool {
        if case .picture = self { return true }
        return false
    }
}

public enum FilmEdgeGeometryError: Error, Equatable, Sendable {
    case invalid
}

private extension NormalizedPoint {
    static func + (lhs: Self, rhs: Self) -> Self { .init(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }
    static func - (lhs: Self, rhs: Self) -> Self { .init(x: lhs.x - rhs.x, y: lhs.y - rhs.y) }
    static func * (lhs: Self, rhs: Double) -> Self { .init(x: lhs.x * rhs, y: lhs.y * rhs) }
}

