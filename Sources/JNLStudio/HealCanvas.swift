import Foundation
import JNLCore

/// Input coordinates are relative to the fitted image, before magnification.
/// Keep the same screen-space hit targets and stroke simplification at every zoom.
package struct HealCanvas {
    package let canvas: CGSize
    package let unit: CGFloat
    private let mapper: PreviewCoordinateMapper

    package init(canvas: CGSize, zoom: CGFloat, mapper: PreviewCoordinateMapper) {
        self.canvas = canvas
        self.unit = 1 / max(zoom, 0.01)
        self.mapper = mapper
    }

    package enum DragKind {
        case brush
        case target(id: UUID, startAnchor: CGPoint)
        case source(id: UUID, startSource: CGPoint)
    }

    package struct SpotShape {
        package let id: UUID
        package let path: [CGPoint]
        package let source: [CGPoint]
        package let radius: CGFloat
        package let outline: HealSpotStyle
    }

    package func hitTest(_ start: CGPoint, shapes: [SpotShape], selectedID: UUID?) -> DragKind {
        // The selected source circle sits above all target paths.
        if let selected = shapes.first(where: { $0.id == selectedID }),
           let handle = selected.source.first,
           hypot(start.x - handle.x, start.y - handle.y) <= max(selected.radius, 9 * unit) {
            return .source(id: selected.id, startSource: handle)
        }
        if let hit = shapes.last(where: { distance(start, to: $0.path) <= max($0.radius, 7 * unit) }),
           let anchor = hit.path.first {
            return .target(id: hit.id, startAnchor: anchor)
        }
        return .brush
    }

    @MainActor
    package func update(
        _ kind: DragKind, location: CGPoint, translation: CGSize,
        brush: CGFloat, stroke: inout [CGPoint], in store: LibraryStore
    ) {
        func translated(_ point: CGPoint) -> NormalizedPoint {
            sourcePoint(CGPoint(x: point.x + translation.width, y: point.y + translation.height))
        }

        switch kind {
        case .brush:
            if let last = stroke.last,
               hypot(location.x - last.x, location.y - last.y) >= max(2 * unit, brush * 0.35) {
                stroke.append(location)
            }
        case .target(let id, let startAnchor):
            guard hypot(translation.width, translation.height) > 2 * unit else { return }
            store.moveHealSpot(id, anchor: translated(startAnchor))
        case .source(let id, let startSource):
            guard hypot(translation.width, translation.height) > unit else { return }
            store.setHealSpotSource(id, source: translated(startSource))
        }
    }

    package func sourceStroke(_ stroke: [CGPoint], brush: CGFloat) -> [NormalizedPoint] {
        guard let first = stroke.first else { return [] }
        var length: CGFloat = 0
        for index in stroke.indices.dropFirst() {
            length += hypot(stroke[index].x - stroke[index - 1].x, stroke[index].y - stroke[index - 1].y)
        }
        if length < max(3 * unit, brush * 0.6) {
            return [sourcePoint(first)]
        }
        return stroke.map(sourcePoint)
    }

    package func shape(for spot: HealSpot) -> SpotShape {
        let offset = spot.sourceOffset
        let radii = mapper.displayRadii(
            forSourceRadii: mapper.sourceRadii(forShortSideFraction: spot.radius),
            at: spot.anchor
        )
        return SpotShape(
            id: spot.id,
            path: spot.points.map { displayPoint($0) },
            source: spot.points.map {
                displayPoint(NormalizedPoint(x: $0.x + offset.x, y: $0.y + offset.y))
            },
            radius: CGFloat(radii.x) * canvas.width,
            outline: HealSpotStyle(spot)
        )
    }

    package func brushRadius(_ fraction: Double) -> CGFloat {
        let radii = mapper.displayRadii(forSourceRadii: mapper.sourceRadii(forShortSideFraction: fraction))
        return max(2, CGFloat(radii.x) * canvas.width)
    }

    private func displayPoint(_ source: NormalizedPoint) -> CGPoint {
        let display = mapper.displayPoint(forSourcePoint: source)
        return CGPoint(x: display.x * canvas.width, y: display.y * canvas.height)
    }

    private func sourcePoint(_ point: CGPoint) -> NormalizedPoint {
        mapper.sourcePoint(forDisplayPoint: NormalizedPoint(
            x: Double(point.x / max(canvas.width, 1)),
            y: Double(point.y / max(canvas.height, 1))
        ))
    }

    private func distance(_ point: CGPoint, to path: [CGPoint]) -> CGFloat {
        guard let first = path.first else { return .infinity }
        guard path.count > 1 else { return hypot(point.x - first.x, point.y - first.y) }
        var best = CGFloat.infinity
        for index in 1..<path.count {
            let a = path[index - 1]
            let b = path[index]
            let vx = b.x - a.x
            let vy = b.y - a.y
            let lengthSquared = vx * vx + vy * vy
            let t = lengthSquared > 0 ? min(1, max(0, ((point.x - a.x) * vx + (point.y - a.y) * vy) / lengthSquared)) : 0
            best = min(best, hypot(point.x - (a.x + t * vx), point.y - (a.y + t * vy)))
        }
        return best
    }
}
