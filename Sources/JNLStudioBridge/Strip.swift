import Foundation
import JNLCore
import JNLStudio

extension StudioBridge {
    /// A sheet owns a single Studio split state. The UI sends edits against
    /// that draft, never the sensor rectangles from a saved template.
    func stripLayout() -> StripLayout? {
        guard let draft = store.filmStripSplitDraft else { splitState = nil; return nil }
        let state = splitState ?? FilmStripSplitState(draft: draft)
        splitState = state
        let templates = store.allFilmStripTemplates
        return StripLayout(axis: state.axis, frames: state.frames, templateID: state.activeTemplate(in: templates)?.id,
            recommendedTemplateID: store.recommendedFilmStripTemplate(for: draft)?.id,
            orientationWarning: state.needsOrientationWarning(for: draft, in: templates),
            automatic: state.mode == .automatic, batchPerStrip: state.batchMode == .automaticPerStrip,
            count: state.frameCount,
            leading: state.leadingInset, trailing: state.trailingInset, cross: state.crossInset, gap: state.gap,
            targetCount: draft.targetCount, replacing: draft.replacingFrameCount, canCommit: state.canCommit)
    }

    func editStrip(_ c: EditStripCommand) throws {
        guard c.revision == stripRevision, let draft = store.filmStripSplitDraft,
              let state = splitState else { throw StudioError.invalid }
        if let perStrip = c.batchPerStrip {
            state.setBatchMode(perStrip ? .automaticPerStrip : .sharedLayout, draft: draft)
        } else if let id = c.templateID {
            guard let template = store.allFilmStripTemplates.first(where: { $0.id == id }), template.hasUsableLayout
            else { throw StudioError.invalid }
            state.apply(template, to: draft)
        } else if let automatic = c.automatic {
            state.selectMode(automatic ? .automatic : .manual, draft: draft)
        } else if let axis = c.axis {
            state.setAxis(axis)
        } else if let count = c.count {
            state.setFrameCount(count)
        } else if let value = c.leading, StudioOptions.stripInsets.contains(value) {
            state.setEqualLayoutParameter(\.leadingInset, to: value)
        } else if let value = c.trailing, StudioOptions.stripInsets.contains(value) {
            state.setEqualLayoutParameter(\.trailingInset, to: value)
        } else if let value = c.cross, StudioOptions.stripCrossInsets.contains(value) {
            state.setEqualLayoutParameter(\.crossInset, to: value)
        } else if let value = c.gap, StudioOptions.stripGaps.contains(value) {
            state.setEqualLayoutParameter(\.gap, to: value)
        } else if let edge = c.edge, let frame = c.frame, let position = c.position,
                  state.frames.contains(where: { $0.index == frame }), StudioOptions.stripEdges.contains(position) {
            state.move(edge, of: frame, to: position)
        } else { throw StudioError.invalid }
    }
}
