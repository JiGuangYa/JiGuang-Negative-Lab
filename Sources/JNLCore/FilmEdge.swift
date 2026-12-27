import Foundation

/// The single control that replaces the old sprocket toggle.
/// `nil` keeps the pre-edge libraries source-compatible.
public enum FilmEdgeChoice: String, Codable, Hashable, CaseIterable, Sendable {
    case none
    case own
    case roll
}

/// Renderers receive the roll snapshot through a task-local value so every
/// output path can share one request without storing roll metadata on each
/// photo.  The store sets it around a single engine operation.
public enum FilmEdgeRenderContext {
    @TaskLocal public static var source: FilmEdgeSourceSnapshot?
}

public enum FilmEdgeMeasurementPhase: String, Codable, Equatable, Sendable {
    case idle
    case measuring
    case ready
    case refused
    case cancelled
}

public struct FilmEdgeMeasurementStatus: Codable, Equatable, Sendable {
    public var phase: FilmEdgeMeasurementPhase
    public var progress: Double
    public var reason: String?
    public var warning: String?

    public init(phase: FilmEdgeMeasurementPhase = .idle, progress: Double = 0,
                reason: String? = nil, warning: String? = nil) {
        self.phase = phase
        self.progress = min(1, max(0, progress))
        self.reason = reason
        self.warning = warning
    }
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
    /// Compact rounded-hole outlines avoid a large raster in library JSON.
    public let holes: [FilmEdgeHole]

    public init(size: FilmEdgePixelSize, values: Data = Data(), holes: [FilmEdgeHole] = []) {
        self.size = size
        self.values = values
        self.holes = holes
    }

    private enum CodingKeys: String, CodingKey { case size, values, holes }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        size = try container.decode(FilmEdgePixelSize.self, forKey: .size)
        values = try container.decodeIfPresent(Data.self, forKey: .values) ?? Data()
        holes = try container.decodeIfPresent([FilmEdgeHole].self, forKey: .holes) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(size, forKey: .size)
        try container.encode(holes, forKey: .holes)
        if holes.isEmpty { try container.encode(values, forKey: .values) }
    }

    public var isValid: Bool {
        size.isValid && ((size.width <= 512 && size.height <= 512 && values.count == size.width * size.height)
            || (!holes.isEmpty && holes.allSatisfy(\.isValid)))
    }

    public func coverage(x: Int, y: Int) -> Double {
        guard isValid else { return 0 }
        if values.count != size.width * size.height {
            let point = NormalizedPoint(x: Double(x) / Double(size.width), y: Double(y) / Double(size.height))
            return holes.map { $0.coverage(at: point) }.max() ?? 0
        }
        let px = min(size.width - 1, max(0, x))
        let py = min(size.height - 1, max(0, y))
        return Double(values[py * size.width + px]) / 255
    }

    public func coverage(at point: NormalizedPoint, feather: Double = 0) -> Double {
        guard !holes.isEmpty else {
            return coverage(
                x: Int((point.x * Double(size.width)).rounded()),
                y: Int((point.y * Double(size.height)).rounded())
            )
        }
        return holes.map { $0.coverage(at: point, featherPixels: feather) }.max() ?? 0
    }

    /// Builds the edge coverage once for a destination canvas. Every traced
    /// contour is restricted to its transformed bounding box, so a pixel is
    /// never tested against all holes. The returned values are row-major with
    /// a top-left row order, matching `LinearImage`.
    public func coverageMask(
        outputSize: FilmEdgePixelSize,
        orientation: FilmEdgeOrientation = .init(),
        featherPixels: Double = 1.5
    ) -> [Float] {
        guard outputSize.isValid, isValid else { return [] }
        if holes.isEmpty {
            var result = [Float](repeating: 0, count: outputSize.width * outputSize.height)
            for y in 0..<outputSize.height {
                for x in 0..<outputSize.width {
                    let p = NormalizedPoint(
                        x: (Double(x) + 0.5) / Double(outputSize.width),
                        y: (Double(outputSize.height - y) - 0.5) / Double(outputSize.height)
                    )
                    result[y * outputSize.width + x] = Float(coverage(at: p, feather: featherPixels))
                }
            }
            return result
        }
        var result = [Float](repeating: 0, count: outputSize.width * outputSize.height)
        for hole in holes {
            guard hole.isValid, hole.contour.count >= 3 else { continue }
            let transformed = hole.contour.map { $0.oriented(
                quarterTurns: orientation.quarterTurns,
                horizontallyFlipped: orientation.horizontallyMirrored
            ) }
            let minX = max(0, Int(floor(transformed.map(\.x).min()! * Double(outputSize.width) - featherPixels - 1)))
            let maxX = min(outputSize.width - 1, Int(ceil(transformed.map(\.x).max()! * Double(outputSize.width) + featherPixels + 1)))
            let minY = max(0, Int(floor((1 - transformed.map(\.y).max()!) * Double(outputSize.height) - featherPixels - 1)))
            let maxY = min(outputSize.height - 1, Int(ceil((1 - transformed.map(\.y).min()!) * Double(outputSize.height) + featherPixels + 1)))
            guard minX <= maxX, minY <= maxY else { continue }
            for y in minY...maxY {
                for x in minX...maxX {
                    let point = NormalizedPoint(
                        x: (Double(x) + 0.5) / Double(outputSize.width),
                        y: (Double(outputSize.height - y) - 0.5) / Double(outputSize.height)
                    )
                    let source = orientation.inversePoint(point)
                    let value = hole.coverage(at: source, featherPixels: featherPixels)
                    let index = y * outputSize.width + x
                    if value > Double(result[index]) { result[index] = Float(value) }
                }
            }
        }
        return result
    }
}

