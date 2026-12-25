import Foundation

/// Aspect-ratio presets for the picture crop. Ratios are long side : short
/// side; `CropOrientation` decides which side is horizontal.
public enum CropAspectPreset: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    /// The frame's own proportions.
    case original
    case ratio3x2
    case ratio4x3
    case ratio5x4
    case square
    case ratio16x9
    case ratio6x7
    case free
    case paperA
    case film645, film67, film69, film612, film617, xpan, wide56

    /// Nominal long and short sides (mm). Gates vary by camera, so show the
    /// dimensions as well as the name. Sources are the specifications pages
    /// of the listed manuals or brochures.
    public var gate: (long: Double, short: Double)? {
        switch self {
        case .film645: (56, 41.5) // Mamiya 645 Super
        case .film67: (69.5, 56) // Mamiya 7
        case .film69: (82, 56) // Horseman SW 6×9 film holder
        case .film612: (112, 56) // Horseman SW 6×12 film holder
        case .film617: (168, 56) // Fujifilm GX617 Professional
        case .xpan: (65, 24) // XPan panoramic / Mamiya 7 Panorama Kit
        case .wide56: (56, 24) // 35 mm film across a 56 mm square gate
        default: nil
        }
    }

    public var dimensions: String? {
        guard let gate else { return nil }
        return String(format: "%g × %g mm", gate.long, gate.short)
    }

    public static func nearestFilm(to aspect: Double) -> Self? {
        guard aspect.isFinite, aspect > 0 else { return nil }
        let ratio = max(aspect, 1 / aspect)
        // Allow small differences in gate size, but don't suggest a film
        // format just because it happens to be the least bad match.
        func error(_ preset: Self) -> Double { abs(log((preset.longToShort ?? 1) / ratio)) }
        let nearest = allCases.filter { $0.gate != nil }.min { error($0) < error($1) }
        return nearest.flatMap { error($0) <= log(1.04) ? $0 : nil }
    }

    public var usesFormatField: Bool { self == .paperA || gate != nil }

    public var id: String { rawValue }

    /// Long side / short side for fixed ratios; nil for `original` (which
    /// depends on the frame) and `free`.
    public var longToShort: Double? {
        switch self {
        case .ratio3x2: 3.0 / 2.0
        case .ratio4x3: 4.0 / 3.0
        case .ratio5x4: 5.0 / 4.0
        case .square: 1
        case .ratio16x9: 16.0 / 9.0
        case .ratio6x7: 7.0 / 6.0
        case .paperA: sqrt(2)
        case .film645, .film67, .film69, .film612, .film617, .xpan, .wide56: gate.map { $0.long / $0.short }
        case .original, .free: nil
        }
    }

    /// "3:2", "1:1"… for fixed ratios; platform UIs name the other two.
    public var ratioLabel: String? {
        switch self {
        case .ratio3x2: "3:2"
        case .ratio4x3: "4:3"
        case .ratio5x4: "5:4"
        case .square: "1:1"
        case .ratio16x9: "16:9"
        case .ratio6x7: "7:6"
        case .paperA: "A"
        case .film645: "6×4.5"
        case .film67: "6×7"
        case .film69: "6×9"
        case .film612: "6×12"
        case .film617: "6×17"
        case .xpan: "XPan"
        case .wide56: "56:24"
        case .original, .free: nil
        }
    }

    public var isSquare: Bool { self == .square }

    /// Width / height in pixels, or nil when the crop is free.
    /// `frameAspect` is the width / height of the picture being cropped.
    public func pixelAspect(frameAspect: Double, orientation: CropOrientation) -> Double? {
        let long: Double
        switch self {
        case .free:
            return nil
        case .original:
            let aspect = FrameCrop.safeAspect(frameAspect)
            long = max(aspect, 1 / aspect)
        default:
            long = longToShort ?? 1
        }
        return orientation == .landscape ? long : 1 / long
    }
}

public enum CropOrientation: String, CaseIterable, Codable, Hashable, Sendable {
    case landscape
    case portrait

    public var toggled: CropOrientation {
        self == .landscape ? .portrait : .landscape
    }

