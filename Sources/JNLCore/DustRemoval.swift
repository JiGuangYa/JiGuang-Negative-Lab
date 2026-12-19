import Foundation

/// How a heal spot replaces the target.
public enum HealSpotMode: String, CaseIterable, Codable, Hashable, Sendable {
    /// Copies texture from the source and matches its tone and colour to the
    /// target's surroundings (dust, scratches).
    case heal
    /// Copies the source unchanged.
    case clone
}

/// Who placed a heal spot. Detected spots can be reviewed and cleared as a
/// group without touching the ones placed by hand.
public enum HealSpotOrigin: String, Codable, Hashable, Sendable {
    case manual
    /// Visible-light detection on the negative.
    case automatic
    /// Detection from a scanner's infrared dust channel (ICE-style).
    case infrared

    public var isDetected: Bool { self != .manual }
}

/// A non-destructive dust or scratch repair on one frame.
///
/// Spots live in source coordinates (bottom-left origin, like radial masks)
/// and are healed on the linear scan before inversion, so they follow
/// rotation, flip, straightening, keystone and crop automatically. They are
/// per-frame: never part of presets or the standard paste groups.
public struct HealSpot: Codable, Hashable, Identifiable, Sendable {
    public static let maximumCount = 800
    public static let maximumPathPoints = 256
    /// Radius limits as a fraction of the shorter source side.
    public static let minimumRadius = 0.000_8
    public static let maximumRadius = 0.15
    public static let defaultRadius = 0.012
    public static let defaultFeather = 0.35

    public var id: UUID
    /// One point is a spot; more points form a brush stroke along them.
    public var points: [NormalizedPoint]
    /// Brush radius as a fraction of the shorter source side, so a spot is
    /// round in pixels whatever the frame's proportions.
    public var radius: Double
    /// Where `points[0]` takes its replacement from; the rest of a stroke
    /// uses the same offset.
    public var source: NormalizedPoint
    /// The user chose the source; automatic re-picking leaves it alone.
    public var isSourceManual: Bool
    public var feather: Double
    public var opacity: Double
    public var mode: HealSpotMode
    public var origin: HealSpotOrigin
    public var isEnabled: Bool
    /// Older libraries only distinguished proposals by origin and visibility.
    public var isPendingReview: Bool?

    public var needsReview: Bool {
        origin == .automatic && !isEnabled && (isPendingReview ?? true)
    }

    public init(
        id: UUID = UUID(),
        points: [NormalizedPoint],
        radius: Double = HealSpot.defaultRadius,
        source: NormalizedPoint? = nil,
        isSourceManual: Bool = false,
        feather: Double = HealSpot.defaultFeather,
        opacity: Double = 1,
        mode: HealSpotMode = .heal,
        origin: HealSpotOrigin = .manual,
        isEnabled: Bool = true,
        isPendingReview: Bool? = nil
    ) {
        let cleaned = points
            .filter { $0.x.isFinite && $0.y.isFinite }
            .prefix(Self.maximumPathPoints)
            .map { $0.clamped() }
        let anchor = cleaned.first ?? .center
        self.id = id
        self.points = cleaned.isEmpty ? [anchor] : Array(cleaned)
        self.radius = Self.clampedRadius(radius)
        let proposedSource = source ?? anchor
        self.source = proposedSource.x.isFinite && proposedSource.y.isFinite
            ? proposedSource.clamped()
            : anchor
        self.isSourceManual = isSourceManual
        self.feather = min(1, max(0, feather.isFinite ? feather : Self.defaultFeather))
        self.opacity = min(1, max(0, opacity.isFinite ? opacity : 1))
        self.mode = mode
        self.origin = origin
        self.isEnabled = isEnabled
        self.isPendingReview = isPendingReview
    }

    private enum CodingKeys: String, CodingKey {
        case id, points, radius, source, isSourceManual, feather, opacity, mode, origin, isEnabled, isPendingReview
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            points: try values.decodeIfPresent([NormalizedPoint].self, forKey: .points) ?? [],
            radius: try values.decodeIfPresent(Double.self, forKey: .radius) ?? Self.defaultRadius,
            source: try values.decodeIfPresent(NormalizedPoint.self, forKey: .source),
            isSourceManual: try values.decodeIfPresent(Bool.self, forKey: .isSourceManual) ?? false,
            feather: try values.decodeIfPresent(Double.self, forKey: .feather) ?? Self.defaultFeather,
            opacity: try values.decodeIfPresent(Double.self, forKey: .opacity) ?? 1,
            mode: try values.decodeIfPresent(HealSpotMode.self, forKey: .mode) ?? .heal,
            origin: try values.decodeIfPresent(HealSpotOrigin.self, forKey: .origin) ?? .manual,
            isEnabled: try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
            isPendingReview: try values.decodeIfPresent(Bool.self, forKey: .isPendingReview)
        )
    }

    public static func clampedRadius(_ value: Double) -> Double {
        min(maximumRadius, max(minimumRadius, value.isFinite ? value : defaultRadius))
    }

    public var clamped: HealSpot {
        HealSpot(
            id: id,
            points: points,
            radius: radius,
            source: source,
            isSourceManual: isSourceManual,
            feather: feather,
            opacity: opacity,
            mode: mode,
            origin: origin,
            isEnabled: isEnabled,
            isPendingReview: isPendingReview
        )
    }

    public var anchor: NormalizedPoint { points.first ?? .center }
    public var isStroke: Bool { points.count > 1 }

    /// Source minus target, in normalized source units.
    public var sourceOffset: NormalizedPoint {
        NormalizedPoint(x: source.x - anchor.x, y: source.y - anchor.y)
    }

    /// Moves the target and its source together, staying inside the frame.
    public func moved(dx: Double, dy: Double) -> HealSpot {
        let all = points + [source]
        let minX = all.map(\.x).min() ?? 0
        let maxX = all.map(\.x).max() ?? 1
        let minY = all.map(\.y).min() ?? 0
        let maxY = all.map(\.y).max() ?? 1
        let safeDX = min(1 - maxX, max(-minX, dx.isFinite ? dx : 0))
        let safeDY = min(1 - maxY, max(-minY, dy.isFinite ? dy : 0))
        var copy = self
        copy.points = points.map { NormalizedPoint(x: $0.x + safeDX, y: $0.y + safeDY).clamped() }
        copy.source = NormalizedPoint(x: source.x + safeDX, y: source.y + safeDY).clamped()
        return copy
    }

    /// Geometry in pixels of an image `width` × `height` (bottom-left
    /// origin; pixel (i, j) covers i...i+1, j...j+1).
    public func pixelSpot(imageWidth width: Int, imageHeight height: Int) -> HealPixelSpot {
        let w = Double(max(1, width))
        let h = Double(max(1, height))
        let shortSide = min(w, h)
        let anchor = self.anchor
        return HealPixelSpot(
            path: points.map { PixelPoint(x: $0.x * w, y: $0.y * h) },
            radius: max(0.75, Self.clampedRadius(radius) * shortSide),
            offsetX: (source.x - anchor.x) * w,
            offsetY: (source.y - anchor.y) * h,
            feather: feather,
            opacity: opacity,
            mode: mode
        )
    }
}

