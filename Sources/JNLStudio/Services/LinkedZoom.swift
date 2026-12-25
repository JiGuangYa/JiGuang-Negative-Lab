import Foundation
import JNLCore

/// Zoom and pan of one pane. The offset is a share of the fitted picture, so
/// linked panes show the same place even when their pictures differ in size.
package struct PaneZoom: Equatable {
    package private(set) var scale: CGFloat = 1
    package private(set) var offset = CGSize()

    package init() {}
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scale == rhs.scale && lhs.offset.width == rhs.offset.width && lhs.offset.height == rhs.offset.height
    }

    package var isFit: Bool { scale == 1 }

    /// `anchor` is a share of the fitted picture from its centre; what lies
    /// under it stays there.
    package mutating func zoom(to value: CGFloat, limit: CGFloat, at anchor: CGSize = CGSize()) {
        let next = min(max(1, limit), max(1, value))
        let ratio = next / scale
        scale = next
        move(to: CGSize(width: anchor.width - (anchor.width - offset.width) * ratio,
                        height: anchor.height - (anchor.height - offset.height) * ratio))
    }

    package mutating func move(to value: CGSize) {
        let limit = max(0, scale - 1) / 2
        offset = CGSize(width: min(limit, max(-limit, value.width)), height: min(limit, max(-limit, value.height)))
    }

    /// Top-left, normalized to the whole picture.
    package func visibleRect(fitted: CGSize, container: CGSize) -> CGRect {
        let width = fitted.width * scale
        let height = fitted.height * scale
        guard width > 0, height > 0 else { return CGRect() }
        return studioRect(
            x: 0.5 - offset.width / scale - container.width / width / 2,
            y: 0.5 - offset.height / scale - container.height / height / 2,
            width: container.width / width, height: container.height / height
        ).clipped(to: studioRect(x: 0, y: 0, width: 1, height: 1))
    }
}

/// One zoom for all photos next to each other. A photo that was scanned a
/// little apart can be moved alone; it keeps that distance while all move.
/// `ui/src/linkedZoom.ts` does the same on Windows.
package struct SurveyZoom: Equatable {
    /// A share of the whole picture, whatever the zoom.
    private struct Nudge: Equatable { var x: CGFloat, y: CGFloat }

    package private(set) var shared = PaneZoom()
    private var nudges: [UUID: Nudge] = [:]

    package init() {}

    package var isFit: Bool { shared.isFit }
    package var isAligned: Bool { nudges.isEmpty }

    package func pane(_ id: UUID) -> PaneZoom {
        guard let nudge = nudges[id] else { return shared }
        var pane = shared
        pane.move(to: CGSize(width: shared.offset.width + nudge.x * shared.scale, height: shared.offset.height + nudge.y * shared.scale))
        return pane
    }

    package static func limit(actual: CGFloat) -> CGFloat { max(6, 2 * actual) }

    /// `actual` is the scale at which the photo `id` shows its own pixels.
    package mutating func zoom(to scale: CGFloat, actual: CGFloat, at anchor: CGSize = CGSize(), in id: UUID) {
        var pane = pane(id)
        pane.zoom(to: scale, limit: Self.limit(actual: actual), at: anchor)
        follow(pane, id)
    }

    /// Between the whole photo and 100 %. A photo that is already shown pixel
    /// for pixel doubles instead.
    package mutating func toggle(actual: CGFloat, at anchor: CGSize = CGSize(), in id: UUID) {
        if isFit { zoom(to: actual > 1.05 ? actual : 2, actual: actual, at: anchor, in: id) } else { shared = PaneZoom() }
    }

    package mutating func move(_ id: UUID, to offset: CGSize, alone: Bool) {
        guard !isFit else { return }
        var pane = pane(id)
        pane.move(to: offset)
        guard alone else { return follow(pane, id) }
        let nudge = Nudge(x: (pane.offset.width - shared.offset.width) / pane.scale,
                          y: (pane.offset.height - shared.offset.height) / pane.scale)
        nudges[id] = abs(nudge.x) + abs(nudge.y) < 1e-6 ? nil : nudge
    }

    package mutating func realign() { nudges = [:] }

    private mutating func follow(_ pane: PaneZoom, _ id: UUID) {
        let nudge = nudges[id] ?? Nudge(x: 0, y: 0)
        shared = pane
        shared.move(to: CGSize(width: pane.offset.width - nudge.x * pane.scale, height: pane.offset.height - nudge.y * pane.scale))
    }
}

/// Lets two photos of the survey fetch their detail at a time, the selected
/// one first. Whoever is cancelled leaves the line.
@MainActor final class SurveyDetailQueue {
    static let limit = 2
    private var running = 0
    private var number = 0
    private var waiting: [(number: Int, asset: UUID, turn: CheckedContinuation<Void, any Error>)] = []

    func run<Value>(_ asset: UUID, selected: @escaping @MainActor () -> UUID?, _ work: () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        number += 1
        let ticket = number
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                waiting.append((ticket, asset, $0))
                // All photos ask in one go; the selected one may be the last.
                Task {
                    try? await Task.sleep(for: .milliseconds(20))
                    advance(selected())
                }
            }
        } onCancel: {
            Task { @MainActor in self.leave(ticket) }
        }
        defer {
            running -= 1
            advance(selected())
        }
        try Task.checkCancellation()
        return try await work()
    }

    private func advance(_ selected: UUID?) {
        while running < Self.limit, !waiting.isEmpty {
            let next = waiting.remove(at: waiting.firstIndex { $0.asset == selected } ?? 0)
            running += 1
            next.turn.resume()
        }
    }

    private func leave(_ ticket: Int) {
        guard let index = waiting.firstIndex(where: { $0.number == ticket }) else { return }
        waiting.remove(at: index).turn.resume(throwing: CancellationError())
    }
}

package extension LibraryStore {
    /// `comparisonDetail` for a photo of the survey, when it is its turn.
    func surveyDetail(_ render: ComparisonRender, targetLongEdge: CGFloat, rect: CGRect) async throws -> StudioDetailRegion<StudioImage> {
        try await surveyDetails.run(render.asset.id, selected: { [weak self] in self?.selectedAssetID }) {
            try await comparisonDetail(render, targetLongEdge: targetLongEdge, rect: rect)
        }
    }

    /// The finished photo at 100 %, once that is known without reading the file.
    func finishedPixelSize(of id: UUID) -> CGSize? {
        guard let asset = asset(withID: id), let metadata = knownMetadata(of: asset) else { return nil }
        return StudioGeometry.detailPixelSize(metadata: metadata, asset: asset)
    }
}
