import Foundation

/// Which comes first, turning the picture upright or cutting it out.
public enum GeometryOrder: String, Codable, Hashable, Sendable {
    /// Straightening and keystone turn the whole scan. The film frame and the
    /// crop are cut from the upright result, so their sides are always level
    /// and they can reach every pixel of the scan. Libraries before 0.29 have
    /// no value: there the frame was cut from the tilted scan and turned
    /// afterwards.
    case scanFirst
    /// The same, showing the whole scan, all of it developed. Only for the
    /// frame tool, which has to show what lies outside; never saved.
    case wholeScan
}

/// The turn and keystone of a whole scan, in the scan's own orientation: the
/// same however the photo is turned by quarters or mirrored afterwards.
public struct ScanLevel: Codable, Hashable, Sendable {
    /// Width / height of the scan.
    public let aspect: Double
    /// Clockwise.
    public let degrees: Double
    public let vertical: Double
    public let horizontal: Double

    public init(aspect: Double, degrees: Double = 0, vertical: Double = 0, horizontal: Double = 0) {
        self.aspect = aspect.isFinite && aspect > 0 ? aspect : 1
        self.degrees = StraightenGeometry.clampedDegrees(degrees)
        self.vertical = GeometryCorrection.clampedKeystone(vertical)
        self.horizontal = GeometryCorrection.clampedKeystone(horizontal)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(aspect: try values.decode(Double.self, forKey: .aspect),
                  degrees: try values.decode(Double.self, forKey: .degrees),
                  vertical: try values.decode(Double.self, forKey: .vertical),
                  horizontal: try values.decode(Double.self, forKey: .horizontal))
    }

    /// Whether both turn a scan the same way. A preview is a few pixels off
    /// the exact aspect of the original.
    public static func matches(_ a: ScanLevel?, _ b: ScanLevel?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.degrees == b.degrees && a.vertical == b.vertical && a.horizontal == b.horizontal
            && abs(a.aspect / b.aspect - 1) < 0.02
    }
}

extension FilmAdjustments {
    /// How the whole scan is turned before anything is cut from it, or nil
    /// for a level scan and for photos of the old order.
    public func scanLevel(aspect: Double) -> ScanLevel? {
        guard geometryOrder != nil, hasGeometryCorrection else { return nil }
        var degrees = resolvedStraightenDegrees
        var vertical = resolvedKeystoneVertical
        var horizontal = resolvedKeystoneHorizontal
        // The sliders speak of the photo as it is seen. Take back the mirror,
        // then the quarter turns.
        if isHorizontallyFlipped == true {
            degrees = -degrees
            horizontal = -horizontal
        }
        for _ in 0..<(((rotationQuarterTurns ?? 0) % 4 + 4) % 4) {
            (vertical, horizontal) = (-horizontal, vertical)
        }
        return ScanLevel(aspect: aspect, degrees: degrees, vertical: vertical, horizontal: horizontal)
    }

    /// The masks as they lie on the upright scan.
    public func localAdjustments(on canvas: ScanCanvas?) -> [RadialLocalAdjustment] {
        guard let canvas else { return resolvedLocalAdjustments }
        return resolvedLocalAdjustments.map {
            var moved = $0
            moved.mask = canvas.mask($0.mask)
            moved.components = $0.components?.map { part in
                var copy = part
                copy.shape = canvas.mask(part.shape)
                copy.end = canvas.point(forScanPoint: part.end)
                return copy
            }
            return moved
        }
    }

    /// What is left to do once the scan itself is upright.
    public var afterLevelling: FilmAdjustments {
        var rest = self
        rest.straightenDegrees = nil
        rest.keystoneVertical = nil
        rest.keystoneHorizontal = nil
        return rest
    }
}

