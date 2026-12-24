import type { NormalizedPoint as Point, NormalizedRect as Rect } from './bridge/generated/studio'
import { clamp } from './design/Controls'
export type Edge = 'left' | 'right' | 'top' | 'bottom'
export type Handle = Edge | 'topLeft' | 'topRight' | 'bottomLeft' | 'bottomRight' | 'move'
export function at(el: SVGSVGElement, x: number, y: number) {
  const p = new DOMPoint(x, y).matrixTransform(el.getScreenCTM()!.inverse())
  return { x: clamp(p.x), y: clamp(1 - p.y) }
}
const around = ['top', 'right', 'bottom', 'left'] as const
/** The side of the scan one sees at `edge` of a turned and then mirrored photo. */
export function sourceEdge(edge: Edge, turns = 0, mirrored = false): Edge {
  const upright = { left: 'right', right: 'left', top: 'top', bottom: 'bottom' } as const
  const at = around.indexOf(mirrored ? upright[edge] : edge)
  return around[(((at - turns) % 4) + 4) % 4]
}
/** A corner moves its two sides. */
export const edgesOf = (h: Exclude<Handle, 'move'>) =>
  (['top', 'bottom', 'left', 'right'] as const).filter((edge) => h.toLowerCase().includes(edge))
/** One edge of a frame outline. What was grabbed keeps its distance to the pointer. */
export function resized(r: Rect, edge: Edge, p: Point, start: Point, min = 0.05): Rect {
  const dx = p.x - start.x,
    dy = p.y - start.y,
    right = r.x + r.width,
    top = r.y + r.height
  switch (edge) {
    case 'left': {
      const x = clamp(r.x + dx, 0, right - min)
      return { ...r, x, width: right - x }
    }
    case 'right':
      return { ...r, width: clamp(right + dx, r.x + min, 1) - r.x }
    case 'bottom': {
      const y = clamp(r.y + dy, 0, top - min)
      return { ...r, y, height: top - y }
    }
    case 'top':
      return { ...r, height: clamp(top + dy, r.y + min, 1) - r.y }
  }
}
export function Handles({
  rect: r,
  crop = false,
  turned = false,
  mirrored = false,
  start,
  size,
  parts = 3,
}: {
  rect: Rect
  crop?: boolean
  /** By a quarter, so the pointer over a side has to turn too. */
  turned?: boolean
  mirrored?: boolean
  start: (h: Handle, e: React.PointerEvent) => void
  /** The picture on screen, so grips keep their size and shape. */
  size: { width: number; height: number }
  /** Thirds to compose, a finer grid to find the horizon. */
  parts?: number
}) {
  const sx = 1 / Math.max(1, size.width),
    sy = 1 / Math.max(1, size.height)
  const x = r.x,
    y = 1 - r.y - r.height,
    w = r.width,
    h = r.height
  const [across, down] = turned ? ['ns', 'ew'] : ['ew', 'ns'],
    [falling, rising] = turned !== mirrored ? ['nesw', 'nwse'] : ['nwse', 'nesw']
  const handles: [Handle, number, number, string][] = [
    ['left', 0, 0.5, across],
    ['right', 1, 0.5, across],
    ['top', 0.5, 0, down],
    ['bottom', 0.5, 1, down],
    ['topLeft', 0, 0, falling],
    ['topRight', 1, 0, rising],
    ['bottomLeft', 0, 1, rising],
    ['bottomRight', 1, 1, falling],
  ]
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
        Array.from({ length: parts - 1 }, (_, i) => (i + 1) / parts).map((v) => (
          <path
            key={v}
            d={'M ' + (x + v * w) + ' ' + y + ' v ' + h + ' M ' + x + ' ' + (y + v * h) + ' h ' + w}
            stroke="white"
            opacity=".72"
            vectorEffect="non-scaling-stroke"
            strokeWidth="1"
          />
        ))}
      {/* An edge can be taken anywhere along its length. */}
      {handles.slice(0, 4).map(([edge, a, b, cursor]) => (
        <rect
          key={'side-' + edge}
          x={x + (b === 0.5 ? a * w - 8 * sx : 0)}
          y={y + (a === 0.5 ? b * h - 8 * sy : 0)}
          width={b === 0.5 ? 16 * sx : w}
          height={a === 0.5 ? 16 * sy : h}
          fill="transparent"
          style={{ cursor: cursor + '-resize' }}
          onPointerDown={(e) => start(edge, e)}
        />
      ))}
      {handles.map(([edge, a, b, cursor]) => (
        <g
          key={edge}
          transform={'translate(' + (x + a * w) + ' ' + (y + b * h) + ')'}
          style={{ cursor: cursor + '-resize' }}
          onPointerDown={(e) => start(edge, e)}
        >
          {/* A local coordinate system keeps the grip at CSS pixel scale. */}
          <g transform={`scale(${sx} ${sy})`} pointerEvents="none">
            <foreignObject x={-16} y={-16} width={32} height={32}>
              <div
                className="grip"
                data-edge-shape={a !== 0.5 && b !== 0.5 ? 'corner' : a === 0.5 ? 'horizontal' : 'vertical'}
              />
            </foreignObject>
          </g>
          <rect
            data-edge={edge}
            x={-sx * (b === 0.5 ? 14 : a === 0.5 ? 22 : 18)}
            y={-sy * (a === 0.5 ? 14 : b === 0.5 ? 22 : 18)}
            width={sx * (b === 0.5 ? 28 : a === 0.5 ? 44 : 36)}
            height={sy * (a === 0.5 ? 28 : b === 0.5 ? 44 : 36)}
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
export function inset(r: Rect) {
  return (
    'inset(' + [1 - r.y - r.height, 1 - r.x - r.width, r.y, r.x].map((v) => v * 100 + '%').join(' ') + ')'
  )
}