    /// The orientation that matches a picture of `aspect` (width / height).
    public static func matching(aspect: Double) -> CropOrientation {
        FrameCrop.safeAspect(aspect) >= 1 ? .landscape : .portrait
    }
}

/// Drag handles of the crop rectangle, in display (top-left) terms.
public enum CropHandle: String, CaseIterable, Hashable, Sendable {
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left

    public var isCorner: Bool {
        switch self {
        case .topLeft, .topRight, .bottomRight, .bottomLeft: true
        default: false
        }
    }

    /// The sides it moves.
    public var edges: [FilmApertureEdge] {
        switch self {
        case .topLeft: [.top, .left]
        case .top: [.top]
        case .topRight: [.top, .right]
        case .right: [.right]
        case .bottomRight: [.bottom, .right]
        case .bottom: [.bottom]
        case .bottomLeft: [.bottom, .left]
        case .left: [.left]
        }
    }

    /// Handle position on a unit rectangle (top-left origin).
    public var unitPosition: NormalizedPoint {
        switch self {
        case .topLeft: NormalizedPoint(x: 0, y: 0)
        case .top: NormalizedPoint(x: 0.5, y: 0)
        case .topRight: NormalizedPoint(x: 1, y: 0)
        case .right: NormalizedPoint(x: 1, y: 0.5)
        case .bottomRight: NormalizedPoint(x: 1, y: 1)
        case .bottom: NormalizedPoint(x: 0.5, y: 1)
        case .bottomLeft: NormalizedPoint(x: 0, y: 1)
        case .left: NormalizedPoint(x: 0, y: 0.5)
        }
    }
}

/// A crop of the finished picture: applied after quarter turns, flip,
/// keystone and straightening, inside the detected (or manual) aperture.
///
/// `rect` uses display coordinates — top-left origin, y down — normalized to
/// that corrected picture, so it stays put when the aperture, straighten
/// angle or keystone are refined. Without preserved sprockets the output is
/// cut to `rect`; with them the film edge stays and the picture outside
/// `rect` is covered with the border tone, like a masked print.
public struct FrameCrop: Codable, Hashable, Sendable {
    /// Smallest crop side as a fraction of the picture.
    public static let minimumExtent = 0.05

    /// Old readers see the same rectangle as a free crop. Never put an
    /// additional enum value into their required "aspect" key.
    public var aspect: CropAspectPreset
    public var format: CropAspectPreset?
    public var preset: CropAspectPreset { format ?? aspect }
    public var orientation: CropOrientation
    public var rect: NormalizedRect

    public init(
        aspect: CropAspectPreset = .free,
        orientation: CropOrientation = .landscape,
        rect: NormalizedRect = NormalizedRect(x: 0, y: 0, width: 1, height: 1)
    ) {
        self.aspect = aspect.usesFormatField ? .free : aspect
        self.format = aspect.usesFormatField ? aspect : nil
        self.orientation = orientation
        self.rect = Self.sanitized(rect)
    }

    /// The largest centered crop of `aspect` for a picture of `frameAspect`.
    public static func maximal(
        aspect: CropAspectPreset,
        orientation: CropOrientation,
        frameAspect: Double
    ) -> FrameCrop {
        let ratio = aspect.pixelAspect(frameAspect: frameAspect, orientation: orientation)
            .map { $0 / safeAspect(frameAspect) }
        return FrameCrop(
            aspect: aspect,
            orientation: orientation,
            rect: largestRect(normalizedRatio: ratio, centeredAt: .center)
        )
    }

    /// Normalized width / height that gives the preset's pixel aspect on a
    /// picture of `frameAspect`; nil when free.
    public func normalizedRatio(frameAspect: Double) -> Double? {
        preset.pixelAspect(frameAspect: frameAspect, orientation: orientation)
            .map { $0 / Self.safeAspect(frameAspect) }
    }

    /// Whether the crop removes anything once fitted to the picture.
    public func isEffective(frameAspect: Double) -> Bool {
        let fitted = resolvedRect(frameAspect: frameAspect)
        return fitted.x > 0.000_5 || fitted.y > 0.000_5
            || fitted.width < 0.999 || fitted.height < 0.999
    }

