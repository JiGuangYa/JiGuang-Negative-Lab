import { clamp } from './design/Controls'

// Zoom is relative to the fitted picture and the offset is a share of it, so
// linked panes show the same place even if their pictures differ in size.
export type View = { z: number; x: number; y: number }
export const fit: View = { z: 1, x: 0, y: 0 }
export const bounded = ({ z, x, y }: View): View => {
  const edge = Math.max(0, z - 1) / 2
  return { z, x: clamp(x, -edge, edge), y: clamp(y, -edge, edge) }
}
/** What lies under the anchor stays there. */
export const zoomed = (v: View, z: number, x = 0, y = 0): View =>
  bounded({ z, x: x - ((x - v.x) * z) / v.z, y: y - ((y - v.y) * z) / v.z })

/**
 * One zoom for all photos next to each other. A photo that was scanned a little
 * apart can be moved alone; it keeps that distance, a share of the picture,
 * while all move. `SurveyZoom` in LinkedZoom.swift does the same on macOS.
 */
export type Linked = { shared: View; nudges: Record<string, { x: number; y: number }> }
export const linkedFit: Linked = { shared: fit, nudges: {} }
export const limit = (actual: number) => Math.max(6, 2 * actual)
export const paneOf = ({ shared: v, nudges }: Linked, id: string): View => {
  const n = nudges[id]
  return n ? bounded({ z: v.z, x: v.x + n.x * v.z, y: v.y + n.y * v.z }) : v
}
const follow = (l: Linked, id: string, v: View): Linked => {
  const n = l.nudges[id] ?? { x: 0, y: 0 }
  return { ...l, shared: bounded({ z: v.z, x: v.x - n.x * v.z, y: v.y - n.y * v.z }) }
}
export const zoomIn = (l: Linked, id: string, z: number, actual: number, x = 0, y = 0) =>
  follow(l, id, zoomed(paneOf(l, id), clamp(z, 1, limit(actual)), x, y))
export const toggleIn = (l: Linked, id: string, actual: number, x = 0, y = 0) =>
  l.shared.z === 1 ? zoomIn(l, id, actual > 1.05 ? actual : 2, actual, x, y) : { ...l, shared: fit }
export function moveIn(l: Linked, id: string, x: number, y: number, alone: boolean): Linked {
  if (l.shared.z === 1) return l
  const v = bounded({ z: l.shared.z, x, y })
  if (!alone) return follow(l, id, v)
  const n = { x: (v.x - l.shared.x) / v.z, y: (v.y - l.shared.y) / v.z },
    { [id]: _, ...nudges } = l.nudges
  return { ...l, nudges: Math.abs(n.x) + Math.abs(n.y) < 1e-6 ? nudges : { ...nudges, [id]: n } }
}
