import type {
  AutoLevelCommand,
  AutoLevelState,
  FilmAsset,
  LevelFrameState,
  LevelReference,
} from '../bridge/generated/studio'

/** What a look at the frame would find: nothing, level, or some tilt. */
const angles = [1.4, -2.1, 0, 0.8, undefined, -0.6, 3.2, 0, 1.1, -1.7]
const found = new Map<string, number | undefined>()

function judge(frame: LevelFrameState, reference: LevelReference): LevelFrameState {
  const angle = found.get(frame.id),
    by: LevelReference = reference === 'automatic' ? 'picture' : reference
  if (angle === undefined || reference === 'frame')
    return { ...frame, status: 'unknown', turn: undefined, reference: undefined, isIncluded: false, lines: [] }
  const turn = angle - frame.current,
    tilted = Math.abs(turn) >= 0.15,
    rise = Math.tan((-angle * Math.PI) / 180) / 1.5
  return {
    ...frame,
    status: tilted ? 'tilted' : 'level',
    turn,
    reference: by,
    isIncluded: tilted && !frame.current,
    lines: [{ x1: 0.08, y1: 0.46 - rise * 0.42, x2: 0.92, y2: 0.46 + rise * 0.42 }],
  }
}
export function openLevel(photos: FilmAsset[], title: string): AutoLevelState {
  photos.forEach((p, i) => found.set(p.id, angles[i % angles.length]))
  return {
    title,
    leftOut: 0,
    reference: 'automatic',
    frames: photos.map((p) => ({
      id: p.id,
      status: 'waiting',
      current: p.adjustments.straightenDegrees ?? 0,
      isIncluded: false,
      lines: [],
    })),
  }
}
export function lookAtNext(s: AutoLevelState): AutoLevelState | undefined {
  const next = s.frames.findIndex((f) => f.status === 'waiting')
  return next < 0 ? undefined : { ...s, frames: s.frames.map((f, i) => (i === next ? judge(f, s.reference) : f)) }
}
export function changeLevel(s: AutoLevelState, c: AutoLevelCommand): AutoLevelState | undefined {
  if (c.action === 'close') return
  const reference = c.reference ?? s.reference
  return {
    ...s,
    reference,
    frames: s.frames.map((f) =>
      c.action === 'reference'
        ? f.status === 'waiting'
          ? f
          : judge(f, reference)
        : f.status === 'tilted' && (c.action === 'all' || f.id === c.id)
          ? { ...f, isIncluded: c.value === true }
          : f,
    ),
  }
}
