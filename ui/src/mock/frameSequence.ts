import type { FilmAsset, FrameSequenceSettings, FrameSequenceState } from '../bridge/generated/studio'
import { sequenceBounds, sizes } from '../bridge/generated/spec'
import { pictureOf } from './geometry'

// Browser fixtures have no Swift host. The shipping UI gets its exact
// dimensions and its finished preview directly from the store.
export function sequenceLayout(photos: FilmAsset[], settings: FrameSequenceSettings, edge = Infinity) {
  const column = settings.vertical
  const frames = photos.map((a) => {
    const scan = a.originalFileInfo!
    return pictureOf(a, {
      width: scan.width * (a.sourceCrop?.width ?? 1),
      height: scan.height * (a.sourceCrop?.height ?? 1),
    }, 'finished')
  })
  const side = Math.min(...frames.map((p) => column ? p.width : p.height))
  const gap = side * settings.gap / 100
  const lengths = frames.map((p) => side * (column ? p.height / p.width : p.width / p.height))
  const total = lengths.reduce((a, b) => a + b) + (lengths.length - 1) * gap
  const scale = Math.min(1, Math.min(edge, settings.longEdge ?? Infinity) / Math.max(total, side))
  const at = (x: number) => Math.round(x * scale)
  let offset = 0
  const cells = lengths.map((length) => {
    const start = at(offset), extent = at(offset + length) - start
    offset += length + gap
    return column ? [0, start, at(side), extent] : [start, 0, extent, at(side)]
  })
  return { width: at(column ? side : total), height: at(column ? total : side), cells }
}

export function sequenceState(photos: FilmAsset[], draft: FrameSequenceState): FrameSequenceState {
  const { width, height } = sequenceLayout(photos, draft.settings)
  if (Math.max(width, height) > sequenceBounds.edge || width * height > sequenceBounds.pixels) {
    if (!draft.revision && !draft.settings.longEdge)
      return sequenceState(photos, { ...draft, settings: { ...draft.settings, longEdge: sizes[0] } })
    return { ...draft, width: undefined, height: undefined, problem: [{ key: 'sequence.large', arguments: [] }] }
  }
  return { ...draft, width, height, problem: undefined }
}
