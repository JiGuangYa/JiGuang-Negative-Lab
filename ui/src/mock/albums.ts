import { labels, searchFields } from '../bridge/generated/spec'
import { albumField, needsValue } from '../bridge/helpers'
import type { FilmAsset, FilmRoll, SmartAlbum, SmartAlbumField, SmartAlbumRule, StudioState } from '../bridge/generated/studio'

const starting: Partial<Record<SmartAlbumField, string>> = {
  rating: '4', colorLabel: '1', state: 'converted', iso: '400', date: '2026', imported: '30',
}
/** Stands in for ExportRecord.edits: everything that shows in the picture. */
export const picture = (a: FilmAsset) =>
  JSON.stringify([a.isConverted, a.adjustments, a.sourceCrop, a.filmAnalysis?.manualAperture])
export const exportState = (a: FilmAsset) =>
  !a.lastExport ? 'never' : a.lastExport.edits === picture(a) ? 'current' : 'changed'
export const newRule = (field: SmartAlbumField): SmartAlbumRule => ({
  id: crypto.randomUUID().toUpperCase(),
  field,
  comparison: albumField(field).comparisons[0],
  value: starting[field] ?? '',
})
export function adapt(rule: SmartAlbumRule, old?: SmartAlbumRule): SmartAlbumRule {
  const spec = albumField(rule.field),
    before = old && albumField(old.field)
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
        state: { converted: a.isConverted, edited: a.isEdited, monochrome: !!a.adjustments.monochrome, offline: missing.has(a.id),
          unexported: exportState(a) === 'never', exported: exportState(a) === 'current', outdated: exportState(a) === 'changed' }[value] ? value : '',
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

const states: Record<string, string> = {
  未导出: 'unexported', 导出后未改: 'exported', 'up-to-date': 'exported', 导出后改过: 'outdated', changed: 'outdated',
}
export function searchQuery(query: string, missing: Set<string>) {
  const fields: Record<string, string> = searchFields
  const rules: ((a: FilmAsset, r: FilmRoll) => boolean)[] = []
  const plain: string[] = [], phrases: string[] = []
  for (const token of query.toLowerCase().match(/(?:[^\s"]+|"[^"]*")+/g) ?? []) {
    const m = token.match(/^(-?)([^:：]+)[:：](.+)$/)
    const field = m && fields[m[2]] as SmartAlbumField
    if (!m || !field) {
      if (/^".+"$/.test(token)) phrases.push(token.slice(1, -1))
      else plain.push(token)
      continue
    }
    const rule = newRule(field)
    rule.value = m[3].replace(/^"(.*)"$/, '$1')
    rule.comparison = albumField(field).isText ? 'contains' : 'equals'
    if (field === 'rating' || field === 'iso') {
      const n = rule.value.match(/^(>=?|<=?|=)?(\d+)$/)
      if (!n) { plain.push(token); continue }
      const op = n[1] ?? ''
      rule.comparison = op.startsWith('>') ? 'atLeast' : op.startsWith('<') ? 'atMost' : 'equals'
      rule.value = String(+n[2] + (op === '>' ? 1 : op === '<' ? -1 : 0))
    }
    if (field === 'state' && ['favorite', '收藏', '已收藏'].includes(rule.value)) rule.field = 'favorite'
    if (field === 'state' && ['exported', '已导出'].includes(rule.value)) {
      rule.comparison = 'differs'
      rule.value = 'unexported'
    }
    if (field === 'state') rule.value = states[rule.value] ?? rule.value
    if (field === 'colorLabel') {
      const i = ['无', '红', '橙', '黄', '绿', '蓝', '紫'].indexOf(rule.value.replace(/色$/, ''))
      if (i >= 0) rule.value = String(i)
      else if (labels.includes(rule.value)) rule.value = String(labels.indexOf(rule.value))
    }
    const choices = albumField(rule.field).choices
    if (!complete(rule) || (choices.length && !choices.includes(rule.value))) {
      plain.push(token)
      continue
    }
    const match = matcher({ id: '', name: '', matchesAll: true, rules: [rule] }, missing)
    rules.push((a, r) => match(a, r) !== !!m[1])
  }
  if (plain.length) phrases.push(plain.join(' '))
  return { phrases, rules }
}