public struct FilmEdgeHole: Codable, Equatable, Hashable, Sendable {
    /// A clockwise or counter-clockwise contour in normalized bottom-left
    /// coordinates. Points are measured from the source scan, not generated
    /// from a rounded-rectangle model.
    public let contour: [NormalizedPoint]
    public let bounds: NormalizedRect
    public let pixelSize: FilmEdgePixelSize?

    public var points: [NormalizedPoint] { contour }
    public var center: NormalizedPoint {
        .init(x: bounds.x + bounds.width / 2, y: bounds.y + bounds.height / 2)
    }
    public var width: Double { bounds.width }
    public var height: Double { bounds.height }
    /// Kept as a source-compatibility view for old callers. New contours do
    /// not have a single radius.
    public var cornerRadiusPixels: Double { 0 }

    public init(
        contour: [NormalizedPoint], bounds: NormalizedRect? = nil,
        pixelSize: FilmEdgePixelSize? = nil
    ) {
        let finite = contour.filter { $0.x.isFinite && $0.y.isFinite }
        func rounded(_ value: Double) -> Double { (value * 1_000_000).rounded() / 1_000_000 }
        let normalized = finite.map { NormalizedPoint(x: rounded($0.x), y: rounded($0.y)) }
        self.contour = normalized
        if let bounds {
            self.bounds = .init(x: rounded(bounds.x), y: rounded(bounds.y), width: rounded(bounds.width), height: rounded(bounds.height))
        }
        else if normalized.isEmpty { self.bounds = .init(x: 0, y: 0, width: 0, height: 0) }
        else {
            let xs = normalized.map(\.x), ys = normalized.map(\.y)
            self.bounds = .init(
                x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!
            )
        }
        self.pixelSize = pixelSize
    }

    public init(
        points: [NormalizedPoint], bounds: NormalizedRect? = nil,
        pixelSize: FilmEdgePixelSize? = nil
    ) {
        self.init(contour: points, bounds: bounds, pixelSize: pixelSize)
    }

