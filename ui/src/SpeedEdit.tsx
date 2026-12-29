import { useEffect } from 'react'
import { composing } from './design/Controls'
import { speedEditSteps, speedEditPoints } from './bridge/generated/spec'
import type { SpeedEditControl } from './bridge/generated/studio'
import { t } from './i18n'
import { developed, shownValue } from './film'
import { command, current, get, held, ui, useUI, type UI } from './store'
import { execute, holdMilliseconds, shortcuts, showsPrinter, speedEditKeys } from './commands'
import s from './SpeedEdit.module.css'

const digits: Partial<Record<SpeedEditControl, number>> = { temperature: 0, tint: 0 }
/** The second tap within this time puts the value back, as in Studio. */
const doubleTap = 400

/** Tools, the lightbox, the test strip and the printer keys need the letters for themselves. */
const canSpeedEdit = (s: UI) => {
  const a = current(s), { state } = s
  return !!a && s.tool === 'none' && !state.lightbox && !state.testStrip && !showsPrinter(s) && !state.protection &&
    state.selectedSection !== 'trash' && !state.missingOriginals.includes(a.id)
}
/** The letter of a key. A Chinese input method that is on hides it behind "Process". */
const letterOf = (e: KeyboardEvent) =>
  e.key === 'Process' ? /^Key([A-Z])$/.exec(e.code)?.[1].toLowerCase() : e.key.length === 1 ? e.key.toLowerCase() : undefined

/** Hold a letter and turn the wheel, drag on the photo or press the arrows.
 *  A tap of the letter does what it does otherwise. */
