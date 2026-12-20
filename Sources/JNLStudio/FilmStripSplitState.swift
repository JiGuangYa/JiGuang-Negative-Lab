import Foundation
import JNLCore
import Observation

enum FilmStripSplitMode: String, CaseIterable, Identifiable {
    case automatic
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "自动识别"
        case .manual: "手动调整"
        }
    }
}

extension FilmStripFrameEdge {
    var title: String {
        switch self {
        case .left: "左边界"
        case .top: "上边界"
        case .right: "右边界"
        case .bottom: "下边界"
        }
    }
}

@MainActor
@Observable
final class FilmStripSplitState {
    var mode: FilmStripSplitMode
    var axis: FilmStripAxis
    var frameCount: Int
    var leadingInset = 0.02
    var trailingInset = 0.02
    var crossInset = 0.0
    var gap = 0.012
    var frames: [FilmStripFrame]
    var selectedFrameNumber = 1
    var activeTemplateID: UUID?
    // Keep the preview axes when an edge edit detaches the layout from its template.
    var layoutCoordinates: FilmStripRAWCoordinates?

    init(draft: FilmStripSplitDraft) {
        let segmentation = draft.automaticSegmentation
        mode = segmentation.hasUsableFrames ? .automatic : .manual
        axis = segmentation.axis
        frameCount = draft.suggestedFrameCount
        frames = segmentation.hasUsableFrames
            ? FilmStripLayout.reindexed(segmentation.frames, axis: segmentation.axis)
            : FilmStripLayout.equalFrames(axis: segmentation.axis, count: draft.suggestedFrameCount)
    }

    func selectMode(_ newMode: FilmStripSplitMode, draft: FilmStripSplitDraft) {
        guard mode != newMode else { return }
        mode = newMode
        activeTemplateID = nil
        if newMode == .automatic, draft.automaticSegmentation.hasUsableFrames {
            layoutCoordinates = nil
            axis = draft.automaticSegmentation.axis
            frames = FilmStripLayout.reindexed(
                draft.automaticSegmentation.frames,
                axis: axis
            )
            frameCount = frames.count
            selectedFrameNumber = min(selectedFrameNumber, frames.count)
        } else if frames.isEmpty {
            regenerateEqualFrames()
        }
    }

    func setAxis(_ value: FilmStripAxis) {
        guard axis != value else { return }
        axis = value
        mode = .manual
        activeTemplateID = nil
        regenerateEqualFrames()
    }

    func setFrameCount(_ value: Int) {
        frameCount = min(24, max(2, value))
        mode = .manual
        activeTemplateID = nil
        selectedFrameNumber = min(selectedFrameNumber, frameCount)
        regenerateEqualFrames()
    }

    func setEqualLayoutParameter(_ keyPath: ReferenceWritableKeyPath<FilmStripSplitState, Double>, to value: Double) {
        self[keyPath: keyPath] = value
        mode = .manual
        activeTemplateID = nil
        regenerateEqualFrames()
    }

    func apply(_ template: FilmStripTemplate, to draft: FilmStripSplitDraft) {
        guard template.hasUsableLayout else { return }
        mode = .manual
        axis = template.axis
        frameCount = template.frames.count
        frames = template.frames(for: draft.previewRAWCoordinates)
        layoutCoordinates = template.rawCoordinates.map { draft.previewRAWCoordinates ?? $0 }
        selectedFrameNumber = min(selectedFrameNumber, frames.count)
        activeTemplateID = template.id
    }

    func moveSelectedEdge(_ edge: FilmStripFrameEdge, to position: Double) {
        move(edge, of: selectedFrameNumber, to: position)
    }

    func move(_ edge: FilmStripFrameEdge, of frameNumber: Int, to position: Double) {
        selectedFrameNumber = min(frames.count, max(1, frameNumber))
        mode = .manual
        activeTemplateID = nil
        frames = FilmStripLayout.movingEdge(
            in: frames,
            axis: axis,
            frameNumber: selectedFrameNumber,
            edge: edge,
            to: position,
            minimumGap: 0.002
        )
    }

    func edgeValue(_ edge: FilmStripFrameEdge) -> Double {
        guard let frame = frames.first(where: { $0.index == selectedFrameNumber }) else { return 0 }
        return switch edge {
        case .left: frame.crop.x
        case .top: frame.crop.maxY
        case .right: frame.crop.maxX
        case .bottom: frame.crop.y
        }
    }

    private func regenerateEqualFrames() {
        layoutCoordinates = nil
        frames = FilmStripLayout.equalFrames(
            axis: axis,
            count: frameCount,
            leadingInset: leadingInset,
            trailingInset: trailingInset,
            crossInset: crossInset,
            gap: gap
        )
    }
}
