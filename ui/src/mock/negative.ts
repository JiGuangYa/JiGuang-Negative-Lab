// Example negatives for the section under the histogram. The engine measures
// the real ones.
import type { FilmAsset, FilmRoll, NegativeState, NegativeVerdict, StudioPhrase } from '../bridge/generated/studio'

const say = (key: string, ...values: string[]): StudioPhrase[] => [{ key: 'negative.' + key, arguments: values }]
const samples: [NegativeVerdict, number, number, number, string][] = [
  ['normal', 0.06, 1.38, 0, 'normal'],
  ['thin', 0, 0.62, 0.32, 'thinBare'],
  ['darkScene', 0, 1.31, 0.41, 'darkScene'],
  ['veryDense', 0.72, 2.6, 0, 'veryDense'],
  ['dense', 0.48, 1.9, 0, 'dense'],
]
/** Frames whose analysis is older than these readings. */
const old = (index: number) => index % 6 === 5
/** Frames without a film border. */
const bare = (index: number) => index % 6 === 2

export function negative(roll: FilmRoll, a: FilmAsset, bw: boolean, measured: Set<string>, isOpen: boolean, pending?: number): NegativeState {
  const index = roll.assets.indexOf(a),
    known = (x: FilmAsset, i: number) => !old(i) || measured.has(x.id),
    frames = roll.assets.filter((x) => x.isConverted && !x.isSlide && !x.trashedAt),
    unmeasured = bw && frames.length > 5 ? frames.filter((x) => x !== a && !known(x, roll.assets.indexOf(x))).length : 0,
    note = bw && frames.length - unmeasured > 5 ? say('roll.softContrast') : undefined
  const state = { unmeasured, pending, isOpen, roll: note, lines: [] }
  if (!known(a, index)) return { ...state, status: 'needsMeasuring', summary: say('needsMeasuring') }
  if (bare(index) && !a.adjustments.densityCalibration?.filmBase) return { ...state, status: 'needsBase', summary: say('needsBase') }
  const [verdict, thinnest, densest, bareShare, key] = samples[Math.floor(index / 3) % samples.length],
    d = (value: number) => value.toFixed(2),
    share = Math.round(bareShare * 100) + '%',
    summary = say(key, ...(key === 'normal' ? [] : [{ thinBare: share, darkScene: share, dense: d(thinnest) }[key] ?? d(densest)]))
  return {
    ...state, status: 'ready', verdict, summary, thinnest, densest, bareShare,
    lines: [
      [{ key: 'studio.literal', arguments: [a.url.split('/').pop() + ' · ' + roll.filmStock] }],
      summary, say('figures', d(thinnest), d(densest), d(densest - thinnest), share),
      ...(note ? [note, say('scenes')] : []), say('camera'),
    ],
  }
}