function listen() {
  const controller = new AbortController()
  const on = { capture: true, signal: controller.signal, passive: false }
  let hold: { key: string; code: string; control: SpeedEditControl; group: string; since: number; moved: boolean } | undefined
  let tapped: { key: string; at: number } | undefined
  let dragged: { id: number; x: number; y: number } | undefined
  // The click that ends a drag, and the wheel that rolls out, are not for the photo.
  let ownsClick = false, wheeled = -Infinity
  let steps = 0, frame = 0, timer = 0

  const show = (control?: SpeedEditControl) => {
    clearTimeout(timer)
    if (get().speedEdit !== control) ui({ speedEdit: control })
  }
  const fade = () => {
    clearTimeout(timer)
    timer = window.setTimeout(() => ui({ speedEdit: undefined }), 700)
  }
  // Every movement counts, but one picture needs one command.
  function flush() {
    cancelAnimationFrame(frame)
    frame = 0
    if (hold && steps)
      void command({ type: 'speedEdit', control: hold.control, by: steps * speedEditSteps[hold.control], group: hold.group })
    steps = 0
  }
  function turn(by: number, fine: boolean) {
    if (!hold || !by) return
    moved(hold)
    steps += by * (fine ? 0.25 : 1)
    frame ||= requestAnimationFrame(flush)
  }
  function moved(now: NonNullable<typeof hold>) {
    now.moved = true
    tapped = undefined
    if (get().compare) ui({ compare: false })
    show(now.control)
  }
  function reset() {
    if (!hold) return
    flush()
    moved(hold)
    void command({ type: 'speedEdit', control: hold.control, reset: true, group: hold.group })
  }
  function end() {
    flush()
    hold = undefined
    tapped = undefined
    show()
  }
  const take = (e: Event) => {
    e.preventDefault()
    e.stopImmediatePropagation()
  }
  const onPhoto = (e: Event) => e.target instanceof Element && !!e.target.closest('main') && !e.target.closest('[role=menu],dialog')
  const isEditor = (target: EventTarget | null) => target instanceof HTMLElement &&
    !!target.closest('textarea,select,input:not([type=range],[type=checkbox]),[contenteditable=true],dialog,[role=menu]')

  window.addEventListener('keydown', (e) => {
    if (e.ctrlKey || e.altKey || e.metaKey) {
      // Ctrl+S is a command, whatever letter is still down.
      if (hold && !['Control', 'Alt', 'Meta'].includes(e.key)) end()
      return
    }
    if (composing(e) || isEditor(e.target)) {
      if (hold) end()
      return
    }
    if (hold && (!canSpeedEdit(get()) || get().sheet || get().prompt || get().error)) end()
    if (hold) {
      if (e.code === hold.code) return take(e)
      const way = { ArrowLeft: -1, ArrowDown: -1, ArrowRight: 1, ArrowUp: 1 }[e.key]
      if (way) {
        take(e)
        return turn(way, e.shiftKey)
      }
      if (e.key === 'Delete' || e.key === 'Backspace') {
        take(e)
        if (!e.repeat) reset()
        return
      }
      // Keep the first held key in charge. A second speed-edit letter must
      // not replace it or fire the command bound to its tap.
      if (speedEditKeys[letterOf(e) ?? '']) return take(e)
    }
    if (e.repeat || e.shiftKey || get().sheet || get().prompt || get().error) return
    const key = letterOf(e), control = key && speedEditKeys[key]
    if (!control || !canSpeedEdit(get())) return
    if (isEditor(e.target)) return
    take(e)
    flush()
    show()
    const now = (hold = { key, code: e.code, control, group: crypto.randomUUID(), since: e.timeStamp, moved: false })
    // Held a little longer it shows where the value is.
    timer = window.setTimeout(() => hold === now && show(control), holdMilliseconds)
  }, on)
  window.addEventListener('keyup', (e) => {
    if (!hold || e.code !== hold.code) return
    take(e)
    flush()
    const { key, control, moved, since, group } = hold
    if (moved || e.timeStamp - since >= holdMilliseconds) {
      hold = undefined
      return fade()
    }
    clearTimeout(timer)
    hold = undefined
    const name = shortcuts[key]
    if (name) return execute(name, true)
    if (tapped?.key === key && e.timeStamp - tapped.at < doubleTap) {
      tapped = undefined
      void command({ type: 'speedEdit', control, reset: true, group })
      show(control)
      fade()
    } else tapped = { key, at: e.timeStamp }
  }, on)
  // The key is released in another window then.
  window.addEventListener('blur', () => {
    dragged = undefined
    end()
  }, { signal: controller.signal })
  window.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') {
      dragged = undefined
      end()
    }
  }, { signal: controller.signal })
  window.addEventListener('focusin', (e) => {
    if (isEditor(e.target)) {
      dragged = undefined
      end()
    }
  }, { signal: controller.signal })

  window.addEventListener('wheel', (e) => {
    const rollsOut = e.timeStamp - wheeled < 200
    if (!onPhoto(e) || (!hold && !rollsOut)) return
    wheeled = e.timeStamp
    take(e)
    // Shift turns the wheel of a mouse sideways.
    const delta = -(e.deltaY || e.deltaX), size = Math.abs(delta)
    if (e.ctrlKey || !delta) return
    turn(e.deltaMode ? Math.sign(delta) : size < 50 ? delta / speedEditPoints : Math.sign(delta) * Math.max(1, Math.round(size / 100)), e.shiftKey)
  }, on)
  window.addEventListener('pointerdown', (e) => {
    ownsClick = false
    if (!hold || e.button !== 0 || !onPhoto(e)) return
    take(e)
    ownsClick = true
    dragged = { id: e.pointerId, x: e.clientX, y: e.clientY }
    ;(e.target as Element).setPointerCapture(e.pointerId)
  }, on)
  window.addEventListener('pointermove', (e) => {
    if (dragged?.id !== e.pointerId) return
    take(e)
    // Up and to the right is more.
    turn((e.clientX - dragged.x - (e.clientY - dragged.y)) / speedEditPoints, e.shiftKey)
    dragged = { id: e.pointerId, x: e.clientX, y: e.clientY }
  }, on)
  for (const type of ['pointerup', 'pointercancel'] as const)
    window.addEventListener(type, (e) => {
      if (dragged?.id !== e.pointerId) return
      take(e)
      dragged = undefined
    }, on)
  for (const type of ['mousedown', 'mouseup', 'click'] as const)
    window.addEventListener(type, (e) => { if (ownsClick) take(e) }, on)
  window.addEventListener('dblclick', (e) => {
    if (!ownsClick) return
    take(e)
    reset()
  }, on)
  return () => {
    end()
    controller.abort()
  }
}

/** The value of a held key, large and calm above the lower edge of the photo. */
export function SpeedEdit() {
  useEffect(listen, [])
  const control = useUI((s) => s.speedEdit),
    // The message above the toolbar says why photos were left out.
    hasNotice = useUI((s) => !!s.toast),
    d = useUI((s) => current(s)?.adjustments),
    // Locked photos stay as they are.
    count = useUI((s) => s.state.selectedAssetIDs.filter((id) => {
      const asset = s.state.rolls.flatMap((r) => r.assets).find((x) => x.id === id)
      return !!asset && developed(asset) && !held(s, id) &&
        (control !== 'saturation' || !asset.adjustments.monochrome?.isEnabled)
    }).length)
  if (!control || !d) return null
  const places = digits[control] ?? 2,
    value = +shownValue(control, d[control]).toFixed(places)
  return (
    <div className={'floating ' + s.readout + (hasNotice ? ' ' + s.raised : '')} data-feature="edit.speed-edit" role="status">
      <span>{t('inspector.' + control)}</span>
      <output>{(value > 0 ? '+' : value < 0 ? '−' : '') + Math.abs(value).toFixed(places)}</output>
      {count > 1 && <small>{t('speedEdit.count', count)}</small>}
    </div>
  )
}
