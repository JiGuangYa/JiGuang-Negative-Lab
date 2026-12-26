import type { FilmRoll, RollGroup, RollGrouping, RollList, StudioState } from '../bridge/generated/studio'

const fold = (text: string) => text.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase()
/** When the roll was shot, developed or imported, whichever is known. */
export const dayOf = (r: FilmRoll) =>
  r.assets.flatMap((a) => (!a.trashedAt && a.record?.exposedAt) || []).sort()[0]?.slice(0, 10) ??
  r.processing?.date ?? new Date((r.createdAt + 978307200) * 1000).toISOString().slice(0, 10)

/** Stands in for RollList in Swift. */
export function rollList(s: StudioState, filter: string, grouping: RollGrouping, folded: Set<string>): RollList {
  const rolls = s.rolls.filter((r) => !r.removedAt)
  if (rolls.length < 2) return { filter: '', grouping: 'none', groups: groupsOf(rolls, 'none', new Set()) }
  const open = s.selectedSection === 'roll' ? s.selectedRollID : undefined,
    words = fold(filter).split(/\s+/).filter(Boolean)
  const found = rolls.filter((r) => {
    const fields = [r.name, r.filmStock, r.filmCamera, r.filmLens, r.rollNotes, r.processing?.sleeve, r.processing?.developer, r.processing?.lab, dayOf(r)]
    return words.every((word) => fields.some((f) => f && fold(f).includes(word)))
  })
  return {
    filter, grouping, groups: groupsOf(found, grouping, words.length ? new Set() : folded, open),
    other: open && rolls.some((r) => r.id === open) && !found.some((r) => r.id === open) ? open : undefined,
  }
}
function groupsOf(rolls: FilmRoll[], grouping: RollGrouping, folded: Set<string>, open?: string): RollGroup[] {
  const members = new Map<string, { title: string; rolls: string[] }>()
  for (const r of rolls) {
    const title = grouping === 'year' ? dayOf(r).slice(0, 4) : grouping === 'stock' ? r.filmStock.trim() : '',
      id = grouping + '.' + fold(title)
    if (!members.has(id)) members.set(id, { title, rolls: [] })
    members.get(id)!.rolls.push(r.id)
  }
  return [...members]
    .sort(([, a], [, b]) => grouping === 'year' ? b.title.localeCompare(a.title)
      : +!a.title - +!b.title || a.title.localeCompare(b.title, undefined, { numeric: true }))
    .map(([id, { title, rolls }]) => {
      const isFolded = grouping !== 'none' && folded.has(id)
      return { id, title, count: rolls.length, rolls: isFolded ? rolls.filter((x) => x === open) : rolls, isFolded }
    })
}
