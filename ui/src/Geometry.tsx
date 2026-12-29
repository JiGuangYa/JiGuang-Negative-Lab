import type { CropGuideLine, NormalizedPoint as Point, NormalizedRect as Rect } from './bridge/generated/studio'
import { clamp } from './design/Controls'
import { t } from './i18n'
export type Edge = 'left' | 'right' | 'top' | 'bottom'
export type Handle = Edge | 'topLeft' | 'topRight' | 'bottomLeft' | 'bottomRight' | 'move'
/** Grips are in displayed coordinates. Announce both axes for a point and
 * just the changing edge for a one-dimensional adjustment. */
export function canvasSlider(label: string, { x, y }: Point, axis?: 'x' | 'y') {
  const percent = (v: number) => Math.round(10000 * v) / 100
  return {
    role: 'slider',
    tabIndex: 0,
    'aria-label': label,
    'aria-description': t('canvas.handleKeys'),
    'aria-orientation': axis === 'y' ? 'vertical' as const : undefined,
    'aria-valuenow': percent(clamp(axis === 'y' ? y : x)),
    'aria-valuetext': axis ? percent(axis === 'y' ? y : x) + '%' : `X ${percent(x)}%, Y ${percent(y)}%`,
  }
}
export function at(el: SVGSVGElement, x: number, y: number) {
  const p = new DOMPoint(x, y).matrixTransform(el.getScreenCTM()!.inverse())
  return { x: clamp(p.x), y: clamp(1 - p.y) }
}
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
  start,
  size,
  lines,
}: {
  rect: Rect
  crop?: boolean
  start: (h: Handle, e: React.PointerEvent) => void
  /** The picture on screen, so grips keep their size and shape. */
  size: { width: number; height: number }
  /** Drawn over the rectangle, measured from its top left. */
  lines?: CropGuideLine[]
}) {
  const sx = 1 / Math.max(1, size.width),
    sy = 1 / Math.max(1, size.height)
  const x = r.x,
    y = 1 - r.y - r.height,
    w = r.width,
    h = r.height
  const handles: [Handle, number, number, string][] = [
    ['left', 0, 0.5, 'ew'],
    ['right', 1, 0.5, 'ew'],
    ['top', 0.5, 0, 'ns'],
    ['bottom', 0.5, 1, 'ns'],
    ['topLeft', 0, 0, 'nwse'],
    ['topRight', 1, 0, 'nesw'],
    ['bottomRight', 1, 1, 'nwse'],
    ['bottomLeft', 0, 1, 'nesw'],
  ]
  return (
    <g>
      <rect
        {...(crop && canvasSlider(t('canvas.crop'), { x, y }))}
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
      {!!lines?.length && (
        <g data-feature="canvas.guides" pointerEvents="none">
          {['#0006', '#fffb'].map((stroke, i) =>
            lines.map((l, n) => (
              <line
                key={i + '/' + n}
                x1={x + l.x1 * w}
                y1={y + l.y1 * h}
                x2={x + l.x2 * w}
                y2={y + l.y2 * h}
                stroke={stroke}
                vectorEffect="non-scaling-stroke"
                strokeWidth={i ? 1 : 2.4}
              />
            )),
          )}
        </g>
      )}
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
            {...(crop && canvasSlider(
              t((a === 0.5 || b === 0.5 ? 'inspector.frame.' : 'canvas.') + edge),
              { x: x + a * w, y: y + b * h },
              a === 0.5 ? 'y' : b === 0.5 ? 'x' : undefined,
            ))}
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
