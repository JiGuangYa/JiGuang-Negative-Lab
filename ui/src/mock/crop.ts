import type { CropGrip, NormalizedPoint as Point, NormalizedRect as Rect } from '../bridge/generated/studio'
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