/// The smallest upright rectangle around a scan that has been turned. Every
/// tool works on it. Points and rectangles are normalized with the origin at
/// the bottom left, like those of the scan.
public struct ScanCanvas: Hashable, Sendable {
    public let level: ScanLevel
    /// Size in pixels as a multiple of the scan's.
    public let scaleX: Double
    public let scaleY: Double
    /// Left and bottom edge in units of the scan's height, from its corner.
    public let originX: Double
    public let originY: Double
    let forward: Homography
    let inverse: Homography

    public init(_ level: ScanLevel) {
        self.level = level
        let aspect = level.aspect
        let hasKeystone = level.vertical != 0 || level.horizontal != 0
        let corners = hasKeystone
            ? GeometryCorrection.keystoneCorners(aspect: aspect, vertical: level.vertical, horizontal: level.horizontal)
            : [(x: 0, y: 0), (x: aspect, y: 0), (x: aspect, y: 1), (x: 0, y: 1)]
        let turned = corners.map { GeometryCorrection.rotate($0, degrees: level.degrees, aspect: aspect) }
        let left = turned.map(\.x).min() ?? 0, right = turned.map(\.x).max() ?? aspect
        let top = turned.map(\.y).min() ?? 0, bottom = turned.map(\.y).max() ?? 1
        let width = right - left, height = bottom - top
        scaleX = width / aspect
        scaleY = height
        originX = left
        originY = 1 - bottom
        // Scan (from the bottom) → its corners, turned → canvas.
        let normalized = turned.map { (x: ($0.x - left) / width, y: (bottom - $0.y) / height) }
        forward = Homography.unitSquare(to: [normalized[3], normalized[2], normalized[1], normalized[0]])
        inverse = forward.inverted
    }

    /// The canvas continued to the right and the top until it is whole pixels
    /// wide and high, for a scan of the given size.
    private init(_ exact: ScanCanvas, width: Int, height: Int) {
        level = exact.level
        scaleX = max(1, (exact.scaleX * Double(width) - 0.001).rounded(.up)) / Double(width)
        scaleY = max(1, (exact.scaleY * Double(height) - 0.001).rounded(.up)) / Double(height)
        originX = exact.originX
        originY = exact.originY
        let x = exact.scaleX / scaleX, y = exact.scaleY / scaleY
        var m = exact.forward.m
        for i in 0..<3 {
            m[i] *= x
            m[3 + i] *= y
        }
        forward = Homography(m: m)
        inverse = forward.inverted
    }

    func onPixels(width: Int, height: Int) -> ScanCanvas {
        width > 0 && height > 0 ? ScanCanvas(self, width: width, height: height) : self
    }

    /// Row-major projective transforms between scan and canvas.
    public var matrix: [Double] { forward.m }
    public var inverseMatrix: [Double] { inverse.m }

    /// Width / height of the canvas.
    public var aspect: Double { level.aspect * scaleX / scaleY }

    public func point(forScanPoint point: NormalizedPoint) -> NormalizedPoint {
        let p = forward.apply((x: point.x, y: point.y))
        return NormalizedPoint(x: p.x, y: p.y)
    }

    public func scanPoint(for point: NormalizedPoint) -> NormalizedPoint {
        let p = inverse.apply((x: point.x, y: point.y))
        return NormalizedPoint(x: p.x, y: p.y)
    }

    @inline(__always)
    public func scanPoint(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        inverse.apply((x: x, y: y))
    }

    /// The scan's corners, clockwise from the top left.
    public var outline: [NormalizedPoint] {
        [NormalizedPoint(x: 0, y: 1), NormalizedPoint(x: 1, y: 1), NormalizedPoint(x: 1, y: 0), NormalizedPoint(x: 0, y: 0)]
            .map(point(forScanPoint:))
    }

