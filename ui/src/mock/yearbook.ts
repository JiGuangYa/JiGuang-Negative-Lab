import type { FilmAsset, FilmRoll, StudioState, Yearbook, YearbookBar, YearbookKind } from '../bridge/generated/studio'
import { exposures, text } from './frameLog'

/** Dates come from the notes, otherwise a plausible one is made up, so that
 * the panel can be looked at with a full year. */
export function yearbook(s: StudioState, year?: number): Yearbook {
  const all = s.rolls.flatMap((roll, r) => exposures(roll).map((a, i) => {
    const [y, m] = a.record?.exposedAt?.split('-').map(Number) ?? [r % 3 ? 2026 : 2025, ((r * 4 + (i >> 2)) % 12) + 1]
    return { a, roll, y, m, isDated: !!a.record?.exposedAt }
  }))
  const years = [...new Set(all.map((x) => x.y))].sort()
  const shown = year ? all.filter((x) => x.y === year) : all
  const kept = ({ a }: { a: FilmAsset }) => a.rating >= 4 || a.isFavorite
  const bar = (label: string, list: typeof all, isRest = false): YearbookBar => ({
    label, photos: list.length, rolls: new Set(list.map((x) => x.roll)).size, keepers: list.filter(kept).length, isRest,
  })
  const value: Record<YearbookKind, (a: FilmAsset, r: FilmRoll) => string | undefined> = {
    stock: (_, r) => r.filmStock, camera: (_, r) => r.filmCamera, lens: (a, r) => a.record?.lens ?? r.filmLens,
    aperture: (a) => text(a.record, 'aperture'), shutter: (a) => text(a.record, 'shutter'),
    rating: (a) => (a.rating ? String(a.rating) : undefined),
  }
  const isMonthly = !!year || years.length === 1
  return {
    year, years: [...years].reverse(), rolls: new Set(shown.map((x) => x.roll)).size, photos: shown.length,
    keepers: shown.filter(kept).length, favorites: shown.filter((x) => x.a.isFavorite).length,
    undated: shown.filter((x) => !x.isDated).length, isMonthly,
    timeline: isMonthly
      ? Array.from({ length: 12 }, (_, i) => bar(String(i + 1), shown.filter((x) => x.m === i + 1)))
      : Array.from({ length: years.at(-1)! - years[0] + 1 }, (_, i) => bar(String(years[0] + i), shown.filter((x) => x.y === years[0] + i))),
    sections: (Object.keys(value) as YearbookKind[]).flatMap((kind) => {
      const groups = Map.groupBy(shown, (x) => value[kind](x.a, x.roll) ?? '')
      const unknown = groups.get('')?.length ?? 0
      groups.delete('')
      const bars = [...groups].map(([label, list]) => bar(label, list))
      bars.sort((x, y) => kind === 'rating' ? +y.label - +x.label : y.photos - x.photos)
      return bars.length ? [{ kind, bars, unknown }] : []
    }),
  }
}