public struct PixelPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Half-open integer pixel rectangle, bottom-left origin.
public struct PixelRect: Codable, Hashable, Sendable {
    public var minX: Int
    public var minY: Int
    public var maxX: Int
    public var maxY: Int

    public init(minX: Int, minY: Int, maxX: Int, maxY: Int) {
        self.minX = minX
        self.minY = minY
        self.maxX = max(minX, maxX)
        self.maxY = max(minY, maxY)
    }

    public var width: Int { maxX - minX }
    public var height: Int { maxY - minY }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func union(_ other: PixelRect) -> PixelRect {
        PixelRect(
            minX: Swift.min(minX, other.minX),
            minY: Swift.min(minY, other.minY),
            maxX: Swift.max(maxX, other.maxX),
            maxY: Swift.max(maxY, other.maxY)
        )
    }

    public func intersection(_ other: PixelRect) -> PixelRect {
        PixelRect(
            minX: Swift.max(minX, other.minX),
            minY: Swift.max(minY, other.minY),
            maxX: Swift.min(maxX, other.maxX),
            maxY: Swift.min(maxY, other.maxY)
        )
    }

    public func intersects(_ other: PixelRect) -> Bool {
        !intersection(other).isEmpty
    }

    public func contains(_ other: PixelRect) -> Bool {
        other.minX >= minX && other.minY >= minY && other.maxX <= maxX && other.maxY <= maxY
    }

    /// Smallest integer rect covering the continuous bounds.
    public static func covering(minX: Double, minY: Double, maxX: Double, maxY: Double) -> PixelRect {
        PixelRect(
            minX: Int(minX.rounded(.down)),
            minY: Int(minY.rounded(.down)),
            maxX: Int(maxX.rounded(.up)),
            maxY: Int(maxY.rounded(.up))
        )
    }
}

/// A heal spot in pixel units of one particular render.
public struct HealPixelSpot: Codable, Hashable, Sendable {
    public var path: [PixelPoint]
    public var radius: Double
    public var offsetX: Double
    public var offsetY: Double
    public var feather: Double
    public var opacity: Double
    public var mode: HealSpotMode

    public init(
        path: [PixelPoint],
        radius: Double,
        offsetX: Double = 0,
        offsetY: Double = 0,
        feather: Double = HealSpot.defaultFeather,
        opacity: Double = 1,
        mode: HealSpotMode = .heal
    ) {
        self.path = path.isEmpty ? [PixelPoint(x: 0, y: 0)] : path
        self.radius = max(0.5, radius.isFinite ? radius : 1)
        self.offsetX = offsetX.isFinite ? offsetX : 0
        self.offsetY = offsetY.isFinite ? offsetY : 0
        self.feather = min(1, max(0, feather.isFinite ? feather : HealSpot.defaultFeather))
        self.opacity = min(1, max(0, opacity.isFinite ? opacity : 1))
        self.mode = mode
    }

    /// Radius at which tone matching samples the clean surroundings.
    public var boundaryRadius: Double {
        radius + max(1.25, radius * 0.2)
    }

    /// Outer edge of the texture ring the source finder compares.
    var ringOuterRadius: Double {
        boundaryRadius + max(2, radius * 0.6)
    }

    /// Bounds of the target including the boundary samples.
    public var targetBounds: PixelRect {
        let margin = ringOuterRadius + 2
        let xs = path.map(\.x)
        let ys = path.map(\.y)
        return PixelRect.covering(
            minX: (xs.min() ?? 0) - margin,
            minY: (ys.min() ?? 0) - margin,
            maxX: (xs.max() ?? 0) + margin,
            maxY: (ys.max() ?? 0) + margin
        )
    }

    /// Everything the repair reads or writes: the target and its source.
    public var requiredBounds: PixelRect {
        let target = targetBounds
        return target.union(sourceBounds(for: target))
    }

    public var sourceBounds: PixelRect {
        sourceBounds(for: targetBounds)
    }

    private func sourceBounds(for target: PixelRect) -> PixelRect {
        let dx = Int(offsetX.rounded(.down))
        let dy = Int(offsetY.rounded(.down))
        return PixelRect(
            minX: target.minX + dx - 1,
            minY: target.minY + dy - 1,
            maxX: target.maxX + dx + 2,
            maxY: target.maxY + dy + 2
        )
    }