    /// Length on the canvas per length on the scan, in pixels, along both of
    /// the scan's axes. One everywhere without keystone.
    public func localScale(atScanPoint point: NormalizedPoint) -> (x: Double, y: Double) {
        guard level.vertical != 0 || level.horizontal != 0 else { return (x: 1, y: 1) }
        let step = 0.001
        func span(_ dx: Double, _ dy: Double) -> Double {
            let a = self.point(forScanPoint: NormalizedPoint(x: point.x - dx, y: point.y - dy))
            let b = self.point(forScanPoint: NormalizedPoint(x: point.x + dx, y: point.y + dy))
            return hypot((b.x - a.x) * scaleX * level.aspect, (b.y - a.y) * scaleY)
        }
        return (x: span(step, 0) / (2 * step * level.aspect), y: span(0, step) / (2 * step))
    }

    /// Normalized radii on the scan → on the canvas, around a scan point.
    public func radii(forScanRadii radii: NormalizedPoint, at center: NormalizedPoint) -> NormalizedPoint {
        let scale = localScale(atScanPoint: center)
        return NormalizedPoint(x: radii.x * scale.x / scaleX, y: radii.y * scale.y / scaleY)
    }

    public func scanRadii(forRadii radii: NormalizedPoint, at center: NormalizedPoint) -> NormalizedPoint {
        let scale = localScale(atScanPoint: center)
        return NormalizedPoint(x: radii.x * scaleX / scale.x, y: radii.y * scaleY / scale.y)
    }

    /// A mask stays on its part of the photo. Its axes stay upright.
    public func mask(_ mask: RadialMask) -> RadialMask {
        let radii = radii(forScanRadii: NormalizedPoint(x: mask.radiusX, y: mask.radiusY), at: mask.center)
        var moved = mask
        moved.center = point(forScanPoint: mask.center)
        moved.radiusX = radii.x
        moved.radiusY = radii.y
        return moved
    }

    // MARK: Rectangles

    /// Whether the whole rectangle lies on the scan.
    public func contains(_ rect: NormalizedRect) -> Bool {
        let slack = 1e-7
        return [(rect.x, rect.y), (rect.maxX, rect.y), (rect.maxX, rect.maxY), (rect.x, rect.maxY)].allSatisfy {
            let p = scanPoint($0.0, $0.1)
            return p.x >= -slack && p.y >= -slack && p.x <= 1 + slack && p.y <= 1 + slack
        }
    }

    /// `rect`, or as much of it around its own middle as lies on the scan.
    public func fitted(_ rect: NormalizedRect) -> NormalizedRect {
        guard !contains(rect) else { return rect }
        func scaled(_ share: Double) -> NormalizedRect {
            NormalizedRect(x: rect.x + rect.width * (1 - share) / 2, y: rect.y + rect.height * (1 - share) / 2,
                           width: rect.width * share, height: rect.height * share)
        }
        return scaled(max(0.01, Self.largest { contains(scaled($0)) }))
    }

    /// Moves the sides of `start` to those of `target` as far as the scan
    /// reaches. The sides that stay are the same in both, so a corner slides
    /// along a tilted edge.
    ///
    /// The rule that the opposite sides hold and a corner slides to the
    /// nearest place that fits follows LightCraft (MIT OR Apache-2.0),
    /// `crates/geom/src/crop_drag.rs`.
    public func dragged(_ start: NormalizedRect, to target: NormalizedRect) -> NormalizedRect {
        guard !contains(target) else { return target }
        func rect(_ across: Double, _ along: Double) -> NormalizedRect {
            let x = start.x + (target.x - start.x) * across, y = start.y + (target.y - start.y) * along
            return NormalizedRect(
                x: x, y: y,
                width: start.maxX + (target.maxX - start.maxX) * across - x,
                height: start.maxY + (target.maxY - start.maxY) * along - y
            )
        }
        func area(_ r: NormalizedRect) -> Double { r.width * r.height }
        let both = Self.largest { contains(rect($0, $0)) }
        let wide = Self.largest(from: both) { contains(rect($0, both)) }
        let tall = Self.largest(from: both) { contains(rect(both, $0)) }
        let slid = [rect(wide, both), rect(both, tall)]
        return slid.max { area($0) < area($1) } ?? start
    }