    /// Compatibility initializer for pre-contour snapshots. It creates a
    /// polygon only for old data; detected holes always use `contour:`.
    public init(
        center: NormalizedPoint, width: Double, height: Double,
        cornerRadiusPixels: Double = 0, pixelSize: FilmEdgePixelSize? = nil
    ) {
        let size = pixelSize ?? .init(width: 1_000, height: 1_000)
        let radius = min(cornerRadiusPixels / max(Double(size.width), Double(size.height)), min(width, height) / 2)
        let left = center.x - width / 2, right = center.x + width / 2
        let bottom = center.y - height / 2, top = center.y + height / 2
        if radius <= 0 {
            self.init(contour: [
                .init(x: left, y: bottom), .init(x: right, y: bottom),
                .init(x: right, y: top), .init(x: left, y: top)
            ], pixelSize: pixelSize)
            return
        }
        let steps = 8
        var polygon: [NormalizedPoint] = []
        for (cx, cy, start) in [(right - radius, bottom + radius, -Double.pi / 2), (right - radius, top - radius, 0.0),
                                (left + radius, top - radius, Double.pi / 2), (left + radius, bottom + radius, Double.pi)] {
            for i in 0...steps {
                let a = start + Double(i) * (Double.pi / 2) / Double(steps)
                polygon.append(.init(x: cx + radius * cos(a), y: cy + radius * sin(a)))
            }
        }
        self.init(contour: polygon, pixelSize: pixelSize)
    }

    public var isValid: Bool {
        contour.count >= 3 && width > 0 && height > 0 && width <= 1 && height <= 1
            && contour.allSatisfy { $0.x.isFinite && $0.y.isFinite }
    }

    /// Coverage of the traced contour. The signed distance is evaluated only
    /// against this hole's edges, and feathering is expressed in destination
    /// pixels by the caller.
    public func coverage(at point: NormalizedPoint, featherPixels: Double = 0) -> Double {
        guard isValid, bounds.x - 0.001...bounds.maxX + 0.001 ~= point.x,
              bounds.y - 0.001...bounds.maxY + 0.001 ~= point.y else { return 0 }
        let size = pixelSize ?? .init(width: 1_000, height: 1_000)
        let sx = Double(size.width), sy = Double(size.height)
        var inside = false
        var distance = Double.greatestFiniteMagnitude
        for index in contour.indices {
            let a = contour[index], b = contour[(index + 1) % contour.count]
            let dy = b.y - a.y
            if ((a.y > point.y) != (b.y > point.y)) &&
                point.x < (b.x - a.x) * (point.y - a.y) / (abs(dy) < 1e-15 ? 1e-15 : dy) + a.x { inside.toggle() }
            let ax = a.x * sx, ay = a.y * sy, bx = b.x * sx, by = b.y * sy
            let px = point.x * sx, py = point.y * sy, dx = bx - ax, dyPixels = by - ay
            let t = min(1, max(0, ((px - ax) * dx + (py - ay) * dyPixels) / max(1e-15, dx * dx + dyPixels * dyPixels)))
            distance = min(distance, hypot(px - (ax + t * dx), py - (ay + t * dyPixels)))
        }
        let signedDistance = (inside ? 1 : -1) * distance
        guard featherPixels > 0 else { return inside ? 1 : 0 }
        let t = min(1, max(0, 0.5 + signedDistance / featherPixels))
        return t * t * (3 - 2 * t)
    }