    /// Keep a long diagonal brush stroke narrow, including the taps on
    /// both sides of its path. The source can cross the image boundary.
    public func forEachRegion(_ visit: (PixelRect, PixelRect) -> Void) {
        let margin = ringOuterRadius + 2
        guard path.count > 1 else {
            let target = targetBounds
            visit(target, sourceBounds(for: target))
            return
        }
        for (a, b) in zip(path, path.dropFirst()) {
            let steps = max(1, Int(ceil(max(abs(b.x - a.x), abs(b.y - a.y)) / (2 * margin))))
            var previous = a
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                let next = PixelPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y))
                let target = PixelRect.covering(
                    minX: min(previous.x, next.x) - margin, minY: min(previous.y, next.y) - margin,
                    maxX: max(previous.x, next.x) + margin, maxY: max(previous.y, next.y) + margin
                )
                visit(target, sourceBounds(for: target))
                previous = next
            }
        }
    }

    /// Distance from `point` to the spot's centre or stroke path.
    public func distance(to point: PixelPoint) -> Double {
        HealGeometry.distance(from: point, toPath: path)
    }

    /// Mask weight: 1 inside, smooth fall-off over the feathered rim.
    public func weight(atDistance distance: Double) -> Double {
        guard distance < radius else { return 0 }
        let inner = radius * (1 - feather)
        guard distance > inner, radius - inner > 0.000_001 else { return 1 }
        let t = (radius - distance) / (radius - inner)
        return t * t * (3 - 2 * t)
    }
}

/// Pixel access in full image coordinates, independent of storage layout.
public protocol HealSurface {
    var bounds: PixelRect { get }
    func pixel(x: Int, y: Int) -> SIMD3<Double>
    mutating func setPixel(x: Int, y: Int, _ value: SIMD3<Double>)
}

/// A float RGBA region of an image. Rows run bottom to top, matching
/// `NormalizedPoint` and Core Image; `originX`/`originY` place the region's
/// bottom-left pixel in the full image.
public struct HealRaster: Sendable, HealSurface {
    public var width: Int
    public var height: Int
    public var originX: Int
    public var originY: Int
    public var pixels: [Float]

    public init(width: Int, height: Int, originX: Int = 0, originY: Int = 0, pixels: [Float]) {
        let safeWidth = max(1, width)
        let safeHeight = max(1, height)
        self.width = safeWidth
        self.height = safeHeight
        self.originX = originX
        self.originY = originY
        let count = safeWidth * safeHeight * 4
        if pixels.count == count {
            self.pixels = pixels
        } else {
            var padded = Array(pixels.prefix(count))
            padded.append(contentsOf: repeatElement(0, count: count - padded.count))
            self.pixels = padded
        }
    }

    public var bounds: PixelRect {
        PixelRect(minX: originX, minY: originY, maxX: originX + width, maxY: originY + height)
    }

    /// RGB of the pixel at full-image coordinates, clamped to the raster.
    public func pixel(x: Int, y: Int) -> SIMD3<Double> {
        let column = min(width - 1, max(0, x - originX))
        let row = min(height - 1, max(0, y - originY))
        let offset = (row * width + column) * 4
        return SIMD3(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2]))
    }
}

extension HealSurface {
    /// Bilinear RGB at a continuous full-image position (pixel centres at
    /// i + 0.5), clamped at the raster edge.
    public func sample(_ point: PixelPoint) -> SIMD3<Double> {
        let fx = point.x - 0.5
        let fy = point.y - 0.5
        let x0 = Int(fx.rounded(.down))
        let y0 = Int(fy.rounded(.down))
        let tx = fx - Double(x0)
        let ty = fy - Double(y0)
        let a = pixel(x: x0, y: y0)
        let b = pixel(x: x0 + 1, y: y0)
        let c = pixel(x: x0, y: y0 + 1)
        let d = pixel(x: x0 + 1, y: y0 + 1)
        let bottom = a + (b - a) * tx
        let top = c + (d - c) * tx
        return bottom + (top - bottom) * ty
    }
}

extension HealRaster {
    public mutating func setPixel(x: Int, y: Int, _ value: SIMD3<Double>) {
        let column = x - originX
        let row = y - originY
        guard column >= 0, column < width, row >= 0, row < height else { return }
        let offset = (row * width + column) * 4
        pixels[offset] = Float(value.x)
        pixels[offset + 1] = Float(value.y)
        pixels[offset + 2] = Float(value.z)
    }
}

enum HealGeometry {
    static func distance(from point: PixelPoint, toPath path: [PixelPoint]) -> Double {
        guard let first = path.first else { return .infinity }
        guard path.count > 1 else { return hypot(point.x - first.x, point.y - first.y) }
        var best = Double.infinity
        for index in 1..<path.count {
            best = min(best, distance(from: point, toSegment: path[index - 1], path[index]))
        }
        return best
    }

    static func distance(from point: PixelPoint, toSegment a: PixelPoint, _ b: PixelPoint) -> Double {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let lengthSquared = vx * vx + vy * vy
        guard lengthSquared > 1e-12 else { return hypot(point.x - a.x, point.y - a.y) }
        let t = min(1, max(0, ((point.x - a.x) * vx + (point.y - a.y) * vy) / lengthSquared))
        return hypot(point.x - (a.x + t * vx), point.y - (a.y + t * vy))
    }

