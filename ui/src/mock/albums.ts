import { labels, searchFields } from '../bridge/generated/spec'
import { albumField, needsValue, pushes } from '../bridge/helpers'
import { developed, monochrome } from '../film'
import { read } from './processing'
import type { ExportRecipe, FilmAsset, FilmRoll, SmartAlbum, SmartAlbumField, SmartAlbumRule, StudioState } from '../bridge/generated/studio'

const starting: Partial<Record<SmartAlbumField, string>> = {
  rating: '4', colorLabel: '1', state: 'converted', iso: '400', date: '2026', imported: '30', developed: '2026', push: '+1',
}
/** Stands in for ExportRecord.edits: everything that shows in the picture. */
export const picture = (a: FilmAsset) =>
  JSON.stringify([a.isConverted, a.isSlide, a.adjustments, a.sourceCrop, a.filmAnalysis?.manualAperture])
export function grayOutput(a: FilmAsset, recipe?: ExportRecipe) {
  if (!recipe?.grayscale || !monochrome(a)) return undefined
  const d = a.adjustments, mono = d.monochrome!
  if (mono.paperWarmth || (mono.toning !== 'none' && mono.toningStrength)) return undefined
  if (d.colorLookID && !d.pausedSections?.includes('lut')) return undefined
  if (d.colorGrading && !d.pausedSections?.includes('grading') && Object.values(d.colorGrading).some((v) => v.amount)) return undefined
  if ((a.isConverted && d.preserveSprockets) || (recipe.frame && recipe.frame.matte !== 'white')) return undefined
  return true
}
export const exportState = (a: FilmAsset, recipe?: ExportRecipe) =>
  !a.lastExport ? 'never' : a.lastExport.edits === picture(a) && a.lastExport.grayscale === grayOutput(a, recipe) ? 'current' : 'changed'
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
  (r.field === 'date' || r.field === 'developed' ? /^\d{4}(-\d\d(-\d\d)?)?$/.test(r.value) : r.field === 'iso' || r.field === 'imported' ? +r.value > 0 : !!r.value.trim())

export function matcher(album: SmartAlbum, missing: Set<string>, recipe?: ExportRecipe) {
  const rules = album.rules.filter(complete)
  return (a: FilmAsset, r: FilmRoll) => {
    const test = ({ field, comparison, value }: SmartAlbumRule) => {
      const found = {
        rating: a.rating, colorLabel: String(a.colorLabel), iso: r.ratedISO, stock: r.filmStock, camera: r.filmCamera,
        lens: a.record?.lens ?? r.filmLens, roll: r.name, place: a.record?.place ?? a.record?.trackPlace, keyword: (a.keywords ?? []).join('\n'), filename: a.filename,
        date: a.record?.exposedAt, note: [a.record?.note, r.rollNotes].filter(Boolean).join('\n'),
        sleeve: r.processing?.sleeve, developer: r.processing?.developer, lab: r.processing?.lab, developed: r.processing?.date,
        push: r.processing?.push,
        favorite: value, imported: undefined,
        state: { converted: developed(a), edited: a.isEdited, monochrome: !!a.adjustments.monochrome, offline: missing.has(a.id),
          unexported: exportState(a, recipe) === 'never', exported: exportState(a, recipe) === 'current', outdated: exportState(a, recipe) === 'changed', locked: !!a.isLocked }[value] ? value : '',
      }[field]
      if (field === 'favorite') return a.isFavorite === (comparison === 'equals')
      if (field === 'imported') return true
      if (field === 'push') {
        const thirds = pushes.indexOf(r.processing?.push ?? ''), goal = pushes.indexOf(value)
        return thirds >= 0 && (comparison === 'atLeast' ? thirds >= goal : comparison === 'atMost' ? thirds <= goal : thirds === goal)
      }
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
        default: return field === 'date' || field === 'developed' ? !!text && text.startsWith(wanted) : text === wanted
      }
    }
    return rules.length > 0 && (album.matchesAll ? rules.every(test) : rules.some(test))
  }
}