    /// `rect` made valid for a picture of `frameAspect`: inside the picture,
    /// at least `minimumExtent`, and exactly at the preset's ratio (shrunk
    /// around its own center), so renders at any size share the same frame.
    public func resolvedRect(frameAspect: Double) -> NormalizedRect {
        let safe = Self.sanitized(rect)
        guard let ratio = normalizedRatio(frameAspect: frameAspect) else { return safe }
        return Self.fitted(safe, normalizedRatio: ratio)
    }

    /// Switches preset or orientation, keeping the crop as large as possible
    /// near where it was.
    public func changing(
        aspect newAspect: CropAspectPreset? = nil,
        orientation newOrientation: CropOrientation? = nil,
        frameAspect: Double
    ) -> FrameCrop {
        var updated = self
        if let newAspect {
            updated.aspect = newAspect.usesFormatField ? .free : newAspect
            updated.format = newAspect.usesFormatField ? newAspect : nil
        }
        updated.orientation = newOrientation ?? orientation
        guard let ratio = updated.normalizedRatio(frameAspect: frameAspect) else {
            updated.rect = Self.sanitized(rect)
            return updated
        }
        let current = Self.sanitized(rect)
        updated.rect = Self.largestRect(
            normalizedRatio: ratio,
            centeredAt: NormalizedPoint(x: current.x + current.width / 2, y: current.y + current.height / 2)
        )
        return updated
    }

    /// Moves the crop by a display-space delta without leaving the picture.
    public func moved(dx: Double, dy: Double) -> FrameCrop {
        var updated = self
        let current = Self.sanitized(rect)
        updated.rect = NormalizedRect(
            x: min(1 - current.width, max(0, current.x + Self.finite(dx))),
            y: min(1 - current.height, max(0, current.y + Self.finite(dy))),
            width: current.width,
            height: current.height
        )
        return updated
    }

    /// Drags `handle` of `start` to `point` (display coordinates). Corners
    /// anchor the opposite corner; edges keep the opposite edge and, with a
    /// fixed ratio, the perpendicular center line. A free crop keeps its
    /// shape with `keepsShape`; `fromCenter` moves the opposite side as well.
    public func resizing(
        from start: NormalizedRect,
        handle: CropHandle,
        to point: NormalizedPoint,
        frameAspect: Double,
        keepsShape: Bool = false,
        fromCenter: Bool = false
    ) -> FrameCrop {
        var updated = self
        let begin = Self.sanitized(start)
        let target = NormalizedPoint(x: Self.clampUnit(point.x), y: Self.clampUnit(point.y))
        let ratio = normalizedRatio(frameAspect: frameAspect) ?? (keepsShape ? begin.width / begin.height : nil)
        if fromCenter {
            updated.rect = Self.resizeCentered(begin, handle: handle, to: target, ratio: ratio)
        } else if let ratio {
            updated.rect = Self.resizeLocked(begin, handle: handle, to: target, ratio: ratio)
        } else {
            updated.rect = Self.resizeFree(begin, handle: handle, to: target)
        }
        return updated
    }

    /// Follows a quarter-turn or flip of the photo: the crop keeps covering
    /// the same content, and odd turns swap landscape and portrait.
    public func reoriented(
        fromQuarterTurns oldTurns: Int,
        flipped oldFlipped: Bool,
        toQuarterTurns newTurns: Int,
        flipped newFlipped: Bool
    ) -> FrameCrop {
        var updated = self
        // `NormalizedRect.oriented` works on top-left rects; un-orient to the
        // source frame first, then orient with the new state.
        updated.rect = Self.sanitized(
            Self.sanitized(rect)
                .unoriented(quarterTurns: oldTurns, horizontallyFlipped: oldFlipped)
                .oriented(quarterTurns: newTurns, horizontallyFlipped: newFlipped)
        )
        let oddTurn = ((newTurns - oldTurns) % 2 + 2) % 2 == 1
        if oddTurn { updated.orientation = orientation.toggled }
        return updated
    }

    // MARK: - Geometry helpers

    static func safeAspect(_ aspect: Double) -> Double {
        aspect.isFinite && aspect > 0 ? aspect : 1
    }

