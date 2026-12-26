import type { FilmRoll, StudioState, WhiteSourceState } from '../bridge/generated/studio'
import { filmKind } from '../film'
import { t } from '../i18n'

export type WhiteSource = WhiteSourceState & { rollID: string }
const negatives = (r: FilmRoll) => r.assets.filter((a) => !a.trashedAt && a.isConverted && filmKind(a) === 'negative')
const sampled = (a: FilmRoll['assets'][number]) => {
  const max = a.adjustments.densityCalibration?.maximumDensity
  return !!max && !max.isRollWhite
}

/** The last roll of the mock was scanned with another camera. */
export function openWhiteSource(s: StudioState, roll: FilmRoll): WhiteSource {
  const others = s.rolls.filter((r) => r !== roll && !r.removedAt && !/Ilford/.test(r.filmStock) && negatives(r).length >= 3),
    choices = others
      .map((r) => ({ id: r.id, name: r.name, filmStock: r.filmStock, frames: Math.ceil(negatives(r).length * 0.7),
        hasSameStock: r.filmStock === roll.filmStock, hasSameCamera: r !== s.rolls.at(-1) }))
      .sort((a, b) => +b.hasSameCamera - +a.hasSameCamera || +b.hasSameStock - +a.hasSameStock || b.frames - a.frames)
  const session: WhiteSource = {
    rollID: roll.id, title: roll.name, current: roll.borrowedWhite?.name, choices, isSearching: false, samples: [], changes: 0,
    summary: t(choices.length ? 'whiteSource.choose' : 'whiteSource.empty'),
  }
  const known = choices.find((c) => c.id === roll.borrowedWhite?.rollID) ?? choices.find((c) => c.hasSameCamera && c.hasSameStock)
  return known ? chooseWhite(session, roll, known.id) : session
}

export function chooseWhite(s: WhiteSource, roll: FilmRoll, selected: string): WhiteSource {
  const ids = negatives(roll).filter((a) => !a.isLocked && !sampled(a)).map((a) => a.id),
    same = roll.borrowedWhite?.rollID === selected
  return { ...s, selected, changes: same ? 0 : ids.length,
    summary: same ? t('whiteSource.same') : ids.length ? t('whiteSource.changes', ids.length) : t('whiteSource.later'),
    samples: same ? s.samples : ids.length <= 3 ? ids : [ids[0], ids[ids.length >> 1], ids.at(-1)!] }
}

export function takeWhite(roll: FilmRoll, from: WhiteSource, held: (id: string) => boolean): FilmRoll {
  const choice = from.choices.find((c) => c.id === from.selected)
  return { ...roll,
    borrowedWhite: choice && { ratio: { red: 0.86, green: 1, blue: 1.14 }, rollID: choice.id, name: choice.name, frames: choice.frames },
    assets: roll.assets.map((a) => {
      if (a.trashedAt || !a.isConverted || filmKind(a) !== 'negative' || held(a.id) || sampled(a)) return a
      const { maximumDensity: _, ...rest } = a.adjustments.densityCalibration ?? {}
      return { ...a, isEdited: true, adjustments: { ...a.adjustments, densityCalibration: choice
        ? { ...rest, maximumDensity: { linearRGB: { red: 0.025, green: 0.012, blue: 0.006 }, sampledAt: a.importedAt, isRollWhite: true } }
        : Object.keys(rest).length ? rest : undefined } }
    }) }
}

/** Each roll shows its own shift in the pictures. */
export function withWhite(a: FilmRoll['assets'][number], side: 'before' | 'after', s: WhiteSourceState) {
  const index = s.choices.findIndex((c) => c.id === s.selected)
  return side === 'before' || index < 0 ? a
    : { ...a, adjustments: { ...a.adjustments, temperature: a.adjustments.temperature + (index ? 1400 : 700) } }
}
