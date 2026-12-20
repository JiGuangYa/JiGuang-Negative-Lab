import type { NormalizedPoint as Point, NormalizedRect as Rect } from './bridge/generated/studio'
import { clamp } from './design/Controls'
export type Edge = 'left' | 'right' | 'top' | 'bottom'
export type Handle = Edge | 'lt' | 'rt' | 'lb' | 'rb' | 'move'
export function at(el: SVGSVGElement, x: number, y: number) {
  const p = new DOMPoint(x, y).matrixTransform(el.getScreenCTM()!.inverse())
  return { x: clamp(p.x), y: clamp(1 - p.y) }
}
export function resized(r: Rect, key: Handle, p: Point, start: Point, ratio = 0, min = 0.05): Rect {
  if (key === 'move')
    return {
      ...r,
      x: clamp(r.x + p.x - start.x, 0, 1 - r.width),
      y: clamp(r.y + p.y - start.y, 0, 1 - r.height),
    }
  const left = key.startsWith('l'),
    bottom = key === 'bottom' || key.endsWith('b')
  const across = key === 'left' || key === 'right' || key.length === 2,
    vertical = key === 'bottom' || key === 'top' || key.length === 2
  const ax = left ? r.x + r.width : r.x,
    ay = bottom ? r.y + r.height : r.y
  let w = across ? clamp((p.x - ax) * (left ? -1 : 1), min, left ? ax : 1 - ax) : r.width
  let h = vertical ? clamp((p.y - ay) * (bottom ? -1 : 1), min, bottom ? ay : 1 - ay) : r.height
  if (ratio) {
    w = Math.min(
      left ? ax : 1 - ax,
      (bottom ? ay : 1 - ay) * ratio,
      Math.max(0.05, 0.05 * ratio, across ? w : h * ratio),
    )
    h = w / ratio
  }
  return { x: left ? ax - w : ax, y: bottom ? ay - h : ay, width: w, height: h }
}
export function Handles({
  rect: r,
  crop = false,
  start,
  unit = 0.01,
}: {
  rect: Rect
  crop?: boolean
  start: (h: Handle, e: React.PointerEvent) => void
  unit?: number
}) {
  const x = r.x,
    y = 1 - r.y - r.height,
    w = r.width,
    h = r.height
  const handles: [Handle, number, number, string][] = [
    ['left', 0, 0.5, 'ew'],
    ['right', 1, 0.5, 'ew'],
    ['top', 0.5, 0, 'ns'],
    ['bottom', 0.5, 1, 'ns'],
  ]
  if (crop)
    handles.push(['lt', 0, 0, 'nwse'], ['rt', 1, 0, 'nesw'], ['lb', 0, 1, 'nesw'], ['rb', 1, 1, 'nwse'])
  return (
    <g>
      <rect
        x={x}
        y={y}
        width={w}
        height={h}
        fill="transparent"
        stroke="currentColor"
        vectorEffect="non-scaling-stroke"
        strokeWidth="1.5"
        style={{ cursor: crop ? 'move' : 'inherit' }}
        onPointerDown={(e) => crop && start('move', e)}
      />
      {crop &&
        [1 / 3, 2 / 3].map((v) => (
          <path
            key={v}
            d={'M ' + (x + v * w) + ' ' + y + ' v ' + h + ' M ' + x + ' ' + (y + v * h) + ' h ' + w}
            stroke="white"
            opacity=".72"
            vectorEffect="non-scaling-stroke"
            strokeWidth="1"
          />
        ))}
      {handles.map(([edge, a, b, cursor]) => (
        <g
          key={edge}
          transform={'translate(' + (x + a * w) + ' ' + (y + b * h) + ')'}
          style={{ cursor: cursor + '-resize' }}
          onPointerDown={(e) => start(edge, e)}
        >
          {/* A local coordinate system keeps the rim at CSS pixel scale
              while the outer target stays in normalized image coordinates. */}
          <g transform={`scale(${unit / 6} ${unit / 4})`} pointerEvents="none">
            <foreignObject x={-16} y={-16} width={32} height={32}>
              <div
                className="grip"
                data-edge-shape={edge.length === 2 ? 'corner' : a === 0.5 ? 'horizontal' : 'vertical'}
              />
            </foreignObject>
          </g>
          <rect
            data-edge={edge}
            x={-unit * 2.6}
            y={-unit * 3.5}
            width={unit * 5.2}
            height={unit * 7}
            fill="transparent"
          />
        </g>
      ))}
    </g>
  )
}
export function within(outer: Rect, inner: Rect) {
  return {
    x: outer.x + inner.x * outer.width,
    y: outer.y + inner.y * outer.height,
    width: inner.width * outer.width,
    height: inner.height * outer.height,
  }
}
export function relative(r: Rect, p: Point) {
  return { x: clamp((p.x - r.x) / r.width), y: clamp((p.y - r.y) / r.height) }
}
export function inset(r: Rect) {
  return (
    'inset(' + [1 - r.y - r.height, 1 - r.x - r.width, r.y, r.x].map((v) => v * 100 + '%').join(' ') + ')'
  )
}