    static func finite(_ value: Double) -> Double {
        value.isFinite ? value : 0
    }

    static func clampUnit(_ value: Double) -> Double {
        min(1, max(0, finite(value)))
    }

    /// Inside the unit square and at least `minimumExtent` on each side.
    static func sanitized(_ rect: NormalizedRect) -> NormalizedRect {
        let minimum = minimumExtent
        let width = min(1, max(minimum, rect.width.isFinite ? rect.width : 1))
        let height = min(1, max(minimum, rect.height.isFinite ? rect.height : 1))
        return NormalizedRect(
            x: min(1 - width, max(0, finite(rect.x))),
            y: min(1 - height, max(0, finite(rect.y))),
            width: width,
            height: height
        )
    }

    /// Shrinks `rect` around its center to `normalizedRatio` (width/height).
    static func fitted(_ rect: NormalizedRect, normalizedRatio ratio: Double) -> NormalizedRect {
        guard ratio.isFinite, ratio > 0 else { return rect }
        var width = rect.width
        var height = rect.height
        if width / height > ratio {
            width = height * ratio
        } else {
            height = width / ratio
        }
        // The handle-size floor must itself fit: on a very long strip a
        // square narrower than the floor would otherwise come out taller
        // than the picture and be cut to a rectangle.
        let largest = (width: ratio >= 1 ? 1 : ratio, height: ratio >= 1 ? 1 / ratio : 1)
        let smallest = minimumSize(ratio: ratio)
        let floor = (width: min(smallest.width, largest.width), height: min(smallest.height, largest.height))
        if width < floor.width || height < floor.height {
            width = floor.width
            height = floor.height
        }
        let centerX = rect.x + rect.width / 2
        let centerY = rect.y + rect.height / 2
        return NormalizedRect(
            x: min(1 - width, max(0, centerX - width / 2)),
            y: min(1 - height, max(0, centerY - height / 2)),
            width: width,
            height: height
        )
    }

    /// The largest rect of `normalizedRatio` (or the whole picture when
    /// nil) placed as close to `center` as the picture allows.
    static func largestRect(normalizedRatio ratio: Double?, centeredAt center: NormalizedPoint) -> NormalizedRect {
        guard let ratio, ratio.isFinite, ratio > 0 else {
            return NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        }
        let width = ratio >= 1 ? 1 : ratio
        let height = ratio >= 1 ? 1 / ratio : 1
        return NormalizedRect(
            x: min(1 - width, max(0, center.x - width / 2)),
            y: min(1 - height, max(0, center.y - height / 2)),
            width: width,
            height: height
        )
    }

    /// The smallest allowed size at a ratio: the short side is `minimumExtent`.
    static func minimumSize(ratio: Double) -> (width: Double, height: Double) {
        if ratio >= 1 {
            return (minimumExtent * ratio, minimumExtent)
        }
        return (minimumExtent, minimumExtent / ratio)
    }

    static func resizeFree(_ start: NormalizedRect, handle: CropHandle, to point: NormalizedPoint) -> NormalizedRect {
        let minimum = minimumExtent
        var left = start.x
        var top = start.y
        var right = start.maxX
        var bottom = start.maxY
        switch handle {
        case .topLeft, .left, .bottomLeft:
            left = min(right - minimum, point.x)
        case .topRight, .right, .bottomRight:
            right = max(left + minimum, point.x)
        default:
            break
        }
        switch handle {
        case .topLeft, .top, .topRight:
            top = min(bottom - minimum, point.y)
        case .bottomLeft, .bottom, .bottomRight:
            bottom = max(top + minimum, point.y)
        default:
            break
        }
        return sanitized(NormalizedRect(x: left, y: top, width: right - left, height: bottom - top))
    }