    /// The largest share up to 1 that holds; `from` is known to.
    static func largest(from: Double = 0, _ holds: (Double) -> Bool) -> Double {
        if holds(1) { return 1 }
        var low = from, high = 1.0
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if holds(middle) { low = middle } else { high = middle }
        }
        return low
    }

    /// The largest upright picture of the scan's own shape without empty
    /// corners: what straightening shows of a whole scan.
    public var inscribed: NormalizedRect {
        Self.place(.wholeFrame, from: nil, on: level)
    }

    /// A rectangle drawn on one level of a scan as it lies on another: around
    /// the same part of the photo and as large as before where the scan
    /// allows. The original stays what it was, so turning back gives back
    /// what a turn took away.
    public static func place(_ rect: NormalizedRect, from old: ScanLevel?, on new: ScanLevel?) -> NormalizedRect {
        guard !ScanLevel.matches(old, new), let aspect = (new ?? old)?.aspect else { return rect }
        let before = ScanCanvas(old ?? ScanLevel(aspect: aspect))
        let after = ScanCanvas(new ?? ScanLevel(aspect: aspect))
        let middle = after.point(forScanPoint: before.scanPoint(
            for: NormalizedPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)))
        let width = rect.width * before.scaleX / after.scaleX, height = rect.height * before.scaleY / after.scaleY
        return after.fitted(NormalizedRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height))
    }
}

/// What a photo is made of: its film frame and the part of the scan that is
/// shown before the crop, both on the upright scan.
public struct ScanFraming: Hashable, Sendable {
    /// nil for a level scan and for photos of the old order.
    public let canvas: ScanCanvas?
    public let aperture: NormalizedRect
    public let window: NormalizedRect
    /// Width / height of the scan.
    public let scanAspect: Double
    /// Whether the whole scan is developed like the frame (the frame tool).
    public let showsAll: Bool
    /// What the effects that belong to the frame act on.
    public var edited: NormalizedRect { showsAll ? .wholeFrame : aperture }

    /// `analysis` is nil for a photo that is not converted; its frame is the
    /// whole scan.
    public init(_ adjustments: FilmAdjustments, analysis: FilmAnalysis?, aspect: Double) {
        let level = adjustments.scanLevel(aspect: aspect)
        scanAspect = aspect.isFinite && aspect > 0 ? aspect : 1
        canvas = level.map(ScanCanvas.init)
        aperture = analysis?.frame(on: level) ?? ScanCanvas.place(.wholeFrame, from: nil, on: level)
        showsAll = adjustments.geometryOrder == .wholeScan
        guard let canvas else {
            window = adjustments.preserveSprockets || showsAll ? .wholeFrame : aperture
            return
        }
        if showsAll {
            window = .wholeFrame
        } else if adjustments.preserveSprockets {
            // Never cut the frame, also where it reaches past the picture
            // that has no empty corners.
            let inner = canvas.inscribed
            let x = min(inner.x, aperture.x), y = min(inner.y, aperture.y)
            window = NormalizedRect(x: x, y: y, width: max(inner.maxX, aperture.maxX) - x,
                                    height: max(inner.maxY, aperture.maxY) - y).clamped()
        } else {
            window = aperture
        }
    }

    private init(canvas: ScanCanvas, aperture: NormalizedRect, window: NormalizedRect, scanAspect: Double, showsAll: Bool) {
        self.canvas = canvas
        self.showsAll = showsAll
        self.scanAspect = scanAspect
        self.aperture = aperture
        self.window = window
    }

    /// The same on a canvas of whole pixels, for a renderer.
    public func onPixels(width: Int, height: Int) -> ScanFraming {
        guard let canvas else { return self }
        let whole = canvas.onPixels(width: width, height: height)
        let x = canvas.scaleX / whole.scaleX, y = canvas.scaleY / whole.scaleY
        func moved(_ r: NormalizedRect) -> NormalizedRect {
            NormalizedRect(x: r.x * x, y: r.y * y, width: r.width * x, height: r.height * y)
        }
        return ScanFraming(canvas: whole, aperture: moved(aperture), window: moved(window), scanAspect: scanAspect, showsAll: showsAll)
    }

