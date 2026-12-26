import Foundation
import JNLCore
import Observation

package enum FilmStripBatchMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case sharedLayout
    case automaticPerStrip

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .sharedLayout: L10n.catalogueTitle("split.sharedLayout", fallback: "共用当前布局")
        case .automaticPerStrip: L10n.catalogueTitle("split.automaticPerStrip", fallback: "逐条自动识别")
        }
    }
}

package enum FilmStripSplitMode: String, CaseIterable, Identifiable {
    case automatic
    case manual

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .automatic: L10n.text("自动识别")
        case .manual: L10n.text("手动调整")
        }
    }
}

package extension FilmStripFrameEdge {
    /// View coordinates grow downwards, while strip crops start at the lower left.
    func position(at point: CGPoint, imageSize: CGSize, origin: CGPoint) -> Double {
        switch self {
        case .left, .right: Double((point.x - origin.x) / max(1, imageSize.width))
        case .top, .bottom: 1 - Double((point.y - origin.y) / max(1, imageSize.height))
        }
    }

    var title: String {
        switch self {
        case .left: L10n.text("左边界")
        case .top: L10n.text("上边界")
        case .right: L10n.text("右边界")
        case .bottom: L10n.text("下边界")
        }
    }
}

@MainActor
@Observable
package final class FilmStripSplitState {
    package private(set) var batchMode: FilmStripBatchMode = .sharedLayout
    package var mode: FilmStripSplitMode
    package var axis: FilmStripAxis
    package var frameCount: Int
    package var leadingInset = 0.02
    package var trailingInset = 0.02
    package var crossInset = 0.0
    package var gap = 0.012
    package var frames: [FilmStripFrame]
    package var selectedFrameNumber = 1
    private var appliedTemplate: FilmStripTemplate?
    package var activeTemplateID: UUID? { appliedTemplate?.id }
    // Keep the preview axes when an edge edit detaches the layout from its template.
    package var layoutCoordinates: FilmStripRAWCoordinates?

    package init(draft: FilmStripSplitDraft) {
        let segmentation = draft.automaticSegmentation
        mode = segmentation.hasUsableFrames ? .automatic : .manual
        axis = segmentation.axis
        frameCount = draft.suggestedFrameCount
        frames = segmentation.hasUsableFrames
            ? FilmStripLayout.reindexed(segmentation.frames, axis: segmentation.axis)
            : FilmStripLayout.equalFrames(axis: segmentation.axis, count: draft.suggestedFrameCount)
    }

    package func setBatchMode(_ newMode: FilmStripBatchMode, draft: FilmStripSplitDraft) {
        batchMode = draft.isBatch ? newMode : .sharedLayout
        if batchMode == .automaticPerStrip {
            appliedTemplate = nil
            mode = .automatic
            showAutomaticFrames(draft)
        } else if frames.isEmpty {
            mode = .manual
            regenerateEqualFrames()
        }
    }

    private func showAutomaticFrames(_ draft: FilmStripSplitDraft) {
        let segmentation = draft.automaticSegmentation
        layoutCoordinates = nil
        axis = segmentation.axis
        frameCount = draft.suggestedFrameCount
        selectedFrameNumber = min(selectedFrameNumber, frameCount)
        // An unsuccessful primary strip will be skipped. Never show equal
        // divisions or a previous template as if they were detections.
        frames = segmentation.hasUsableFrames ? FilmStripLayout.reindexed(segmentation.frames, axis: axis) : []
    }

    package func selectMode(_ newMode: FilmStripSplitMode, draft: FilmStripSplitDraft) {
        guard mode != newMode else { return }
        batchMode = .sharedLayout
        mode = newMode
        appliedTemplate = nil
        if newMode == .automatic, draft.automaticSegmentation.hasUsableFrames {
            showAutomaticFrames(draft)
        } else if frames.isEmpty {
            regenerateEqualFrames()
        }
    }

    package func setAxis(_ value: FilmStripAxis) {
        guard axis != value else { return }
        axis = value
        mode = .manual
        appliedTemplate = nil
        regenerateEqualFrames()
    }

    package func setFrameCount(_ value: Int) {
        let counts = StudioOptions.stripCounts
        frameCount = min(counts.upperBound, max(counts.lowerBound, value))
        mode = .manual
        appliedTemplate = nil
        selectedFrameNumber = min(selectedFrameNumber, frameCount)
        regenerateEqualFrames()
    }

    package func setEqualLayoutParameter(_ keyPath: ReferenceWritableKeyPath<FilmStripSplitState, Double>, to value: Double) {
        self[keyPath: keyPath] = value
        mode = .manual
        appliedTemplate = nil
        regenerateEqualFrames()
    }

    package func apply(_ template: FilmStripTemplate, to draft: FilmStripSplitDraft) {
        guard template.hasUsableLayout else { return }
        batchMode = .sharedLayout
        mode = .manual
        axis = template.axis
        frameCount = template.frames.count
        frames = template.frames(for: draft.previewRAWCoordinates)
        layoutCoordinates = template.rawCoordinates.map { draft.previewRAWCoordinates ?? $0 }
        selectedFrameNumber = min(selectedFrameNumber, frames.count)
        appliedTemplate = template
    }

    package func moveSelectedEdge(_ edge: FilmStripFrameEdge, to position: Double) {
        move(edge, of: selectedFrameNumber, to: position)
    }

    package func move(_ edge: FilmStripFrameEdge, of frameNumber: Int, to position: Double) {
        guard !frames.isEmpty else { return }
        batchMode = .sharedLayout
        selectedFrameNumber = min(frames.count, max(1, frameNumber))
        mode = .manual
        appliedTemplate = nil
        frames = FilmStripLayout.movingEdge(
            in: frames,
            axis: axis,
            frameNumber: selectedFrameNumber,
            edge: edge,
            to: position,
            minimumGap: 0.002
        )
    }

    package func edgeValue(_ edge: FilmStripFrameEdge) -> Double {
        guard let frame = frames.first(where: { $0.index == selectedFrameNumber }) else { return 0 }
        return switch edge {
        case .left: frame.crop.x
        case .top: frame.crop.maxY
        case .right: frame.crop.maxX
        case .bottom: frame.crop.y
        }
    }

    private func regenerateEqualFrames() {
        batchMode = .sharedLayout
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

package extension FilmStripSplitState {
    var canCommit: Bool { batchMode == .automaticPerStrip || FilmStripLayout.isUsable(frames, axis: axis) }

    func activeTemplate(in templates: [FilmStripTemplate]) -> FilmStripTemplate? {
        // Import can replace a layout under the same ID. Never commit new
        // rectangles while the preview still displays the previous ones.
        guard let appliedTemplate else { return nil }
        return templates.first {
            $0.id == appliedTemplate.id && $0.axis == appliedTemplate.axis
                && $0.rawCoordinates == appliedTemplate.rawCoordinates && $0.frames == appliedTemplate.frames
        }
    }

    nonisolated static func displayRect(
        _ crop: NormalizedRect,
        imageSize: CGSize,
        origin: CGPoint
    ) -> CGRect {
        let displayCrop = crop.verticallyFlipped()
        return studioRect(
            x: origin.x + imageSize.width * displayCrop.x,
            y: origin.y + imageSize.height * displayCrop.y,
            width: imageSize.width * displayCrop.width,
            height: imageSize.height * displayCrop.height
        )
    }

    func needsOrientationWarning(for draft: FilmStripSplitDraft, in templates: [FilmStripTemplate]) -> Bool {
        guard let template = activeTemplate(in: templates) else { return false }
        return template.rawCoordinates == nil && !draft.rawCoordinates.isEmpty
    }

    func saveTemplate(in store: LibraryStore) {
        guard FilmStripLayout.isUsable(frames, axis: axis) else { return }
        store.saveFilmStripTemplateWithPrompt(axis: axis, frames: frames) { [weak self] template in
            guard self?.batchMode == .sharedLayout else { return }
            self?.appliedTemplate = template
            self?.layoutCoordinates = template.rawCoordinates
        }
    }

    func commitTitle(for draft: FilmStripSplitDraft) -> String {
        if draft.isBatch && batchMode == .automaticPerStrip {
            return String(format: L10n.catalogueTitle("split.batchAutoCreate", fallback: "逐条自动分割 %@ 张"),
                          String(draft.targetCount))
        }
        let total = frames.count * max(1, draft.targetCount)
        return L10n.text("创建 %@ 个画格", total)
    }

    func commit(_ draft: FilmStripSplitDraft, in store: LibraryStore) {
        guard canCommit else { return }
        if draft.isBatch && batchMode == .automaticPerStrip {
            store.commitAutomaticBatchFilmStrips(from: draft)
            return
        }
        // Map the original rectangles once per target in a mixed batch.
        let template = activeTemplate(in: store.allFilmStripTemplates)
        store.commitFilmStripFrames(
            sourceAssetIDs: draft.targetSourceAssetIDs,
            axis: axis,
            frames: template?.frames ?? frames,
            rawCoordinates: template?.rawCoordinates ?? layoutCoordinates
        )
    }
}
