import { useLayoutEffect, useRef, type ComponentProps, type RefObject } from 'react'
import s from './ScrollViewer.module.css'

// Keep the real scrollport (wheel, touch, keyboard and virtualization) and
// paint a thumb over it. No gutter or relayout when a panel gains a scrollbar.
export function ScrollViewer({
  horizontal = false,
  viewport,
  children,
  className,
  ...props
}: ComponentProps<'div'> & {
  horizontal?: boolean
  viewport?: RefObject<HTMLDivElement | null>
  'data-feature'?: string
}) {
  const local = useRef<HTMLDivElement>(null)
  const ref = viewport ?? local
  const thumb = useRef<HTMLDivElement>(null)
  const drag = useRef(0)
  const scroll = horizontal ? 'scrollLeft' : 'scrollTop'
  const dimension = horizontal ? 'width' : 'height'
  const client = horizontal ? 'clientWidth' : 'clientHeight'
  const extent = horizontal ? 'scrollWidth' : 'scrollHeight'
  const coord = horizontal ? 'clientX' : 'clientY'
  useLayoutEffect(() => {
    const el = ref.current!,
      handle = thumb.current!
    function sync() {
      const size = el[client],
        max = el[extent] - size
      handle.hidden = max <= 0
      if (max <= 0) return
      const length = Math.max(24, (size * size) / el[extent])
      const offset = ((size - length) * el[scroll]) / max
      handle.style[dimension] = length + 'px'
      handle.style.transform = (horizontal ? 'translateX(' : 'translateY(') + offset + 'px)'
    }
    const measure = () => {
      sync()
      // Read-only lists (notably the shortcuts dialog) have no tab stop
      // from which to scroll. Avoid an extra stop on interactive panes.
      if (props.tabIndex !== undefined) return
      const readOnly = !el.querySelector('button:enabled,input:enabled,select:enabled,a[href],[tabindex="0"]')
      if (!handle.hidden && readOnly) el.tabIndex = 0
      else el.removeAttribute('tabindex')
    }
    const observer = new ResizeObserver(measure)
    observer.observe(el)
    observer.observe(el.firstElementChild!)
    el.addEventListener('scroll', sync)
    measure()
    return () => {
      observer.disconnect()
      el.removeEventListener('scroll', sync)
    }
  }, [horizontal, ref, client, extent, dimension, scroll, props.tabIndex])
  return (
    <div className={s.viewer} data-horizontal={horizontal}>
      <div {...props} ref={ref} className={s.viewport}>
        <div className={className}>{children}</div>
      </div>
      <div
        aria-hidden="true"
        className={s.thumb}
        ref={thumb}
        onPointerDown={(e) => {
          e.currentTarget.setPointerCapture(e.pointerId)
          drag.current = e[coord] - e.currentTarget.getBoundingClientRect()[horizontal ? 'x' : 'y']
        }}
        onPointerMove={(e) => {
          if (!e.currentTarget.hasPointerCapture(e.pointerId)) return
          const el = ref.current!
          const pos = e[coord] - el.getBoundingClientRect()[horizontal ? 'x' : 'y'] - drag.current
          el[scroll] = (pos * (el[extent] - el[client])) / Math.max(1, el[client] - e.currentTarget[client])
        }}
        onWheel={(e) => {
          ref.current![scroll] += horizontal ? e.deltaX || e.deltaY : e.deltaY
        }}
      />
    </div>
  )
}