    private enum CodingKeys: String, CodingKey { case contour, points, bounds, pixelSize, center, width, height, cornerRadiusPixels }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let size = try container.decodeIfPresent(FilmEdgePixelSize.self, forKey: .pixelSize)
        let decodedContour = try container.decodeIfPresent([NormalizedPoint].self, forKey: .contour)
            ?? container.decodeIfPresent([NormalizedPoint].self, forKey: .points)
        if let points = decodedContour {
            self.init(contour: points, bounds: try container.decodeIfPresent(NormalizedRect.self, forKey: .bounds), pixelSize: size)
        } else {
            self.init(
                center: try container.decode(NormalizedPoint.self, forKey: .center),
                width: try container.decode(Double.self, forKey: .width),
                height: try container.decode(Double.self, forKey: .height),
                cornerRadiusPixels: try container.decodeIfPresent(Double.self, forKey: .cornerRadiusPixels) ?? 0,
                pixelSize: size
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        func rounded(_ value: Double) -> Double { (value * 1_000_000).rounded() / 1_000_000 }
        let points = contour.map { NormalizedPoint(x: rounded($0.x), y: rounded($0.y)) }
        let box = NormalizedRect(x: rounded(bounds.x), y: rounded(bounds.y), width: rounded(bounds.width), height: rounded(bounds.height))
        try container.encode(points, forKey: .contour)
        try container.encode(box, forKey: .bounds)
        try container.encodeIfPresent(pixelSize, forKey: .pixelSize)
    }
}

public struct FilmEdgeOutline: Codable, Equatable, Hashable, Sendable {
    public let holes: [FilmEdgeHole]
    public let frameCorners: [NormalizedPoint]
    /// The measured picture boundary. `nil` means the detector could not
    /// separate the frame edge from a dark picture and the four corners are
    /// deliberately used as the fallback.
    public let frameContour: [NormalizedPoint]?
    public let frameContourWasFallback: Bool

    public init(
        holes: [FilmEdgeHole], frameCorners: [NormalizedPoint],
        frameContour: [NormalizedPoint]? = nil, frameContourWasFallback: Bool = true
    ) {
        self.holes = holes
        self.frameCorners = frameCorners
        self.frameContour = frameContour
        self.frameContourWasFallback = frameContourWasFallback
    }
}

/// The one public entry point for the shared hole test. T7 can replace the
/// luminance classifier inside `FilmPerforations.find` without changing either
/// renderer or the picker.
public enum FilmEdgeDetector {
    /// Detection is deliberately refused for a thumbnail. Roll snapshots must
    /// come from a real decode whose long edge has at least 3000 pixels. Small
    /// synthetic rasters can opt out explicitly in tests.
    public static func outlines(
        rgba: [Float], width: Int, height: Int, aperture: NormalizedRect,
        minimumLongEdge: Int = 3_000
    ) -> FilmEdgeOutline? {
        guard max(width, height) >= minimumLongEdge else { return nil }
        guard let film = FilmPerforations.find(
            rgba: rgba, width: width, height: height, includeOutlines: true, aperture: aperture
        ), !film.outlines.isEmpty else {
            return nil
        }
        let frame = aperture
        return FilmEdgeOutline(
            holes: film.outlines,
            frameCorners: [
                .init(x: frame.x, y: frame.y), .init(x: frame.maxX, y: frame.y),
                .init(x: frame.maxX, y: frame.maxY), .init(x: frame.x, y: frame.maxY)
            ], frameContour: film.frameContour, frameContourWasFallback: film.frameContour == nil
        )
    }

    /// Reasons a roll-edge source cannot be accepted.  The values are stable
    /// so the bridge can expose them without having to translate a Swift
    /// error on either platform.
    public enum SourceFailure: String, Codable, Equatable, Hashable, Sendable, Error {
        case insufficientResolution
        case slide
        case not35mmFullFrame
        case outsideRoll
        case noWholeHolesOnBothSides
        case noBelievableAperture
    }

    public struct SourceMeasurement: Codable, Equatable, Hashable, Sendable {
        public let snapshot: FilmEdgeSourceSnapshot
        public let reliable: Bool
        /// Median distance between the saved aperture and the traced frame,
        /// in source pixels.  A nil value means the four aperture corners were
        /// used as the deliberate fallback.
        public let frameErrorPixels: Double?
        public let searchBandPixels: Double