export function draftState(s: StudioState, album: SmartAlbum, isNew: boolean, leftOut: string[] = []) {
  const matches = matcher(album, new Set(s.missingOriginals), s.exportRecipe)
  const rolls = s.rolls.filter((r) => !r.removedAt)
  const known: Partial<Record<SmartAlbumField, (string | undefined)[]>> = {
    stock: rolls.map((r) => r.filmStock), camera: rolls.map((r) => r.filmCamera), roll: rolls.map((r) => r.name),
    lens: rolls.flatMap((r) => [r.filmLens, ...r.assets.map((a) => a.record?.lens)]),
    sleeve: rolls.map((r) => r.processing?.sleeve), developer: rolls.map((r) => r.processing?.developer),
    lab: rolls.map((r) => r.processing?.lab),
    place: rolls.flatMap((r) => r.assets.map((a) => a.record?.place ?? a.record?.trackPlace)),
  }
  return {
    album,
    isNew,
    leftOut,
    count: s.rolls.flatMap((r) => r.assets.filter((a) => !a.trashedAt && matches(a, r))).length,
    canSave: album.rules.some(complete),
    suggestions: Object.fromEntries(album.rules.map(({ field }) =>
      [field, [...new Set((known[field] ?? []).filter((v): v is string => !!v))].sort()])),
  }
}

const states: Record<string, string> = {
  未导出: 'unexported', 导出后未改: 'exported', 'up-to-date': 'exported', 导出后改过: 'outdated', changed: 'outdated', 锁定: 'locked', 已锁定: 'locked',
}
export function searchQuery(query: string, missing: Set<string>, recipe?: ExportRecipe) {
  const fields: Record<string, string> = searchFields
  const rules: ((a: FilmAsset, r: FilmRoll) => boolean)[] = []
  const terms: { rule: SmartAlbumRule; excluded: boolean; text: string }[] = []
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
    if (field === 'push') {
      const [, op, typed] = /^([<>]?=?)(.+)$/.exec(rule.value)!
      const at = pushes.indexOf(read('push', typed) ?? '') + (op === '>' ? 1 : op === '<' ? -1 : 0)
      rule.comparison = op.startsWith('>') ? 'atLeast' : op.startsWith('<') ? 'atMost' : 'equals'
      rule.value = read('push', typed) === undefined ? '' : (pushes[at] ?? '')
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
    const match = matcher({ id: '', name: '', matchesAll: true, rules: [rule] }, missing, recipe)
    rules.push((a, r) => match(a, r) !== !!m[1])
    terms.push({ rule, excluded: !!m[1], text: token })
  }
  if (plain.length) phrases.push(plain.join(' '))
  return { phrases, rules, terms }
}
/** The search as rules; what has no rule of its own is named. */
export function searchRules(s: StudioState) {
  const rules: SmartAlbumRule[] = [], leftOut: string[] = []
  if (!s.searchText.trim()) return { rules, leftOut }
  const { phrases, terms } = searchQuery(s.searchText, new Set(s.missingOriginals))
  const roll = s.selectedSection === 'roll' && s.rolls.find((r) => r.id === s.selectedRollID)
  if (roll) rules.push({ ...newRule('roll'), comparison: 'equals', value: roll.name })
  if (s.selectedSection === 'favorites') rules.push(newRule('favorite'))
  const opposite: Partial<Record<string, SmartAlbumRule['comparison']>> = { contains: 'excludes', differs: 'equals', atLeast: 'atMost', atMost: 'atLeast' }
  for (const { rule, excluded, text } of terms) {
    if (!excluded) { rules.push(rule); continue }
    const comparison = rule.comparison === 'equals' && albumField(rule.field).comparisons.includes('differs') ? 'differs' : opposite[rule.comparison]
    if (!comparison) { leftOut.push(text); continue }
    const step = rule.comparison === 'atLeast' ? -1 : rule.comparison === 'atMost' ? 1 : 0
    rules.push({ ...rule, comparison, value: step ? String(+rule.value + step) : rule.value })
  }
  for (const value of phrases) {
    const named = (key: 'name' | 'filmStock') => s.rolls.some((r) => !r.removedAt && r[key].toLowerCase() === value)
    rules.push({ ...newRule(named('name') ? 'roll' : named('filmStock') ? 'stock' : 'filename'), comparison: 'contains', value })
  }
  return { rules, leftOut }
}