    /// Points at `distance` around a spot or along both sides of a stroke,
    /// spaced about `spacing` apart, none closer than `distance` to the path.
    static func outline(of path: [PixelPoint], at distance: Double, spacing: Double) -> [PixelPoint] {
        guard let first = path.first else { return [] }
        let step = max(0.75, spacing)
        if path.count == 1 {
            let count = max(12, min(96, Int((2 * Double.pi * distance / step).rounded(.up))))
            return (0..<count).map { index in
                let angle = 2 * Double.pi * Double(index) / Double(count)
                return PixelPoint(x: first.x + distance * cos(angle), y: first.y + distance * sin(angle))
            }
        }
        var points: [PixelPoint] = []
        for index in 1..<path.count {
            let a = path[index - 1]
            let b = path[index]
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 1e-9 else { continue }
            let nx = -(b.y - a.y) / length
            let ny = (b.x - a.x) / length
            let steps = max(1, Int((length / step).rounded(.up)))
            for s in 0...steps {
                let t = Double(s) / Double(steps)
                let x = a.x + (b.x - a.x) * t
                let y = a.y + (b.y - a.y) * t
                points.append(PixelPoint(x: x + nx * distance, y: y + ny * distance))
                points.append(PixelPoint(x: x - nx * distance, y: y - ny * distance))
            }
        }
        // Round caps at both ends.
        let capCount = max(8, min(48, Int((Double.pi * distance / step).rounded(.up))))
        for end in [path[0], path[path.count - 1]] {
            for index in 0..<(capCount * 2) {
                let angle = Double.pi * Double(index) / Double(capCount)
                points.append(PixelPoint(x: end.x + distance * cos(angle), y: end.y + distance * sin(angle)))
            }
        }
        let tolerance = distance - min(0.5, distance * 0.05)
        return points.filter { HealGeometry.distance(from: $0, toPath: path) >= tolerance }
    }

