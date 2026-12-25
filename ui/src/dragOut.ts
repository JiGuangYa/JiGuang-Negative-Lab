import type { PointerEvent } from 'react'
import { command } from './store'

/** A drag from a thumbnail takes the finished photo to another program. The
 * window runs it, so Studio only hears where it started and that the button
 * went up again before the files were there. */
export function dragOut(e: PointerEvent, id: string) {
  if (e.button || e.ctrlKey || e.pointerType !== 'mouse') return
  const { clientX, clientY } = e
  let started = false
  const end = () => {
    window.removeEventListener('pointermove', move)
    window.removeEventListener('pointerup', end)
    if (!started) return
    void command({ type: 'dragOut' })
    // The way back to the thumbnail is no click.
    const swallow = (click: Event) => click.stopPropagation()
    window.addEventListener('click', swallow, { capture: true, once: true })
    window.setTimeout(() => window.removeEventListener('click', swallow, true))
  }
  const move = (e: globalThis.PointerEvent) => {
    if (!(e.buttons & 1)) return end()
    if (started || Math.hypot(e.clientX - clientX, e.clientY - clientY) < 6) return
    started = true
    void command({ type: 'dragOut', id })
  }
  window.addEventListener('pointermove', move)
  window.addEventListener('pointerup', end)
}
