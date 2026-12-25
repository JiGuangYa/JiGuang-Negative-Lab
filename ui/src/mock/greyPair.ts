import type { FilmAsset, GreyPairCommand, GreyPairState, NormalizedPoint, ToneCurve } from '../bridge/generated/studio'
import { line } from '../bridge/curve'
import { t } from '../i18n'

export type GreyPair = GreyPairState & { original?: ToneCurve; step?: number; active: number }

const straight: ToneCurve = { master: line, red: line, green: line, blue: line }
/** The mock's picture gets lighter from left to right. */
const light = (p: NormalizedPoint) => 0.12 + 0.75 * p.x

export const openGreyPair = (a: FilmAsset): GreyPair =>
  ({ points: [], summary: t('grey.first'), isRefused: false, targets: 0, active: 0, original: a.adjustments.toneCurve })

/** The session after a point was set or moved, and the curves it asks for. */
export function changeGreyPair(s: GreyPair, c: GreyPairCommand, others: number): { next: GreyPair; curve?: ToneCurve } {
  const points = [...s.points]
  let active = s.active
  if (c.action === 'nudge') {
    const p = points[active]
    if (p) points[active] = { x: p.x + c.dx!, y: p.y + c.dy! }
  } else if (c.action === 'place' && points.length < 2) active = points.push(c.point!) - 1
  else {
    const away = (p: NormalizedPoint) => Math.hypot(p.x - c.point!.x, p.y - c.point!.y)
    active = c.action === 'move' ? c.index! : away(points[0]) <= away(points[1]) ? 0 : 1
    points[active] = c.point!
  }
  const next: GreyPair = { ...s, points, active, summary: t('grey.second'), isRefused: false, dark: undefined, targets: 0 }
  if (points.length < 2) return { next }
  const [d, l] = points.map(light).sort((a, b) => a - b)
  next.dark = light(points[0]) <= light(points[1]) ? 0 : 1
  if (l - d < 0.15) return { next: { ...next, summary: t('grey.close'), isRefused: true } }
  next.summary = t('grey.dark', t('grey.cast.green'), 6, 0) + t('grey.comma') + t('grey.light', t('grey.cast.magenta'), 4, 0)
  next.targets = others
  const through = (dark: number, bright: number) => [line[0], { x: d + dark, y: d }, { x: l + bright, y: l }, line[1]]
  return {
    next,
    curve: { ...(s.original ?? straight), red: through(-0.015, 0.012), green: through(0.03, -0.02), blue: through(-0.01, 0.015) },
  }
}
