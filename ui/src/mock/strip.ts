import type { EditStripCommand, FilmStripFrame, StripLayout, StudioState } from '../bridge/generated/studio'
import { equalFrames } from '../bridge/helpers'
import { resized, type Edge } from '../Geometry'
import { clamp } from '../design/Controls'

export function moveEdge(frames: FilmStripFrame[], index: number, edge: Edge, v: number, vertical: boolean) {
  const before = frames[index - 1]?.crop,
    after = frames[index + 1]?.crop
  const pos = clamp(
    v,
    ...(vertical
      ? ([
          edge === 'bottom' && after ? after.y + after.height + 0.001 : 0,
          edge === 'top' && before ? before.y - 0.001 : 1,
        ] as const)
      : ([
          edge === 'left' && before ? before.x + before.width + 0.001 : 0,
          edge === 'right' && after ? after.x - 0.001 : 1,
        ] as const)),
  )
  const { x, y, width, height } = frames[index].crop,
    from = { x: edge === 'left' ? x : x + width, y: edge === 'bottom' ? y : y + height }
  return frames.map((f, i) => (i !== index ? f : { ...f, crop: resized(f.crop, edge, { x: pos, y: pos }, from, 0.02) }))
}

export function simulatedLayout(s: StudioState, c?: EditStripCommand): StripLayout {
  const auto = s.stripAnalyses[s.selectedAssetID!]
  const prev = s.stripLayout
  const recommended = s.filmStripTemplates.findLast(
    (item) => item.axis === auto?.axis && item.frames.length === auto.frames.length,
  )
  if (prev && c?.batchPerStrip !== undefined) {
    if (!c.batchPerStrip || prev.targetCount < 2)
      return prev.frames.length ? { ...prev, batchPerStrip: false } : simulatedLayout(s)
    return { ...simulatedLayout(s), batchPerStrip: true, automatic: true, frames: auto?.frames ?? [] }
  }
  if (!c || !prev || c.automatic) return {
    recommendedTemplateID: recommended?.id,
    batchPerStrip: false,
    automatic: !!auto, frames: auto?.frames ?? equalFrames(4), count: auto?.frames.length ?? 4,
    axis: auto?.axis ?? 'horizontal', leading: 0.012, trailing: 0.012, cross: 0.08, gap: 0.012,
    canCommit: true, orientationWarning: false, targetCount: s.selectedAssetIDs.length,
    replacing: s.rolls.flatMap((r) => r.assets).filter((a) => s.selectedAssetIDs.includes(a.sourceAssetID ?? '')).length,
  }
  const template = s.filmStripTemplates.find((t) => t.id === c.templateID)
  const next = { ...prev, ...c, automatic: false, batchPerStrip: false, templateID: template?.id }
  if (template) return { ...next, frames: template.frames, count: template.frames.length, axis: template.axis }
  if (c.edge) next.frames = moveEdge(prev.frames, c.frame! - 1, c.edge, c.position!, prev.axis === 'vertical')
  else if (c.automatic === undefined || !prev.frames.length) next.frames = equalFrames(next.count, next.axis === 'vertical', next.leading, next.trailing, next.cross, next.gap)
  return next
}
