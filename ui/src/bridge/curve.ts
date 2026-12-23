import { curveLimits } from './generated/spec'
import type { CurvePoint } from './generated/studio'

// The editor draws and edits at the speed of the pointer, so the shape of the
// curve is worked out here as well. `ToneCurve` and `CurveDrag` in JNLCore are
// the reference; ui/tests/curve.test.ts holds values taken from them, and
// Studio puts every curve it receives in order again.
export const line: CurvePoint[] = [{ x: 0, y: 0 }, { x: 1, y: 1 }]
const clamp = (v: number, low = 0, high = 1) => Math.min(high, Math.max(low, v))
export const isLine = (points: CurvePoint[]) =>
  points[0].x === 0 && points[points.length - 1].x === 1 && points.every((p) => Math.abs(p.x - p.y) < 1e-6)

/** Monotone cubic through the points. */
export function curveValues(p: CurvePoint[], inputs: number[]) {
  const last = p.length - 1,
    width = Array.from({ length: last }, (_, i) => p[i + 1].x - p[i].x),
    slope = width.map((w, i) => (p[i + 1].y - p[i].y) / w),
    tangent = p.map((_, i) => {
      if (i === 0 || i === last || slope[i - 1] * slope[i] <= 0) return 0
      const a = 2 * width[i] + width[i - 1],
        b = width[i] + 2 * width[i - 1]
      return (a + b) / (a / slope[i - 1] + b / slope[i])
    })
  const end = (s: number, next: number) => {
    const v = (3 * s - next) / 2
    return v * s <= 0 ? 0 : Math.abs(v) > 3 * Math.abs(s) ? 3 * s : v
  }
  tangent[0] = last > 1 ? end(slope[0], tangent[1]) : slope[0]
  tangent[last] = last > 1 ? end(slope[last - 1], tangent[last - 1]) : slope[0]
  return inputs.map((x) => {
    if (x <= p[0].x) return p[0].y
    if (x >= p[last].x) return p[last].y
    const i = p.findIndex((q) => q.x > x) - 1,
      h = width[i],
      t = (x - p[i].x) / h,
      s = 1 - t
    return clamp(
      (p[i].y * (1 + 2 * t) + h * tangent[i] * t) * s * s + (p[i + 1].y * (1 + 2 * s) - h * tangent[i + 1] * s) * t * t,
    )
  })
}

export function movePoint(index: number, to: CurvePoint, points: CurvePoint[]) {
  const low = index === 0 ? 0 : points[index - 1].x + curveLimits.gap,
    high = index === points.length - 1 ? 1 : points[index + 1].x - curveLimits.gap
  return points.with(index, { x: clamp(to.x, low, high), y: clamp(to.y) })
}

/** The two ends cannot be removed; they go back to their corner. */
export function removePoint(index: number, points: CurvePoint[]) {
  if (index === 0) return points.with(0, line[0])
  if (index === points.length - 1) return points.with(index, line[1])
  return points.toSpliced(index, 1)
}

/** One press on the curve: takes the point under the pointer or puts a new one
 *  on the curve, and keeps the distance between pointer and point. */
export function takePoint(press: CurvePoint, points: CurvePoint[], reach: number) {
  const distances = points.map((p) => Math.hypot(p.x - press.x, p.y - press.y))
  let index = distances.indexOf(Math.min(...distances)),
    start = points
  if (distances[index] > reach) {
    // No room beside a point: the press means the point itself.
    index = points.findIndex((p) => Math.abs(p.x - press.x) < curveLimits.gap)
    if (index < 0) {
      if (points.length >= curveLimits.points || press.x <= 0 || press.x >= 1) return
      index = points.findIndex((p) => p.x > press.x)
      if (index < 0) index = points.length
      start = points.toSpliced(index, 0, { x: press.x, y: curveValues(points, [press.x])[0] })
    }
  }
  const dx = start[index].x - press.x,
    dy = start[index].y - press.y
  return {
    index,
    at(to: CurvePoint): { points: CurvePoint[]; index?: number } {
      const outside = Math.max(-to.x, to.x - 1, -to.y, to.y - 1)
      if (outside > curveLimits.drop && index > 0 && index < start.length - 1) return { points: removePoint(index, start) }
      return { points: movePoint(index, { x: to.x + dx, y: to.y + dy }, start), index }
    },
  }
}
