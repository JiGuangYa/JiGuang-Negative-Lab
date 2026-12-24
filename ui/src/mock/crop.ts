import { pictureOf } from './geometry'
import { through } from '../bridge/picture'
import type { FilmAsset, FilmAdjustments, CropGrip, NormalizedPoint as Point, NormalizedRect as Rect } from '../bridge/generated/studio'
import { clamp } from '../design/Controls'

/** Stands in for FrameCrop.resizing in the browser preview. Coordinates have
 *  their origin at the top left; `ratio` is width / height of the rectangle. */
export function dragged(r: Rect, grip: CropGrip, start: Point, point: Point, ratio?: number, fromCenter = false): Rect {
  if (grip === 'move')
    return {
      ...r,
      x: clamp(r.x + point.x - start.x, 0, 1 - r.width),
      y: clamp(r.y + point.y - start.y, 0, 1 - r.height),
    }
  const g = grip.toLowerCase(),
    ux = g.includes('left') ? 0 : g.includes('right') ? 1 : 0.5,
    uy = g.includes('top') ? 0 : g.includes('bottom') ? 1 : 0.5
  // What was grabbed keeps its distance to the pointer.
  const axis = (from: number, size: number, unit: number, moved: number) => {
    const center = fromCenter || unit === 0.5
    const anchor = center ? from + size / 2 : unit ? from : from + size
    const to = clamp(from + size * unit + moved)
    return {
      anchor,
      share: center ? 0.5 : 1 - unit,
      room: center ? 2 * Math.min(anchor, 1 - anchor) : unit ? 1 - anchor : anchor,
      wanted: unit === 0.5 ? undefined : (center ? 2 : 1) * (unit ? to - anchor : anchor - to),
    }
  }
  const x = axis(r.x, r.width, ux, point.x - start.x),
    y = axis(r.y, r.height, uy, point.y - start.y)
  let width: number, height: number
  if (ratio) {
    const room = Math.min(y.room, x.room / ratio)
    height = clamp(Math.max(y.wanted ?? 0, (x.wanted ?? 0) / ratio), Math.min(room, Math.max(0.05, 0.05 / ratio)), room)
    width = height * ratio
  } else {
    width = x.wanted === undefined ? r.width : clamp(x.wanted, 0.05, x.room)
    height = y.wanted === undefined ? r.height : clamp(y.wanted, 0.05, y.room)
  }
  return { x: x.anchor - width * x.share, y: y.anchor - height * y.share, width, height }
}

// The real host solves this with PerspectiveCrop in shared Swift. The
// browser fixture searches its own mock projection for the same rectangle.
export function perspectiveCrop(a: FilmAsset, scan: { width: number; height: number }, corners: Point[]): Partial<FilmAdjustments> | undefined {
  const initial = pictureOf(a, scan, 'crop')
  const points = corners.map((p) => through(initial.inverse, p))
  const settings = (v: number[]) => ({
    straightenDegrees: v[0] * 45, keystoneVertical: v[1], keystoneHorizontal: v[2],
  })
  function project(v: number[]) {
    const m = pictureOf({ ...a, adjustments: { ...a.adjustments, ...settings(v) } }, scan, 'crop')
    const q = points.map((p) => through(m.matrix, p))
    const angles = [[0, 1], [3, 2], [0, 3], [1, 2]].map(([i, j], k) => {
      const dx = (q[j].x - q[i].x) * m.width, dy = (q[j].y - q[i].y) * m.height
      return k < 2 ? Math.atan2(dy, dx) : Math.atan2(-dx, dy)
    })
    return { q, m, cost: angles.reduce((sum, angle) => sum + angle * angle, 0) }
  }
  const d = a.adjustments
  let v = [(d.straightenDegrees ?? 0) / 45, d.keystoneVertical ?? 0, d.keystoneHorizontal ?? 0]
  let best = project(v)
  for (let step = 0.5; step > 1e-5; step /= 2)
    for (let i = 0; i < 3; i++)
      for (const by of [-step, step]) {
        const next = v.slice()
        next[i] = clamp(v[i] + by, -1, 1)
        const proposal = project(next)
        if (proposal.cost < best.cost) {
          v = next
          best = proposal
        }
      }
  const { q, m, cost } = best
  if (cost > 0.0012 || q.some((p) => p.x < -0.002 || p.x > 1.002 || p.y < -0.002 || p.y > 1.002)) return
  const x = (q[0].x + q[3].x) / 2, y = (q[0].y + q[1].y) / 2
  const width = (q[1].x + q[2].x) / 2 - x, height = (q[2].y + q[3].y) / 2 - y
  if (width < 0.05 || height < 0.05) return
  return { ...settings(v), crop: { aspect: 'free', orientation: m.width * width >= m.height * height ? 'landscape' : 'portrait',
    rect: { x, y, width, height } } }
}
