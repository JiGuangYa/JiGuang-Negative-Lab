import type { FilmAsset, FixedDustCommand, FixedDustState } from '../bridge/generated/studio'
import { t } from '../i18n'

const places = [
  { path: [{ x: 0.22, y: 0.31 }], radius: 0.008, share: 1 },
  { path: [{ x: 0.71, y: 0.18 }], radius: 0.014, share: 0.8 },
  { path: [{ x: 0.52, y: 0.66 }, { x: 0.56, y: 0.69 }, { x: 0.61, y: 0.68 }], radius: 0.006, share: 0.9 },
  { path: [{ x: 0.86, y: 0.83 }], radius: 0.006, share: 0.5 },
]
/** The photos of the open look that show each place. */
let shown = new Map<number, string[]>()

const count = (s: FixedDustState) =>
  new Set(s.finds.flatMap((f) => (f.isIncluded ? shown.get(f.id)! : []))).size

export function openFixedDust(photos: FilmAsset[], title: string): FixedDustState {
  shown = new Map(
    places.map((p, id) => [
      id,
      photos
        .filter((a, i) => i < Math.ceil(photos.length * p.share) && !covered(a, id))
        .map((a) => a.id),
    ]),
  )
  return {
    title, phase: 'looking', seen: 0, total: photos.length, aspect: 1.5, finds: [], changes: 0,
    summary: t('fixedDust.looking', 1, photos.length),
  }
}
const covered = (a: FilmAsset, id: number) =>
  !!a.adjustments.healSpots?.some((s) => Math.hypot(s.points[0].x - places[id].path[0].x, 1 - s.points[0].y - places[id].path[0].y) < 0.01)

export function compareNext(s: FixedDustState): FixedDustState | undefined {
  if (s.phase !== 'looking') return
  const seen = s.seen + 1
  if (seen < s.total) return { ...s, seen, summary: t('fixedDust.looking', seen + 1, s.total) }
  const finds = places.flatMap(({ path, radius }, id) => {
    const photos = shown.get(id)!.length
    return photos ? [{ id, path, radius, photos, isIncluded: true }] : []
  })
  const next: FixedDustState = { ...s, seen, finds, phase: finds.length ? 'found' : 'repaired' }
  next.changes = count(next)
  next.summary = finds.length ? t('fixedDust.found', next.changes, finds.length) : t('fixedDust.repaired')
  return next
}
export function changeFixedDust(s: FixedDustState, c: FixedDustCommand): FixedDustState {
  const next = {
    ...s,
    finds: s.finds.map((f) => (c.action === 'all' || f.id === c.id ? { ...f, isIncluded: c.value === true } : f)),
  }
  return { ...next, changes: count(next) }
}
/** What each photo gets. */
export function repairs(s: FixedDustState) {
  const result = new Map<string, FilmAsset['adjustments']['healSpots']>()
  for (const f of s.finds)
    if (f.isIncluded)
      for (const id of shown.get(f.id)!) {
        const points = f.path.map((p) => ({ x: p.x, y: 1 - p.y }))
        result.set(id, [
          ...(result.get(id) ?? []),
          {
            id: crypto.randomUUID(), points, radius: f.radius, source: { x: points[0].x + 0.03, y: points[0].y },
            isSourceManual: false, feather: 0.35, opacity: 1, mode: 'heal', origin: 'automatic', isEnabled: true, isPendingReview: false,
          },
        ])
      }
  return result
}