    /// Both sides of the dragged axis move; the crop stays around its center.
    static func resizeCentered(
        _ start: NormalizedRect,
        handle: CropHandle,
        to point: NormalizedPoint,
        ratio: Double?
    ) -> NormalizedRect {
        let centerX = start.x + start.width / 2
        let centerY = start.y + start.height / 2
        let unit = handle.unitPosition
        // Past the center the crop stops at its smallest size.
        let pointerWidth = unit.x == 0.5 ? nil : 2 * (unit.x == 0 ? centerX - point.x : point.x - centerX)
        let pointerHeight = unit.y == 0.5 ? nil : 2 * (unit.y == 0 ? centerY - point.y : point.y - centerY)
        let roomWidth = 2 * min(centerX, 1 - centerX)
        let roomHeight = 2 * min(centerY, 1 - centerY)
        var width: Double
        var height: Double
        if let ratio {
            let floor = min(minimumSize(ratio: ratio).height, roomHeight, roomWidth / ratio)
            let wanted = max(pointerHeight ?? 0, (pointerWidth ?? 0) / ratio)
            height = max(floor, min(wanted, roomHeight, roomWidth / ratio))
            width = height * ratio
        } else {
            width = pointerWidth.map { max(minimumExtent, min($0, roomWidth)) } ?? start.width
            height = pointerHeight.map { max(minimumExtent, min($0, roomHeight)) } ?? start.height
        }
        width = min(1, width)
        height = min(1, height)
        return NormalizedRect(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height)
    }

    static func resizeLocked(
        _ start: NormalizedRect,
        handle: CropHandle,
        to point: NormalizedPoint,
        ratio: Double
    ) -> NormalizedRect {
        let floor = minimumSize(ratio: ratio)
        if handle.isCorner {
            let movesLeft = handle == .topLeft || handle == .bottomLeft
            let movesUp = handle == .topLeft || handle == .topRight
            let anchorX = movesLeft ? start.maxX : start.x
            let anchorY = movesUp ? start.maxY : start.y
            let pointerWidth = movesLeft ? anchorX - point.x : point.x - anchorX
            let pointerHeight = movesUp ? anchorY - point.y : point.y - anchorY
            // The axis that asks for the larger crop wins, like most editors.
            var height = max(pointerHeight, pointerWidth / ratio)
            let roomWidth = movesLeft ? anchorX : 1 - anchorX
            let roomHeight = movesUp ? anchorY : 1 - anchorY
            height = min(height, roomHeight, roomWidth / ratio)
            height = max(height, min(floor.height, roomHeight, roomWidth / ratio))
            let width = height * ratio
            return NormalizedRect(
                x: movesLeft ? anchorX - width : anchorX,
                y: movesUp ? anchorY - height : anchorY,
                width: width,
                height: height
            )
        }

        let horizontal = handle == .left || handle == .right
        if horizontal {
            let anchorX = handle == .left ? start.maxX : start.x
            let centerY = start.y + start.height / 2
            let roomWidth = handle == .left ? anchorX : 1 - anchorX
            let roomHeight = 2 * min(centerY, 1 - centerY)
            var width = handle == .left ? anchorX - point.x : point.x - anchorX
            width = min(width, roomWidth, roomHeight * ratio)
            width = max(width, min(floor.width, roomWidth, roomHeight * ratio))
            let height = width / ratio
            return NormalizedRect(
                x: handle == .left ? anchorX - width : anchorX,
                y: centerY - height / 2,
                width: width,
                height: height
            )
        }

        let anchorY = handle == .top ? start.maxY : start.y
        let centerX = start.x + start.width / 2
        let roomHeight = handle == .top ? anchorY : 1 - anchorY
        let roomWidth = 2 * min(centerX, 1 - centerX)
        var height = handle == .top ? anchorY - point.y : point.y - anchorY
        height = min(height, roomHeight, roomWidth / ratio)
        height = max(height, min(floor.height, roomHeight, roomWidth / ratio))
        let width = height * ratio
        return NormalizedRect(
            x: centerX - width / 2,
            y: handle == .top ? anchorY - height : anchorY,
            width: width,
            height: height
        )
    }
}

extension FilmAdjustments {
    /// The crop actually rendered for a picture of `frameAspect`, or nil
    /// when there is none or it keeps the whole picture.
    public func effectiveCrop(frameAspect: Double) -> NormalizedRect? {
        guard let crop, crop.isEffective(frameAspect: frameAspect) else { return nil }
        return crop.resolvedRect(frameAspect: frameAspect)
    }
}
