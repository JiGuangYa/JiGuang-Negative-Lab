import type { NormalizedPoint as Point, NormalizedRect as Rect } from './generated/studio'

/** A point through a projective transform, row by row. */
export function through(m: number[], p: Point): Point {
  const w = m[6] * p.x + m[7] * p.y + m[8]
  return { x: (m[0] * p.x + m[1] * p.y + m[2]) / w, y: (m[3] * p.x + m[4] * p.y + m[5]) / w }
}
/** How far the scan's width and its height reach on a picture of the given
 *  size, around a point of the scan. */
export function reach(m: number[], p: Point, size: { width: number; height: number }) {
  const step = (x: number, y: number) => {
    const a = through(m, { x: p.x - x, y: p.y - y }),
      b = through(m, { x: p.x + x, y: p.y + y })
    return Math.hypot((b.x - a.x) * size.width, (b.y - a.y) * size.height) / 2e-3
  }
  return { x: step(1e-3, 0), y: step(0, 1e-3) }
}
/** The rectangle around some corners, from the top left. */
export function around(corners: Point[]): Rect {
  const xs = corners.map((p) => p.x),
    ys = corners.map((p) => p.y),
    x = Math.min(...xs),
    y = Math.min(...ys)
  return { x, y, width: Math.max(...xs) - x, height: Math.max(...ys) - y }
}
/** Whether a point lies in a convex shape. */
export function inside(corners: Point[], p: Point) {
  const sides = corners.map((a, i) => {
    const b = corners[(i + 1) % corners.length]
    return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
  })
  return sides.every((v) => v >= -1e-9) || sides.every((v) => v <= 1e-9)
}
/** From the top left instead of the bottom left, or back. */
export const flipY = (r: Rect) => ({ ...r, y: 1 - r.y - r.height })