    /// Path points resampled about `spacing` apart.
    static func resampled(_ path: [PixelPoint], spacing: Double) -> [PixelPoint] {
        guard path.count > 1 else { return path }
        let step = max(0.5, spacing)
        var points = [path[0]]
        for index in 1..<path.count {
            let a = path[index - 1]
            let b = path[index]
            let length = hypot(b.x - a.x, b.y - a.y)
            let steps = max(1, Int((length / step).rounded(.up)))
            for s in 1...steps {
                let t = Double(s) / Double(steps)
                points.append(PixelPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return points
    }
}

/// Deterministic CPU healing shared by every render path and platform.
///
/// For each spot the source texture is copied over the target. In `.heal`
/// mode a smooth multiplicative correction, interpolated from robust
/// boundary ratios just outside the target, matches the copy to the
/// surroundings — the right model for a linear transmission scan, where
/// density differences are ratios.
public enum HealSpotRenderer {
    /// Groups spots whose working areas overlap; each group is independent
    /// and keeps its spots' order.
    public static func clusters(
        _ spots: [HealPixelSpot],
        imageBounds: PixelRect
    ) -> [(bounds: PixelRect, spots: [HealPixelSpot])] {
        var parent = Array(spots.indices)
        func root(_ index: Int) -> Int {
            var current = index
            while parent[current] != current {
                parent[current] = parent[parent[current]]
                current = parent[current]
            }
            return current
        }
        let bounds = spots.map { $0.requiredBounds.intersection(imageBounds) }
        for i in spots.indices where !bounds[i].isEmpty {
            for j in (i + 1)..<spots.count where !bounds[j].isEmpty && bounds[i].intersects(bounds[j]) {
                let a = root(i)
                let b = root(j)
                if a != b { parent[max(a, b)] = min(a, b) }
            }
        }
        var groups: [Int: [Int]] = [:]
        var order: [Int] = []
        for index in spots.indices where !bounds[index].isEmpty {
            let key = root(index)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(index)
        }
        return order.compactMap { key in
            guard let members = groups[key], let first = members.first else { return nil }
            let union = members.dropFirst().reduce(bounds[first]) { $0.union(bounds[$1]) }
            return (union.intersection(imageBounds), members.map { spots[$0] })
        }
    }

    /// The pixel runs `spot` can change inside `bounds`, row by row
    /// (half-open, in image pixels). A tiled renderer copies exactly these
    /// back, however large the area between a spot and its source is.
    public static func repairedSpans(
        of spot: HealPixelSpot,
        within bounds: PixelRect,
        isCancelled: () -> Bool = { false }
    ) -> [(y: Int, minX: Int, maxX: Int)] {
        guard spot.opacity > 0 else { return [] }
        return SpotCoverage(spot, isCancelled: isCancelled)?.spans(within: bounds, isCancelled: isCancelled) ?? []
    }

    /// Later spots see earlier repairs, never a partially written stroke.
    public static func apply(
        _ spots: [HealPixelSpot],
        to raster: inout some HealSurface,
        isCancelled: () -> Bool = { false }
    ) {
        for spot in spots {
            guard apply(spot, to: &raster, isCancelled: isCancelled) else { return }
        }
    }

    public static func apply(_ spot: HealPixelSpot, to raster: inout some HealSurface) {
        apply(spot, to: &raster, isCancelled: { false })
    }

    /// False if cancelled before committing the stroke.
    @discardableResult
    public static func apply(
        _ spot: HealPixelSpot, to raster: inout some HealSurface, isCancelled: () -> Bool
    ) -> Bool {
        guard !isCancelled() else { return false }
        guard spot.opacity > 0 else { return true }
        guard let coverage = SpotCoverage(spot, isCancelled: isCancelled),
              let spans = coverage.spans(within: raster.bounds, isCancelled: isCancelled) else { return false }
        guard !spans.isEmpty else { return true }

        let correction = spot.mode == .heal ? boundaryCorrection(for: spot, in: raster) : nil
        var updates: [(x: Int, y: Int, value: SIMD3<Float>)] = []
        for (index, span) in spans.enumerated() {
            if index.isMultiple(of: 8), isCancelled() { return false }
            for x in span.minX..<span.maxX {
                let center = PixelPoint(x: Double(x) + 0.5, y: Double(span.y) + 0.5)
                let weight = spot.weight(atDistance: coverage.distance(to: center)) * spot.opacity
                guard weight > 0 else { continue }
                let sourcePoint = PixelPoint(x: center.x + spot.offsetX, y: center.y + spot.offsetY)
                var replacement = raster.sample(sourcePoint)
                if let correction {
                    let gain = correction.gain(at: center)
                    replacement = SIMD3(
                        max(0, replacement.x) * gain.x,
                        max(0, replacement.y) * gain.y,
                        max(0, replacement.z) * gain.z
                    )
                }
                let original = raster.pixel(x: x, y: span.y)
                let value = original + (replacement - original) * weight
                updates.append((x, span.y, SIMD3(Float(value.x), Float(value.y), Float(value.z))))
            }
        }
        // Commit as a unit, after all reads (source and target can overlap).
        guard !isCancelled() else { return false }
        for update in updates {
            raster.setPixel(
                x: update.x,
                y: update.y,
                SIMD3(Double(update.value.x), Double(update.value.y), Double(update.value.z))
            )
        }
        return true
    }

    /// The pixels a spot covers, row by row, and fast distances to its
    /// path: a long stroke only visits pixels near it and only measures
    /// the segments around each pixel.
    struct SpotCoverage {
        let path: [PixelPoint]
        let radius: Double
        let cellSize: Double
        let gridMinX: Double
        let gridMinY: Double
        let columns: Int
        let rows: Int
        let cells: [[Int]]

        init?(_ spot: HealPixelSpot, isCancelled: () -> Bool) {
            path = spot.path
            radius = spot.radius
            cellSize = max(4, spot.radius * 2 + 2)
            let xs = spot.path.map(\.x)
            let ys = spot.path.map(\.y)
            gridMinX = (xs.min() ?? 0) - spot.radius - 1
            gridMinY = (ys.min() ?? 0) - spot.radius - 1
            columns = max(1, Int((((xs.max() ?? 0) + spot.radius + 1 - gridMinX) / cellSize).rounded(.up)))
            rows = max(1, Int((((ys.max() ?? 0) + spot.radius + 1 - gridMinY) / cellSize).rounded(.up)))
            var cells = Array(repeating: [Int](), count: path.count > 1 ? columns * rows : 0)
            if path.count > 1 {
                for index in 1..<path.count {
                    let a = path[index - 1]
                    let b = path[index]
                    let minColumn = max(0, Int(((min(a.x, b.x) - spot.radius - 1 - gridMinX) / cellSize).rounded(.down)))
                    let maxColumn = min(columns - 1, Int(((max(a.x, b.x) + spot.radius + 1 - gridMinX) / cellSize).rounded(.down)))
                    let minRow = max(0, Int(((min(a.y, b.y) - spot.radius - 1 - gridMinY) / cellSize).rounded(.down)))
                    let maxRow = min(rows - 1, Int(((max(a.y, b.y) + spot.radius + 1 - gridMinY) / cellSize).rounded(.down)))
                    guard minColumn <= maxColumn, minRow <= maxRow else { continue }
                    for row in minRow...maxRow {
                        if row.isMultiple(of: 8), isCancelled() { return nil }
                        for column in minColumn...maxColumn {
                            cells[row * columns + column].append(index)
                        }
                    }
                }
            }
            self.cells = cells
        }

        /// Distance to the nearest part of the path, exact within the
        /// radius (farther points may report infinity).
        func distance(to point: PixelPoint) -> Double {
            guard path.count > 1 else {
                guard let first = path.first else { return .infinity }
                return hypot(point.x - first.x, point.y - first.y)
            }
            let column = Int(((point.x - gridMinX) / cellSize).rounded(.down))
            let row = Int(((point.y - gridMinY) / cellSize).rounded(.down))
            guard column >= 0, column < columns, row >= 0, row < rows else { return .infinity }
            var best = Double.infinity
            for index in cells[row * columns + column] {
                best = min(best, HealGeometry.distance(from: point, toSegment: path[index - 1], path[index]))
            }
            return best
        }

        /// Half-open pixel runs per row whose centres lie within the radius.
        func spans(within bounds: PixelRect, isCancelled: () -> Bool) -> [(y: Int, minX: Int, maxX: Int)]? {
            let xs = path.map(\.x)
            let ys = path.map(\.y)
            let minY = max(bounds.minY, Int(((ys.min() ?? 0) - radius - 1).rounded(.down)))
            let maxY = min(bounds.maxY, Int(((ys.max() ?? 0) + radius + 1).rounded(.up)))
            guard minY < maxY, !xs.isEmpty else { return [] }
            var result: [(y: Int, minX: Int, maxX: Int)] = []
            var pieces: [(Double, Double)] = []
            for y in minY..<maxY {
                if y.isMultiple(of: 8), isCancelled() { return nil }
                let center = Double(y) + 0.5
                pieces.removeAll(keepingCapacity: true)
                if path.count == 1 {
                    if let piece = Self.disc(path[0], radius: radius, row: center) { pieces.append(piece) }
                } else {
                    for index in 1..<path.count {
                        if let piece = Self.capsule(path[index - 1], path[index], radius: radius, row: center) {
                            pieces.append(piece)
                        }
                    }
                }
                guard !pieces.isEmpty else { continue }
                pieces.sort { $0.0 < $1.0 }
                var current = pieces[0]
                func emit(_ piece: (Double, Double)) {
                    // Pixel x is covered when its centre x + 0.5 is inside.
                    let first = max(bounds.minX, Int((piece.0 - 0.5).rounded(.up)))
                    let last = min(bounds.maxX - 1, Int((piece.1 - 0.5).rounded(.down)))
                    if first <= last { result.append((y, first, last + 1)) }
                }
                for piece in pieces.dropFirst() {
                    if piece.0 <= current.1 + 1 {
                        current.1 = max(current.1, piece.1)
                    } else {
                        emit(current)
                        current = piece
                    }
                }
                emit(current)
            }
            return result
        }

        static func disc(_ center: PixelPoint, radius: Double, row: Double) -> (Double, Double)? {
            let dy = row - center.y
            guard abs(dy) <= radius else { return nil }
            let half = (radius * radius - dy * dy).squareRoot()
            return (center.x - half, center.x + half)
        }

        /// The row's run through a capsule (disc at each end plus the band
        /// between); a capsule is convex, so the pieces form one run.
        static func capsule(_ a: PixelPoint, _ b: PixelPoint, radius: Double, row: Double) -> (Double, Double)? {
            var low = Double.infinity
            var high = -Double.infinity
            for piece in [disc(a, radius: radius, row: row), disc(b, radius: radius, row: row)].compactMap({ $0 }) {
                low = min(low, piece.0)
                high = max(high, piece.1)
            }
            let vx = b.x - a.x
            let vy = b.y - a.y
            let length = hypot(vx, vy)
            if length > 1e-9 {
                // t(x) = ((x - ax)vx + (row - ay)vy) / L² in [0, 1] and
                // s(x) = (-(x - ax)vy + (row - ay)vx) / L in [-R, R].
                func interval(slope: Double, intercept: Double, lower: Double, upper: Double) -> (Double, Double)? {
                    if abs(slope) < 1e-12 {
                        return intercept >= lower && intercept <= upper ? (-Double.infinity, Double.infinity) : nil
                    }
                    let x0 = (lower - intercept) / slope
                    let x1 = (upper - intercept) / slope
                    return (min(x0, x1), max(x0, x1))
                }
                let dy = row - a.y
                if let along = interval(slope: vx / (length * length), intercept: (-a.x * vx + dy * vy) / (length * length), lower: 0, upper: 1),
                   let across = interval(slope: -vy / length, intercept: (a.x * vy + dy * vx) / length, lower: -radius, upper: radius) {
                    let bandLow = max(along.0, across.0)
                    let bandHigh = min(along.1, across.1)
                    if bandLow <= bandHigh {
                        low = min(low, bandLow)
                        high = max(high, bandHigh)
                    }
                }
            }
            return low <= high ? (low, high) : nil
        }
    }

    /// Log-ratio corrections measured around the target, with outliers
    /// (other dust on the ring) rejected.
    struct BoundaryCorrection {
        var points: [PixelPoint]
        var logGains: [SIMD3<Double>]
        var fallback: SIMD3<Double>
        var smoothing: Double
        var reach: Double
        /// Sample indices binned by `reach`, so a long stroke only weighs
        /// the samples near each pixel. Empty when every sample counts.
        private var bins: [Int: [Int]] = [:]

        init(points: [PixelPoint], logGains: [SIMD3<Double>], fallback: SIMD3<Double>, smoothing: Double, reach: Double) {
            self.points = points
            self.logGains = logGains
            self.fallback = fallback
            self.smoothing = smoothing
            self.reach = reach
            if reach.isFinite, reach > 0 {
                for (index, sample) in points.enumerated() {
                    bins[Self.key(Int((sample.x / reach).rounded(.down)), Int((sample.y / reach).rounded(.down))), default: []].append(index)
                }
            }
        }

        private static func key(_ column: Int, _ row: Int) -> Int {
            column &* 73_856_093 ^ row &* 19_349_663
        }

        func gain(at point: PixelPoint) -> SIMD3<Double> {
            var sum = SIMD3<Double>(repeating: 0)
            var total = 0.0
            let reachSquared = reach * reach
            func add(_ index: Int) {
                let sample = points[index]
                let dx = sample.x - point.x
                let dy = sample.y - point.y
                let distanceSquared = dx * dx + dy * dy
                guard distanceSquared <= reachSquared else { return }
                let weight = 1 / (distanceSquared + smoothing)
                sum += logGains[index] * weight
                total += weight
            }
            if bins.isEmpty {
                for index in points.indices { add(index) }
            } else {
                let column = Int((point.x / reach).rounded(.down))
                let row = Int((point.y / reach).rounded(.down))
                for dy in -1...1 {
                    for dx in -1...1 {
                        for index in bins[Self.key(column + dx, row + dy)] ?? [] { add(index) }
                    }
                }
            }
            let logGain = total > 0 ? sum / total : fallback
            return SIMD3(exp(logGain.x), exp(logGain.y), exp(logGain.z))
        }
    }

    static func boundaryCorrection(for spot: HealPixelSpot, in raster: some HealSurface) -> BoundaryCorrection? {
        let distance = spot.boundaryRadius
        let spacing = max(1, spot.radius / 3)
        let outline = HealGeometry.outline(of: spot.path, at: distance, spacing: spacing)
        guard !outline.isEmpty else { return nil }
        let tap = max(0.6, spot.radius * 0.12)
        let floor = 1e-6
        var gains: [SIMD3<Double>] = []
        gains.reserveCapacity(outline.count)
        for point in outline {
            let target = smallAverage(raster, at: point, tap: tap)
            let source = smallAverage(
                raster,
                at: PixelPoint(x: point.x + spot.offsetX, y: point.y + spot.offsetY),
                tap: tap
            )
            gains.append(SIMD3(
                log(max(floor, target.x)) - log(max(floor, source.x)),
                log(max(floor, target.y)) - log(max(floor, source.y)),
                log(max(floor, target.z)) - log(max(floor, source.z))
            ))
        }
        let median = SIMD3(
            Self.median(gains.map(\.x)),
            Self.median(gains.map(\.y)),
            Self.median(gains.map(\.z))
        )
        let spread = SIMD3(
            Self.median(gains.map { abs($0.x - median.x) }),
            Self.median(gains.map { abs($0.y - median.y) }),
            Self.median(gains.map { abs($0.z - median.z) })
        )
        let limit = SIMD3(
            3 * max(spread.x * 1.4826, 0.02),
            3 * max(spread.y * 1.4826, 0.02),
            3 * max(spread.z * 1.4826, 0.02)
        )
        var keptPoints: [PixelPoint] = []
        var keptGains: [SIMD3<Double>] = []
        for (index, gain) in gains.enumerated() {
            if abs(gain.x - median.x) <= limit.x,
               abs(gain.y - median.y) <= limit.y,
               abs(gain.z - median.z) <= limit.z {
                keptPoints.append(outline[index])
                keptGains.append(gain)
            }
        }
        if keptPoints.isEmpty {
            keptPoints = outline
            keptGains = Array(repeating: median, count: outline.count)
        }
        return BoundaryCorrection(
            points: keptPoints,
            logGains: keptGains,
            fallback: median,
            smoothing: max(0.25, spot.radius * spot.radius * 0.25),
            reach: spot.path.count > 1 ? spot.radius * 6 + 4 : .infinity
        )
    }

    static func smallAverage(_ raster: some HealSurface, at point: PixelPoint, tap: Double) -> SIMD3<Double> {
        let offsets = [(0.0, 0.0), (tap, 0.0), (-tap, 0.0), (0.0, tap), (0.0, -tap)]
        var sum = SIMD3<Double>(repeating: 0)
        for (dx, dy) in offsets {
            sum += raster.sample(PixelPoint(x: point.x + dx, y: point.y + dy))
        }
        return sum / Double(offsets.count)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

/// Picks a nearby patch for a spot automatically: the candidate whose
/// surroundings best match the target's after tone matching, whose own
/// interior is clean, and which stays close.
public enum HealSourceFinder {
    /// Candidate distances in brush radii.
    static let distanceFactors = [2.6, 3.4, 4.4, 5.8]
    static let directionCount = 24

    /// The farthest a source can be from its target, for sizing the raster
    /// a search needs.
    public static func searchMargin(for spot: HealPixelSpot) -> Double {
        (distanceFactors.last ?? 6) * spot.radius + 4 + spot.ringOuterRadius + 2
    }

    /// Region a search reads: the target plus every candidate source.
    public static func searchBounds(for spot: HealPixelSpot) -> PixelRect {
        let margin = searchMargin(for: spot)
        let xs = spot.path.map(\.x)
        let ys = spot.path.map(\.y)
        return PixelRect.covering(
            minX: (xs.min() ?? 0) - margin,
            minY: (ys.min() ?? 0) - margin,
            maxX: (xs.max() ?? 0) + margin,
            maxY: (ys.max() ?? 0) + margin
        )
    }

    /// The best source offset in pixels, or nil when no candidate fits
    /// inside `allowed` (and the raster).
    public static func bestOffset(
        for spot: HealPixelSpot,
        in raster: HealRaster,
        allowed: PixelRect? = nil,
        avoiding others: [HealPixelSpot] = []
    ) -> (dx: Double, dy: Double)? {
        let limit = allowed.map { $0.intersection(raster.bounds) } ?? raster.bounds
        guard !limit.isEmpty else { return nil }
        let radius = spot.radius
        let minimumSeparation = 2.15 * radius + 1
        let pathSamples = HealGeometry.resampled(spot.path, spacing: max(0.75, radius / 2))
        let ring = ringSamples(for: spot)
        let interior = interiorSamples(for: spot)
        guard !ring.isEmpty else { return nil }
        let targetRing = ring.map { logRGB(raster.sample($0)) }
        let center = PixelPoint(
            x: pathSamples.map(\.x).reduce(0, +) / Double(pathSamples.count),
            y: pathSamples.map(\.y).reduce(0, +) / Double(pathSamples.count)
        )
        let extent = pathSamples.map { hypot($0.x - center.x, $0.y - center.y) }.max() ?? 0
        let nearbyOthers = others.filter { other in
            let reach = searchMargin(for: spot) + extent + other.radius
            return other.path.contains { hypot($0.x - center.x, $0.y - center.y) <= reach }
        }

        var best: (score: Double, dx: Double, dy: Double)?
        for factor in distanceFactors {
            let distance = max(minimumSeparation + 1, factor * radius)
            for direction in 0..<directionCount {
                // Alternate the starting angle per ring so rings interleave.
                let angle = (Double(direction) + (factor == distanceFactors[1] || factor == distanceFactors[3] ? 0.5 : 0))
                    * 2 * Double.pi / Double(directionCount)
                let dx = distance * cos(angle)
                let dy = distance * sin(angle)
                var candidate = spot
                candidate.offsetX = dx
                candidate.offsetY = dy
                let sourceBounds = shifted(spot.targetBounds, dx: dx, dy: dy)
                guard limit.contains(sourceBounds) else { continue }
                // The copy must not overlap the target itself (strokes
                // translated along their own length).
                if spot.path.count > 1 {
                    let overlaps = pathSamples.contains { point in
                        HealGeometry.distance(from: PixelPoint(x: point.x + dx, y: point.y + dy), toPath: spot.path)
                            < minimumSeparation
                    }
                    if overlaps { continue }
                }
                // Never copy from another repair's dust.
                let hitsOther = nearbyOthers.contains { other in
                    pathSamples.contains { point in
                        HealGeometry.distance(
                            from: PixelPoint(x: point.x + dx, y: point.y + dy),
                            toPath: other.path
                        ) < radius + other.radius
                    }
                }
                if hitsOther { continue }

                let score = score(
                    offset: (dx, dy),
                    spot: spot,
                    raster: raster,
                    ring: ring,
                    targetRing: targetRing,
                    interior: interior
                )
                if let current = best, score >= current.score { continue }
                best = (score, dx, dy)
            }
        }
        return best.map { ($0.dx, $0.dy) }
    }

    static func shifted(_ rect: PixelRect, dx: Double, dy: Double) -> PixelRect {
        let x = Int(dx.rounded(.down))
        let y = Int(dy.rounded(.down))
        return PixelRect(minX: rect.minX + x, minY: rect.minY + y, maxX: rect.maxX + x + 1, maxY: rect.maxY + y + 1)
    }

    static func ringSamples(for spot: HealPixelSpot) -> [PixelPoint] {
        let inner = spot.boundaryRadius
        let outer = spot.ringOuterRadius
        let spacing = max(0.9, spot.radius / 2.5)
        let samples = HealGeometry.outline(of: spot.path, at: inner, spacing: spacing)
            + HealGeometry.outline(of: spot.path, at: (inner + outer) / 2, spacing: spacing)
            + HealGeometry.outline(of: spot.path, at: outer, spacing: spacing)
        return thinned(samples, maximum: 192)
    }

    static func interiorSamples(for spot: HealPixelSpot) -> [PixelPoint] {
        if spot.path.count > 1 {
            // Along the stroke and across it, without scanning its bounds.
            let along = HealGeometry.resampled(spot.path, spacing: max(0.75, spot.radius / 2))
            var samples: [PixelPoint] = []
            for (index, point) in along.enumerated() {
                let previous = along[max(0, index - 1)]
                let next = along[min(along.count - 1, index + 1)]
                let length = max(1e-9, hypot(next.x - previous.x, next.y - previous.y))
                let nx = -(next.y - previous.y) / length
                let ny = (next.x - previous.x) / length
                for offset in [-0.6, 0, 0.6] {
                    samples.append(PixelPoint(x: point.x + nx * spot.radius * offset, y: point.y + ny * spot.radius * offset))
                }
            }
            return thinned(samples, maximum: 160)
        }
        let step = max(0.75, spot.radius / 3.5)
        let xs = spot.path.map(\.x)
        let ys = spot.path.map(\.y)
        var samples: [PixelPoint] = []
        var y = (ys.min() ?? 0) - spot.radius
        while y <= (ys.max() ?? 0) + spot.radius {
            var x = (xs.min() ?? 0) - spot.radius
            while x <= (xs.max() ?? 0) + spot.radius {
                let point = PixelPoint(x: x, y: y)
                if spot.distance(to: point) <= spot.radius { samples.append(point) }
                x += step
            }
            y += step
        }
        return thinned(samples, maximum: 160)
    }

    static func thinned(_ points: [PixelPoint], maximum: Int) -> [PixelPoint] {
        guard points.count > maximum, maximum > 0 else { return points }
        let stride = Double(points.count) / Double(maximum)
        return (0..<maximum).map { points[min(points.count - 1, Int(Double($0) * stride))] }
    }

    static func logRGB(_ value: SIMD3<Double>) -> SIMD3<Double> {
        let floor = 1e-5
        return SIMD3(log(max(floor, value.x)), log(max(floor, value.y)), log(max(floor, value.z)))
    }

    static func score(
        offset: (Double, Double),
        spot: HealPixelSpot,
        raster: HealRaster,
        ring: [PixelPoint],
        targetRing: [SIMD3<Double>],
        interior: [PixelPoint]
    ) -> Double {
        let (dx, dy) = offset
        // Texture match around the target after removing the mean tone
        // difference (which healing corrects anyway).
        var differences: [SIMD3<Double>] = []
        differences.reserveCapacity(ring.count)
        var sourceRingLuma: [Double] = []
        sourceRingLuma.reserveCapacity(ring.count)
        for (index, point) in ring.enumerated() {
            let source = logRGB(raster.sample(PixelPoint(x: point.x + dx, y: point.y + dy)))
            differences.append(targetRing[index] - source)
            sourceRingLuma.append((source.x + source.y + source.z) / 3)
        }
        let mean = differences.reduce(SIMD3<Double>(repeating: 0), +) / Double(differences.count)
        var ringError = 0.0
        for difference in differences {
            let residual = difference - mean
            ringError += (residual * residual).sum()
        }
        ringError /= Double(differences.count)

        // The source's own interior should look like its surroundings: a
        // patch with dust, an edge or a highlight scores badly.
        let ringMedian = HealSpotRenderer.median(sourceRingLuma)
        let ringSpread = max(0.01, 1.4826 * HealSpotRenderer.median(sourceRingLuma.map { abs($0 - ringMedian) }))
        var interiorPenalty = 0.0
        for point in interior {
            let value = logRGB(raster.sample(PixelPoint(x: point.x + dx, y: point.y + dy)))
            let luma = (value.x + value.y + value.z) / 3
            let excess = max(0, abs(luma - ringMedian) - 2.5 * ringSpread)
            interiorPenalty += excess * excess
        }
        if !interior.isEmpty { interiorPenalty /= Double(interior.count) }

        let distancePenalty = 0.000_4 * hypot(dx, dy) / max(1, spot.radius)
        return ringError + 4 * interiorPenalty + distancePenalty
    }
}

extension FilmAdjustments {
    public var resolvedHealSpots: [HealSpot] {
        Array((healSpots ?? []).prefix(HealSpot.maximumCount))
    }
}