        public init(snapshot: FilmEdgeSourceSnapshot, reliable: Bool,
                    frameErrorPixels: Double? = nil, searchBandPixels: Double = 11) {
            self.snapshot = snapshot
            self.reliable = reliable
            self.frameErrorPixels = frameErrorPixels
            self.searchBandPixels = searchBandPixels
        }
    }

    /// Measures a real, full-frame roll source from a linear RGBA decode.  It
    /// intentionally has no file or actor dependencies so both render engines
    /// run exactly the same acceptance rules.
    public static func measureSource(
        rgba: [Float], width: Int, height: Int, aperture: NormalizedRect,
        assetID: UUID, fingerprint: String, isSlide: Bool = false,
        is35mmFullFrame: Bool = true, isInsideRoll: Bool = true,
        minimumLongEdge: Int = 3_000
    ) throws -> SourceMeasurement {
        guard max(width, height) >= minimumLongEdge else { throw SourceFailure.insufficientResolution }
        guard !isSlide else { throw SourceFailure.slide }
        guard is35mmFullFrame else { throw SourceFailure.not35mmFullFrame }
        guard isInsideRoll else { throw SourceFailure.outsideRoll }
        let frame = aperture.clamped()
        // Normalized width and height are fractions of different pixel axes.
        // Compare their pixel extents, otherwise a 3:2 frame in a 6048×4024
        // scan can be mistaken for a square opening.
        let frameAspect = max(
            frame.width * Double(width) / max(frame.height * Double(height), 0.000_001),
            frame.height * Double(height) / max(frame.width * Double(width), 0.000_001)
        )
        guard frame.width >= 0.25, frame.height >= 0.25, frame.width <= 0.98, frame.height <= 0.98,
              frameAspect > 1.15, frameAspect < 1.85 else {
            throw SourceFailure.noBelievableAperture
        }
        guard let outline = outlines(rgba: rgba, width: width, height: height,
                                     aperture: frame, minimumLongEdge: minimumLongEdge),
              outline.holes.count >= 4 else {
            throw SourceFailure.noWholeHolesOnBothSides
        }
        let outside = outline.holes.map(\.center)
        let horizontal = outside.filter { $0.y < frame.y || $0.y > frame.maxY }.count
        let vertical = outside.filter { $0.x < frame.x || $0.x > frame.maxX }.count
        guard horizontal >= 2 || vertical >= 2 else { throw SourceFailure.noWholeHolesOnBothSides }
        let corners = outline.frameCorners
        let snapshot = FilmEdgeSourceSnapshot(
            assetID: assetID, fingerprint: fingerprint, corners: corners,
            sourceSize: .init(width: width, height: height),
            matte: .init(size: .init(width: width, height: height), holes: outline.holes),
            frameContour: outline.frameContour,
            frameContourWasFallback: outline.frameContourWasFallback
        )
        let error = outline.frameContour.map { contour in
            let points = contour.map { p in
                min(
                    min(abs(p.x - frame.x), abs(p.x - frame.maxX)) * Double(width),
                    min(abs(p.y - frame.y), abs(p.y - frame.maxY)) * Double(height)
                )
            }
            return points.sorted()[points.count / 2]
        }
        return SourceMeasurement(snapshot: snapshot, reliable: !outline.frameContourWasFallback,
                                 frameErrorPixels: error, searchBandPixels: 11)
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
    /// A traced picture boundary when it was reliable. The fallback status is
    /// persisted so an export can explain why a quadrilateral was used.
    public var frameContour: [NormalizedPoint]?
    public var frameContourWasFallback: Bool

    public init(
        assetID: UUID,
        fingerprint: String,
        corners: [NormalizedPoint],
        sourceSize: FilmEdgePixelSize,
        matte: FilmEdgeMatte? = nil,
        frameContour: [NormalizedPoint]? = nil,
        frameContourWasFallback: Bool = true
    ) {
        self.assetID = assetID
        self.fingerprint = fingerprint
        self.corners = corners
        self.sourceSize = sourceSize
        self.matte = matte
        self.frameContour = frameContour
        self.frameContourWasFallback = frameContourWasFallback
    }

    private enum CodingKeys: String, CodingKey {
        case assetID, fingerprint, corners, sourceSize, matte, frameContour, frameContourWasFallback
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        assetID = try values.decode(UUID.self, forKey: .assetID)
        fingerprint = try values.decode(String.self, forKey: .fingerprint)
        corners = try values.decode([NormalizedPoint].self, forKey: .corners)
        sourceSize = try values.decode(FilmEdgePixelSize.self, forKey: .sourceSize)
        matte = try values.decodeIfPresent(FilmEdgeMatte.self, forKey: .matte)
        frameContour = try values.decodeIfPresent([NormalizedPoint].self, forKey: .frameContour)
        frameContourWasFallback = try values.decodeIfPresent(Bool.self, forKey: .frameContourWasFallback)
            ?? (frameContour == nil)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        func rounded(_ value: Double) -> Double { (value * 1_000_000).rounded() / 1_000_000 }
        try values.encode(assetID, forKey: .assetID)
        try values.encode(fingerprint, forKey: .fingerprint)
        let roundedCorners: [NormalizedPoint] = corners.map { NormalizedPoint(x: rounded($0.x), y: rounded($0.y)) }
        try values.encode(roundedCorners, forKey: .corners)
        try values.encode(sourceSize, forKey: .sourceSize)
        try values.encodeIfPresent(matte, forKey: .matte)
        let roundedFrame: [NormalizedPoint]? = frameContour?.map { NormalizedPoint(x: rounded($0.x), y: rounded($0.y)) }
        try values.encodeIfPresent(roundedFrame, forKey: .frameContour)
        try values.encode(frameContourWasFallback, forKey: .frameContourWasFallback)
    }

    public var isValid: Bool {
        sourceSize.isValid && corners.count == 4 && corners.allSatisfy { point in
            point.x.isFinite && point.y.isFinite
        } && (frameContour != nil || frameContourWasFallback)
            && (frameContour == nil || (frameContour!.count >= 3 && frameContour!.allSatisfy { $0.x.isFinite && $0.y.isFinite }))
            && (matte == nil || matte?.isValid == true)
    }

    /// Roll metadata is deliberately small enough to travel in a library
    /// package and a clipboard copy.  This estimate is conservative and does
    /// not require encoding on a render thread.
    public var isWithinStorageBudget: Bool {
        let contourPoints = matte?.holes.reduce(0) { $0 + $1.contour.count } ?? 0
        guard contourPoints <= 2_400, (matte?.values.count ?? 0) <= 30_000 else { return false }
        return (try? JSONEncoder().encode(self).count).map { $0 <= 30 * 1024 } ?? false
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
        let left = Self.pixelDistance(corners[0], corners[3], edgeSize)
        let right = Self.pixelDistance(corners[1], corners[2], edgeSize)
        let bottom = Self.pixelDistance(corners[0], corners[1], edgeSize)
        let top = Self.pixelDistance(corners[3], corners[2], edgeSize)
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
        let openingWidth = (bottom + top) * 0.5
        let openingHeight = (left + right) * 0.5
        let scale = max(Double(pictureSize.width) / max(openingWidth, 1), Double(pictureSize.height) / max(openingHeight, 1))
        let scaled = FilmEdgePixelSize(
            width: max(1, Int((Double(edgeSize.width) * scale).rounded())),
            height: max(1, Int((Double(edgeSize.height) * scale).rounded()))
        )
        outputSize = edgeOrientation.quarterTurns % 2 == 0
            ? scaled : FilmEdgePixelSize(width: scaled.height, height: scaled.width)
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

    private static func pixelDistance(_ a: NormalizedPoint, _ b: NormalizedPoint, _ size: FilmEdgePixelSize) -> Double {
        hypot((a.x - b.x) * Double(size.width), (a.y - b.y) * Double(size.height))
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