    /// The part of the scan, as it was read, that the film frame lies on: all
    /// of it with a margin where the frame is tilted, or only what is surely
    /// inside.
    public func scanArea(inside: Bool) -> NormalizedRect {
        guard let canvas else { return aperture }
        let a = aperture
        let corners = [(a.x, a.y), (a.maxX, a.y), (a.maxX, a.maxY), (a.x, a.maxY)].map { canvas.scanPoint($0.0, $0.1) }
        let left = corners.map(\.x).min()!, right = corners.map(\.x).max()!
        let bottom = corners.map(\.y).min()!, top = corners.map(\.y).max()!
        let outer = NormalizedRect(x: left, y: bottom, width: right - left, height: top - bottom).clamped()
        guard inside else { return outer }
        func scaled(_ share: Double) -> NormalizedRect {
            NormalizedRect(x: outer.x + outer.width * (1 - share) / 2, y: outer.y + outer.height * (1 - share) / 2,
                           width: outer.width * share, height: outer.height * share)
        }
        return scaled(max(0.2, ScanCanvas.largest { share in
            let r = scaled(share)
            return [(r.x, r.y), (r.maxX, r.y), (r.maxX, r.maxY), (r.x, r.maxY)].allSatisfy {
                showsPoint(NormalizedPoint(x: $0.0, y: $0.1))
            }
        }))
    }

    /// The film frame turned back to lie along the scan, about its own middle.
    /// The middles of its sides stay where they are to within a hair.
    public var levelArea: NormalizedRect {
        guard let canvas else { return aperture }
        let middle = scanCenter, width = canvas.scaleX * aperture.width, height = canvas.scaleY * aperture.height
        return NormalizedRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height).clamped()
    }

    /// The middle of the film frame.
    public var scanCenter: NormalizedPoint {
        let middle = NormalizedPoint(x: aperture.x + aperture.width / 2, y: aperture.y + aperture.height / 2)
        return canvas?.scanPoint(for: middle) ?? middle
    }

    /// Whether a point of the scan is part of the film frame.
    public func showsPoint(_ scanPoint: NormalizedPoint) -> Bool {
        let p = canvas?.point(forScanPoint: scanPoint) ?? scanPoint, slack = 1e-6
        return p.x >= aperture.x - slack && p.x <= aperture.maxX + slack
            && p.y >= aperture.y - slack && p.y <= aperture.maxY + slack
    }

    /// Size of a rectangle on the upright scan, for a scan of this size.
    public func size(of rect: NormalizedRect, width: Double, height: Double) -> (width: Double, height: Double) {
        (width: width * (canvas?.scaleX ?? 1) * rect.width, height: height * (canvas?.scaleY ?? 1) * rect.height)
    }

    /// Width / height of a rectangle on the upright scan.
    public func aspect(of rect: NormalizedRect) -> Double {
        let size = size(of: rect, width: scanAspect, height: 1)
        return size.height > 0 ? size.width / size.height : 1
    }
}

