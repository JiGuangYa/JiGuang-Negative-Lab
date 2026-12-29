import { developed, filmKind, sharesRange } from '../film'
import type { FilmAsset, FilmRoll, LightGroupsState, RollConsistencyIssue, RollConsistencyFrame, ConsistencyState, StudioPhrase } from '../bridge/generated/studio'

const limits = { baseDensity: 0.04, exposure: 1.4, warmth: 60, tint: 15 }
const wave = (i: number, step: number) => Math.sin(i * step) * 0.6 + Math.sin(i * step * 2.7) * 0.4
const encode = (ev: number) => Math.min(1, 1.055 * (0.34 * 2 ** ev) ** (1 / 2.4) - 0.055)

const developedNegatives = (roll: FilmRoll) => roll.assets.filter((a) => !a.trashedAt && a.isConverted && !a.isSlide)
const sampled = (a: FilmAsset) => {
  const c = a.adjustments.densityCalibration
  return !!(c?.filmBase && !c.filmBase.isRollWhite) || !!(c?.maximumDensity && !c.maximumDensity.isRollWhite)
}

/** What a frame has to do with the range of its roll. Frame 8 of the mock was
 *  scanned under a dimmer light. */
export const rangeRole = (roll: FilmRoll, a: FilmAsset) =>
  a.adjustments.densityCalibration?.filmBase?.isRollWhite ? 'shared' as const
    : !sharesRange(roll) || !a.isConverted || a.isSlide || sampled(a) ? undefined
    : roll.sharedRange!.leftOut?.includes(a.id) ? 'alone' as const : 'different' as const

/** The roll with the numbers it shares, or each frame with its own again. */
export function shareRange(roll: FilmRoll, sharedRange: FilmRoll['sharedRange'], held: (id: string) => boolean): FilmRoll {
  const lent = (red: number, green: number, blue: number, a: FilmAsset) => ({ linearRGB: { red, green, blue }, sampledAt: a.importedAt, isRollWhite: true })
  return { ...roll, sharedRange, assets: roll.assets.map((a, i) => {
    if (a.trashedAt || !a.isConverted || a.isSlide || sampled(a) || held(a.id)) return a
    const { filmBase: _, maximumDensity: __, ...rest } = a.adjustments.densityCalibration ?? {}
    const joins = sharedRange && !sharedRange.leftOut?.includes(a.id) && i !== 7
    return { ...a, isEdited: true, adjustments: { ...a.adjustments, densityCalibration: joins
      ? { ...rest, filmBase: lent(0.62, 0.36, 0.21, a), maximumDensity: lent(0.02, 0.012, 0.007, a) }
      : Object.keys(rest).length ? rest : undefined } }
  }) }
}

export const canShareRange = (roll: FilmRoll) => sharesRange(roll) || developedNegatives(roll).filter((a) => !a.copyOf).length >= 3

/** A believable roll: a flicker, a thin and a dense frame, and one under a lamp. */
/** Every fifth developed photo of the mock shows nothing white. */
export const withoutWhite = (roll: FilmRoll) =>
  roll.assets.filter((a, i) => i % 5 === 1 && !a.trashedAt && a.isConverted && filmKind(a) === 'negative' && !a.adjustments.densityCalibration?.maximumDensity)

/** Three lights of the mock, one after another. The lamp of frame 6 is alone. */
export function lightGroups(frames: RollConsistencyFrame[], selected: string[], reference?: FilmAsset): LightGroupsState {
  const measured = frames.filter((f) => f.warmth !== undefined),
    of = (i: number) => (i === 5 ? -1 : i >= 6 && i < 11 ? 1 : i >= 13 ? 2 : 0)
  const kinds: [RollConsistencyIssue[], [number, number, number]][] = [[[], [0.62, 0.61, 0.6]], [['cool'], [0.54, 0.61, 0.7]], [['warm', 'green'], [0.7, 0.63, 0.5]]]
  const groups = measured.length < 6 ? [] : kinds.flatMap(([tendencies, [red, green, blue]], g) => {
    const members = frames.filter((f, i) => f.warmth !== undefined && of(i) === g)
    if (members.length < 2) return []
    const spans = members.reduce<[number, number][]>((all, f) => {
      const last = all.at(-1)
      if (last?.[1] === f.number - 1) last[1] = f.number
      else all.push([f.number, f.number])
      return all
    }, [])
    return [{ ids: members.map((f) => f.id), spans: spans.map(([a, b]) => (a === b ? `${a}` : `${a}–${b}`)), tendencies, cast: { red, green, blue } }]
  })
  const note = (key: string, ...values: string[]): StudioPhrase[] => [{ key, arguments: values }],
    index = groups.findIndex((g) => g.ids.length === selected.length && g.ids.every((id) => selected.includes(id)))
  return {
    groups, ungrouped: frames.length - groups.reduce((n, g) => n + g.ids.length, 0),
    note: measured.length < 6 ? note('consistency.groups.tooFew', '6') : groups.length === 1 ? note('consistency.groups.one')
      : note('consistency.groups.found', String(groups.length)),
    selected: index < 0 ? undefined : index,
    matchRefusal: index < 0 ? note('studio.lightGroupFirst') : !reference || !developed(reference) ? note('studio.matchReference') : undefined,
  }
}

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
  notes.push(note('consistency.exposureHint', '约 0.6 档（快门 1/80–1/200）'))
  if (photos.length >= 8) notes.push(note('consistency.baseExposure', '1'))
  const colourless = photos.filter((a) => a.isBlackAndWhite).length
  if (colourless) notes.push(note('consistency.blackAndWhite', String(colourless)))
  const family = roll.assets.find((a) => a.id === selected),
    negatives = developedNegatives(roll),
    shared = negatives.filter((a) => rangeRole(roll, a) === 'shared').length
  return {
    rollID: roll.id,
    report: { frames, limits, exposureHint: {
      setting: 'filmBase', minimum: -0.3, maximum: 0.3, rangeEV: 0.6,
      shutterMinimum: 0.0125, shutterMaximum: 0.005, isoMinimum: 100, isoMaximum: 100,
      apertureMinimum: 8, apertureMaximum: 8, changedFrameIDs: [],
    } },
    notes,
    pending,
    withoutWhite: withoutWhite(roll).length,
    range: {
      isOn: sharesRange(roll), shared, alone: negatives.length - shared,
      refusal: canShareRange(roll) ? undefined : note('studio.sharedRangeFew'),
    },
    whiteSource: roll.borrowedWhite?.name,
    matchRefusal: !family || !developed(family) ? note('studio.matchReference')
      : outliers.some((f) => f.id === (family.copyOf ?? family.id)) ? note('studio.matchOutlier')
      : undefined,
    current: photos.find((a) => a.id === (family?.copyOf ?? family?.id))?.id,
  }
}
