import { developed, filmKind } from '../film'
import type { FilmRoll, RollConsistencyFrame, ConsistencyState, StudioPhrase } from '../bridge/generated/studio'

const limits = { baseDensity: 0.04, exposure: 1.4, warmth: 60, tint: 15 }
const wave = (i: number, step: number) => Math.sin(i * step) * 0.6 + Math.sin(i * step * 2.7) * 0.4
const encode = (ev: number) => Math.min(1, 1.055 * (0.34 * 2 ** ev) ** (1 / 2.4) - 0.055)

/** A believable roll: a flicker, a thin and a dense frame, and one under a lamp. */
/** Every fifth developed photo of the mock shows nothing white. */
export const withoutWhite = (roll: FilmRoll) =>
  roll.assets.filter((a, i) => i % 5 === 1 && !a.trashedAt && a.isConverted && filmKind(a) === 'negative' && !a.adjustments.densityCalibration?.maximumDensity)

export function consistency(roll: FilmRoll, selected: string | undefined, pending: number): ConsistencyState {
  const seen = new Set<string>(),
    photos = roll.assets.filter((a) => {
      const family = a.copyOf ?? a.id
      return !a.trashedAt && !seen.has(family) && seen.add(family)
    })
  const frames = photos.map((a, i): RollConsistencyFrame => {
    if (photos.length < 3 || i >= photos.length - pending) return { id: a.id, number: i + 1, issues: [] }
    const baseDensity = wave(i, 1.7) * 0.012 + (i === 7 ? 0.09 : 0),
      exposure = wave(i, 0.9) * 0.9 + (i === 3 ? -2.3 : i === 12 ? 2.1 : 0),
      warmth = wave(i, 2.3) * 32 + (i === 5 ? 118 : 0),
      tint = wave(i, 1.3) * 7
    const issues: RollConsistencyFrame['issues'] = [], colour = !a.isBlackAndWhite
    if (Math.abs(baseDensity) > limits.baseDensity) issues.push(baseDensity > 0 ? 'dimBase' : 'brightBase')
    if (Math.abs(exposure) > limits.exposure) issues.push(exposure > 0 ? 'overexposed' : 'underexposed')
    if (colour && Math.abs(warmth) > limits.warmth) issues.push(warmth > 0 ? 'warm' : 'cool')
    const red = warmth / 173 - tint / 90
    const blue = -warmth / 173 - tint / 90
    return {
      id: a.id, number: i + 1, baseDensity, exposure, issues,
      ...(colour && { warmth, tint, cast: { red: encode(red), green: encode(tint / 45), blue: encode(blue) } }),
    }
  })
  const outliers = frames.filter((f) => f.issues.length),
    note = (key: string, ...values: string[]): StudioPhrase[] => [{ key, arguments: values }]
  const notes = !frames.some((f) => f.exposure !== undefined)
    ? [note('consistency.tooFew')]
    : outliers.length === 0
      ? [note('consistency.even')]
      : [outliers.length === 1 ? note('consistency.foundOne') : note('consistency.found', String(outliers.length))]
  if (outliers.some((f) => f.issues.some((i) => i.endsWith('Base')))) notes.push(note('consistency.flicker'))
  const colourless = photos.filter((a) => a.isBlackAndWhite).length
  if (colourless) notes.push(note('consistency.blackAndWhite', String(colourless)))
  const family = roll.assets.find((a) => a.id === selected)
  return {
    rollID: roll.id,
    report: { frames, limits },
    notes,
    pending,
    withoutWhite: withoutWhite(roll).length,
    matchRefusal: !family || !developed(family) ? note('studio.matchReference')
      : outliers.some((f) => f.id === (family.copyOf ?? family.id)) ? note('studio.matchOutlier')
      : undefined,
    current: photos.find((a) => a.id === (family?.copyOf ?? family?.id))?.id,
  }
}
