import { albumFields } from '../bridge/generated/spec'
import { needsValue } from '../Albums'
import type { FilmAsset, FilmRoll, SmartAlbum, SmartAlbumField, SmartAlbumRule, StudioState } from '../bridge/generated/studio'

const starting: Partial<Record<SmartAlbumField, string>> = {
  rating: '4', colorLabel: '1', state: 'converted', iso: '400', date: '2026', imported: '30',
}
export const newRule = (field: SmartAlbumField): SmartAlbumRule => ({
  id: crypto.randomUUID().toUpperCase(),
  field,
  comparison: albumFields.find((f) => f.id === field)!.comparisons[0],
  value: starting[field] ?? '',
})
export function adapt(rule: SmartAlbumRule, old?: SmartAlbumRule): SmartAlbumRule {
  const spec = albumFields.find((f) => f.id === rule.field)!,
    before = albumFields.find((f) => f.id === old?.field)
  const next = { ...rule }
  if (before && before !== spec && !(before.isText && spec.isText)) next.value = starting[rule.field] ?? ''
  if (!spec.comparisons.includes(rule.comparison)) next.comparison = spec.comparisons[0]
  if (spec.choices.length && !spec.choices.includes(next.value)) next.value = starting[rule.field]!
  return next
}
export const complete = (r: SmartAlbumRule) =>
  !needsValue(r) ||
  (r.field === 'date' ? /^\d{4}(-\d\d(-\d\d)?)?$/.test(r.value) : r.field === 'iso' || r.field === 'imported' ? +r.value > 0 : !!r.value.trim())

export function matcher(album: SmartAlbum, missing: Set<string>) {
  const rules = album.rules.filter(complete)
  return (a: FilmAsset, r: FilmRoll) => {
    const test = ({ field, comparison, value }: SmartAlbumRule) => {
      const found = {
        rating: a.rating, colorLabel: String(a.colorLabel), iso: r.ratedISO, stock: r.filmStock, camera: r.filmCamera,
        lens: a.record?.lens ?? r.filmLens, roll: r.name, place: a.record?.place, filename: a.filename,
        date: a.record?.exposedAt, note: [a.record?.note, r.rollNotes].filter(Boolean).join('\n'),
        favorite: value, imported: undefined,
        state: { converted: a.isConverted, edited: a.isEdited, monochrome: !!a.adjustments.monochrome, offline: missing.has(a.id) }[value] ? value : '',
      }[field]
      if (field === 'favorite') return a.isFavorite === (comparison === 'equals')
      if (field === 'imported') return true
      const text = String(found ?? '').toLowerCase(), wanted = value.trim().toLowerCase()
      switch (comparison) {
        case 'atLeast': return found !== undefined && +found >= +value
        case 'atMost': return found !== undefined && +found <= +value
        case 'contains': return text.includes(wanted)
        case 'excludes': return !text.includes(wanted)
        case 'isEmpty': return !text
        case 'isFilled': return !!text
        case 'since': return !!text && text >= wanted
        case 'until': return !!text && text.slice(0, wanted.length) <= wanted
        case 'differs': return text !== wanted
        default: return field === 'date' ? !!text && text.startsWith(wanted) : text === wanted
      }
    }
    return rules.length > 0 && (album.matchesAll ? rules.every(test) : rules.some(test))
  }
}

export function draftState(s: StudioState, album: SmartAlbum, isNew: boolean) {
  const matches = matcher(album, new Set(s.missingOriginals))
  const known: Partial<Record<SmartAlbumField, (string | undefined)[]>> = {
    stock: s.rolls.map((r) => r.filmStock), camera: s.rolls.map((r) => r.filmCamera), roll: s.rolls.map((r) => r.name),
    lens: s.rolls.flatMap((r) => [r.filmLens, ...r.assets.map((a) => a.record?.lens)]),
    place: s.rolls.flatMap((r) => r.assets.map((a) => a.record?.place)),
  }
  return {
    album,
    isNew,
    count: s.rolls.flatMap((r) => r.assets.filter((a) => !a.trashedAt && matches(a, r))).length,
    canSave: album.rules.some(complete),
    suggestions: Object.fromEntries(album.rules.map(({ field }) =>
      [field, [...new Set((known[field] ?? []).filter((v): v is string => !!v))].sort()])),
  }
}