extension FrameCrop {
    /// The same part of the photo once its scan has been turned another way
    /// or its frame has been found again. The crop keeps its size as long as
    /// the frame has room for it; a side that reached from edge to edge still
    /// does.
    public func following(
        from old: ScanFraming, to new: ScanFraming, quarterTurns: Int, horizontallyFlipped: Bool
    ) -> FrameCrop {
        guard old != new, old.aperture.width > 0, old.aperture.height > 0,
              new.aperture.width > 0, new.aperture.height > 0 else { return self }
        let isTurned = quarterTurns % 2 != 0
        func shown(_ framing: ScanFraming) -> Double {
            let aspect = framing.aspect(of: framing.aperture)
            return isTurned ? 1 / aspect : aspect
        }
        let rect = resolvedRect(frameAspect: shown(old))
        let local = rect.unoriented(quarterTurns: quarterTurns, horizontallyFlipped: horizontallyFlipped).verticallyFlipped()
        let a = old.aperture, b = new.aperture
        let moved = ScanCanvas.place(
            NormalizedRect(x: a.x + local.x * a.width, y: a.y + local.y * a.height,
                           width: local.width * a.width, height: local.height * a.height),
            from: old.canvas?.level, on: new.canvas?.level)
        let inside = NormalizedRect(x: (moved.x - b.x) / b.width, y: (moved.y - b.y) / b.height,
                                    width: moved.width / b.width, height: moved.height / b.height)
            .verticallyFlipped().oriented(quarterTurns: quarterTurns, horizontallyFlipped: horizontallyFlipped)
        let middle = (x: min(1, max(0, inside.x + inside.width / 2)), y: min(1, max(0, inside.y + inside.height / 2)))
        let isWide = rect.width >= 0.999, isTall = rect.height >= 0.999
        var updated = self
        if let ratio = normalizedRatio(frameAspect: shown(new)) {
            if isWide || isTall {
                updated.rect = Self.largestRect(normalizedRatio: ratio, centeredAt: NormalizedPoint(x: middle.x, y: middle.y))
                return updated
            }
        }
        func room(_ middle: Double) -> Double { 2 * max(0.02, min(middle, 1 - middle)) }
        var width = isWide ? 1 : inside.width, height = isTall ? 1 : inside.height
        // A free crop loses only the side that no longer fits; a fixed shape
        // stays that shape.
        if preset == .free {
            width = isWide ? 1 : min(width, room(middle.x))
            height = isTall ? 1 : min(height, room(middle.y))
        } else {
            let share = min(1, room(middle.x) / width, room(middle.y) / height)
            width *= share
            height *= share
        }
        updated.rect = Self.sanitized(NormalizedRect(
            x: isWide ? 0 : middle.x - width / 2, y: isTall ? 0 : middle.y - height / 2, width: width, height: height))
        return updated
    }
}

extension NormalizedRect {
    public static let wholeFrame = NormalizedRect(x: 0, y: 0, width: 1, height: 1)
}

extension FilmAnalysis {
    /// The film frame on a scan turned by `level`.
    public func frame(on level: ScanLevel?) -> NormalizedRect {
        manualAperture.map { ScanCanvas.place($0, from: manualApertureLevel, on: level) }
            ?? ScanCanvas.place(aperture, from: apertureLevel, on: level)
    }

    /// Notes where a freshly found frame lies. One that was not found is the
    /// middle of the scan, not of the canvas around it.
    public mutating func settle(on canvas: ScanCanvas?) {
        guard let canvas, hasDetectedAperture else { return }
        aperture = canvas.fitted(aperture)
        apertureLevel = canvas.level
    }

    /// Takes over a photo of the old order, where the frame was cut from the
    /// tilted scan, turned and freed from its empty corners by `scale`. What
    /// was left of each frame is that frame on the upright scan, so the photo
    /// looks as before.
    public mutating func adopt(_ level: ScanLevel, scale: (NormalizedRect) -> Double) {
        func moved(_ frame: NormalizedRect) -> NormalizedRect {
            let share = scale(frame)
            return ScanCanvas.place(
                NormalizedRect(x: frame.x + frame.width * (1 - share) / 2, y: frame.y + frame.height * (1 - share) / 2,
                               width: frame.width * share, height: frame.height * share),
                from: nil, on: level)
        }
        if apertureLevel == nil {
            aperture = moved(aperture)
            apertureLevel = level
        }
        if manualApertureLevel == nil, let manual = manualAperture {
            manualAperture = moved(manual)
            manualApertureLevel = level
        }
    }

    /// The same measurements for a renderer that works on the upright scan
    /// and needs the frame only there.
    public func onCanvas(_ frame: NormalizedRect) -> FilmAnalysis {
        var local = self
        if local.manualAperture == nil { local.aperture = frame } else { local.manualAperture = frame }
        return local
    }
}
