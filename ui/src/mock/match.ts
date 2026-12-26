import type { FilmAsset, MatchCommand, MatchFrameState, MatchState } from '../bridge/generated/studio'
import { shownValue } from '../film'
import { t } from '../i18n'

type Tone = Pick<FilmAsset['adjustments'], 'exposure' | 'temperature' | 'tint'>
/** What a comparison would find: some need little, some have no grey. */
const steps: { by: Tone; status: MatchFrameState['status'] }[] = [
  { by: { exposure: 0.45, temperature: -320, tint: 6 }, status: 'matched' },
  { by: { exposure: -0.3, temperature: 180, tint: -4 }, status: 'matched' },
  { by: { exposure: 0.6, temperature: 0, tint: 0 }, status: 'light' },
  { by: { exposure: 0, temperature: 0, tint: 0 }, status: 'same' },
  { by: { exposure: 0.15, temperature: 410, tint: 3 }, status: 'matched' },
]
const found = new Map<string, { start: Tone; by: Tone; status: MatchFrameState['status'] }>()
const signed = (n: number, digits = 0) => (n > 0 ? '+' : n < 0 ? '−' : '') + Math.abs(n).toFixed(digits)

function tone(id: string, s: MatchState, strength: number): Tone {
  const { start, by } = found.get(id)!,
    part = (key: keyof Tone, on: boolean, digits: number) => +(start[key] + (on ? by[key] * strength : 0)).toFixed(digits)
  return {
    exposure: part('exposure', s.brightness, 2),
    temperature: part('temperature', s.colour, 0),
    tint: part('tint', s.colour, 0),
  }
}
const differs = (id: string, to: Tone) => {
  const { start } = found.get(id)!
  return to.exposure !== start.exposure || to.temperature !== start.temperature || to.tint !== start.tint
}
export const changes = (s: MatchState): [string, Tone][] =>
  s.frames.map((f): [string, Tone] => [f.id, tone(f.id, s, s.strength)]).filter(([id, to]) => differs(id, to))

function read(s: MatchState): MatchState {
  const waiting = s.frames.filter((f) => f.status === 'waiting').length
  const frames = s.frames.map((f): MatchFrameState => {
    if (f.status === 'waiting') return f
    const { start, status } = found.get(f.id)!,
      now = tone(f.id, s, s.strength),
      full = tone(f.id, s, 1),
      names = (['exposure', 'temperature', 'tint'] as const).filter((key) => now[key] !== start[key])
    return {
      id: f.id,
      status: status === 'light' && s.colour ? 'light' : differs(f.id, full) ? 'matched' : 'same',
      label: names.map((key) => t('inspector.develop.' + key) + ' ' + signed(shownValue(key, now[key]), key === 'exposure' ? 2 : 0)).join(' · ')
        || t('match.status.same'),
      picture: Object.values(full).join(),
    }
  })
  const light = frames.filter((f) => f.status === 'light').length
  return {
    ...s,
    frames,
    changes: waiting ? 0 : changes(s).length,
    summary: waiting ? t('match.looking', waiting) : light ? t('match.light', light) : t('match.hint'),
  }
}
export function openMatch(reference: FilmAsset, photos: FilmAsset[]): MatchState {
  photos.forEach(({ id, adjustments: { exposure, temperature, tint } }, i) =>
    found.set(id, { start: { exposure, temperature, tint }, ...steps[i % steps.length] }))
  return read({
    reference: reference.id, brightness: true, colour: true, strength: 1, changes: 0, summary: '',
    frames: photos.map(({ id }) => ({ id, status: 'waiting', label: '' })),
  })
}
export function compareNext(s: MatchState): MatchState | undefined {
  const next = s.frames.findIndex((f) => f.status === 'waiting')
  return next < 0 ? undefined : read({ ...s, frames: s.frames.map((f, i) => (i === next ? { ...f, status: 'same' } : f)) })
}
export const changeMatch = (s: MatchState, { action, brightness, colour, strength }: MatchCommand) =>
  action === 'close' ? undefined : read({
    ...s, brightness: brightness ?? s.brightness, colour: colour ?? s.colour, strength: strength ?? s.strength,
  })
export const matched = (a: FilmAsset, side: 'before' | 'after', s?: MatchState): FilmAsset | undefined =>
  side === 'before' ? a : s && found.has(a.id) ? { ...a, adjustments: { ...a.adjustments, ...tone(a.id, s, 1) } } : undefined
