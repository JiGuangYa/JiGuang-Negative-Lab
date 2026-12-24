import type {
  CropGuide, CropGuideLine, FilmAdjustments, FilmAsset, NormalizedPoint as Point, NormalizedRect as Rect, PictureMap, ScanLevel,
} from '../bridge/generated/studio'
import { frame, full } from '../bridge/generated/spec'
import { around, flipY, through } from '../bridge/picture'

/** Stands in for ScanLevel.swift in the browser preview: the scan is turned
 *  upright, then the film frame and the crop are cut from it. */
type Matrix = number[]
function unitSquare([a, b, c, d]: Point[]): Matrix {
  const sx = a.x - b.x + c.x - d.x,
    sy = a.y - b.y + c.y - d.y,
    dx1 = b.x - c.x, dx2 = d.x - c.x, dy1 = b.y - c.y, dy2 = d.y - c.y,
    area = dx1 * dy2 - dx2 * dy1,
    g = (sx * dy2 - dx2 * sy) / area,
    h = (dx1 * sy - sx * dy1) / area
  return [b.x - a.x + g * b.x, d.x - a.x + h * d.x, a.x, b.y - a.y + g * b.y, d.y - a.y + h * d.y, a.y, g, h, 1]
}
function inverted(m: Matrix): Matrix {
  const [a, b, c, d, e, f, g, h, i] = m,
    x = e * i - f * h, y = f * g - d * i, z = d * h - e * g,
    det = a * x + b * y + c * z
  return [x, c * h - b * i, b * f - c * e, y, a * i - c * g, c * d - a * f, z, b * g - a * h, a * e - b * d].map((v) => v / det)
}
const levelScan = (aspect: number): ScanLevel => ({ aspect, degrees: 0, vertical: 0, horizontal: 0 })
export function scanLevel(d: FilmAdjustments, aspect: number): ScanLevel {
  let degrees = d.straightenDegrees ?? 0,
    vertical = d.keystoneVertical ?? 0,
    horizontal = d.keystoneHorizontal ?? 0
  if (d.isHorizontallyFlipped) [degrees, horizontal] = [-degrees, -horizontal]
  for (let i = 0; i < (d.rotationQuarterTurns ?? 0) % 4; i++) [vertical, horizontal] = [-horizontal, vertical]
  return { aspect, degrees, vertical, horizontal }
}
const canvases = new Map<string, ReturnType<typeof makeCanvas>>()
function canvas(level: ScanLevel) {
  const key = Object.values(level).join()
  if (!canvases.has(key)) {
    if (canvases.size > 40) canvases.clear()
    canvases.set(key, makeCanvas(level))
  }
  return canvases.get(key)!
}
function makeCanvas({ aspect, degrees, vertical, horizontal }: ScanLevel) {
  const dx = vertical * 0.2 * aspect, dy = horizontal * 0.2,
    r = (degrees * Math.PI) / 180
  const corners = [[-dx, -dy], [aspect + dx, dy], [aspect - dx, 1 - dy], [dx, 1 + dy]].map(([px, py]) => {
    const x = px - aspect / 2, y = py - 0.5
    return { x: x * Math.cos(r) - y * Math.sin(r), y: x * Math.sin(r) + y * Math.cos(r) }
  })
  const box = around(corners),
    [a, b, c, d] = corners.map((p) => ({ x: (p.x - box.x) / box.width, y: 1 - (p.y - box.y) / box.height })),
    forward = unitSquare([d, c, b, a])
  return { forward, back: inverted(forward), scaleX: box.width / aspect, scaleY: box.height }
}
const middle = (r: Rect) => ({ x: r.x + r.width / 2, y: r.y + r.height / 2 })
const cornersOf = ({ x, y, width, height }: Rect) => [
  { x, y: y + height }, { x: x + width, y: y + height }, { x: x + width, y }, { x, y },
]
function lies(on: ScanLevel, rect: Rect) {
  const { back } = canvas(on)
  return cornersOf(rect).every((corner) => {
    const p = through(back, corner)
    return p.x >= -1e-7 && p.y >= -1e-7 && p.x <= 1 + 1e-7 && p.y <= 1 + 1e-7
  })
}
function largest(holds: (share: number) => boolean) {
  if (holds(1)) return 1
  let low = 0, high = 1
  for (let i = 0; i < 30; i++) {
    const at = (low + high) / 2
    if (holds(at)) low = at
    else high = at
  }
  return low
}
/** A rectangle drawn on one level of the scan as it lies on another. */
export function place(rect: Rect, from: ScanLevel, on: ScanLevel): Rect {
  if (from.degrees === on.degrees && from.vertical === on.vertical && from.horizontal === on.horizontal) return rect
  const before = canvas(from), after = canvas(on),
    c = through(after.forward, through(before.back, middle(rect))),
    width = (rect.width * before.scaleX) / after.scaleX, height = (rect.height * before.scaleY) / after.scaleY
  const scaled = (share: number) => ({
    x: c.x - (width * share) / 2, y: c.y - (height * share) / 2, width: width * share, height: height * share,
  })
  return scaled(largest((share) => lies(on, scaled(share))))
}
/** The film frame on the upright scan. */
export function frameOn(a: FilmAsset, level: ScanLevel): Rect {
  const found = a.filmAnalysis
  if (!found) return place(full, levelScan(level.aspect), level)
  return found.manualAperture
    ? place(found.manualAperture, found.manualApertureLevel ?? levelScan(level.aspect), level)
    : place(found.aperture ?? frame, found.apertureLevel ?? levelScan(level.aspect), level)
}
function oriented(d: FilmAdjustments, p: Point): Point {
  for (let i = 0; i < (d.rotationQuarterTurns ?? 0) % 4; i++) p = { x: 1 - p.y, y: p.x }
  return d.isHorizontallyFlipped ? { x: 1 - p.x, y: p.y } : p
}
function unoriented(d: FilmAdjustments, p: Point): Point {
  if (d.isHorizontallyFlipped) p = { x: 1 - p.x, y: p.y }
  for (let i = 0; i < (d.rotationQuarterTurns ?? 0) % 4; i++) p = { x: p.y, y: 1 - p.x }
  return p
}
export type Shows = 'finished' | 'crop' | 'whole'
/** How a photo of a scan of this size is shown. */
export function pictureOf(a: FilmAsset, scan: { width: number; height: number }, shows: Shows, framed = a.isConverted): PictureMap {
  const d = a.adjustments,
    level = scanLevel(d, scan.width / scan.height),
    c = canvas(level),
    aperture = frameOn(framed ? a : { ...a, filmAnalysis: undefined }, level),
    keeps = shows === 'finished' && d.preserveSprockets && framed
  let window = shows === 'whole' ? full : aperture
  if (keeps) {
    const inner = place(full, levelScan(level.aspect), level)
    window = around([...cornersOf(inner), ...cornersOf(aperture)])
  }
  const crop = (shows === 'finished' && !keeps && d.crop?.rect) || full
  const shown = (p: Point) => {
    const at = oriented(d, { x: (p.x - window.x) / window.width, y: 1 - (p.y - window.y) / window.height })
    return { x: (at.x - crop.x) / crop.width, y: (at.y - crop.y) / crop.height }
  }
  const matrix = unitSquare([{ x: 0, y: 0 }, { x: 1, y: 0 }, { x: 1, y: 1 }, { x: 0, y: 1 }].map((p) => shown(through(c.forward, p))))
  let width = scan.width * c.scaleX * window.width,
    height = scan.height * c.scaleY * window.height
  if ((d.rotationQuarterTurns ?? 0) % 2) [width, height] = [height, width]
  return {
    width: Math.max(1, Math.round(width * crop.width)),
    height: Math.max(1, Math.round(height * crop.height)),
    matrix,
    inverse: inverted(matrix),
    frame: cornersOf(aperture).map(shown),
    scan: shows === 'whole' && (level.degrees || level.vertical || level.horizontal)
      ? cornersOf(full).map((p) => through(matrix, p))
      : undefined,
  }
}
/** A frame drawn on the whole scan as it is shown, as far as the scan reaches. */
export function drawnFrame(a: FilmAsset, scan: { width: number; height: number }, start: Rect, target: Rect) {
  const level = scanLevel(a.adjustments, scan.width / scan.height)
  const onCanvas = (r: Rect) => flipY(around(cornersOf(r).map((p) => unoriented(a.adjustments, p))))
  const from = onCanvas(start), to = onCanvas(target)
  const between = (share: number) => {
    const mix = (key: keyof Rect) => from[key] + (to[key] - from[key]) * share
    return { x: mix('x'), y: mix('y'), width: mix('width'), height: mix('height') }
  }
  return { manualAperture: between(largest((share) => lies(level, between(share)))), manualApertureLevel: level }
}
const cross = (places: number[]): CropGuideLine[] =>
  places.flatMap((v) => [{ x1: v, y1: 0, x2: v, y2: 1 }, { x1: 0, y1: v, x2: 1, y2: v }])
export function guideLines(guide: CropGuide, aspect: number): CropGuideLine[] {
  const across = Math.min(1, 1 / aspect), down = Math.min(1, aspect), foot = 1 / (1 + aspect * aspect)
  return {
    thirds: cross([1 / 3, 2 / 3]),
    golden: cross([0.381966, 0.618034]),
    center: cross([0.5]),
    grid: cross([1, 2, 3, 4, 5].map((v) => v / 6)),
    none: [],
    diagonal: [
      { x1: 0, y1: 0, x2: across, y2: down }, { x1: 1, y1: 0, x2: 1 - across, y2: down },
      { x1: 0, y1: 1, x2: across, y2: 1 - down }, { x1: 1, y1: 1, x2: 1 - across, y2: 1 - down },
    ],
    triangle: [
      { x1: 0, y1: 1, x2: 1, y2: 0 },
      { x1: 0, y1: 0, x2: foot, y2: 1 - foot }, { x1: 1, y1: 1, x2: 1 - foot, y2: foot },
    ],
  }[guide]
}
