import type { PointerEvent } from 'react'
import { t } from './i18n'
import { command, get, subscribe } from './store'

/** Where photos can land inside JNL: `data-takes` on a row or a thumbnail. */
type Landing = { el: HTMLElement; kind: string; id: string; after: boolean }

function landing(x: number, y: number): Landing | undefined {
  const el = document.elementFromPoint(x, y)?.closest<HTMLElement>('[data-takes]')
  if (!el) return
  const [kind, id] = el.dataset.takes!.split(' '),
    { left, width } = el.getBoundingClientRect()
  return { el, kind, id, after: x > left + width / 2 }
}
/** What letting go would do, under the picture. */
const tips: Record<string, string> = {
  roll: '<span data-feature="library.drop"></span>',
  album: '<span data-feature="album.drop"></span>',
  photo: '<span data-feature="album.arrange-drag" hidden></span>',
}
function tip({ kind, id }: Landing) {
  const el = document.createElement('div'),
    { rolls, photoAlbums } = get().state,
    name = (kind === 'roll' ? rolls : photoAlbums).find((x) => x.id === id)?.name
  el.innerHTML = tips[kind]
  if (name !== undefined) el.firstElementChild!.textContent = t('drop.' + kind, name)
  return el
}
/** The list under the pointer runs on while it waits at one of the ends. */
function scrollAt(x: number, y: number) {
  const speed = (low: number, high: number) => (low < 36 ? (low - 36) / 3 : high < 36 ? (36 - high) / 3 : 0)
  for (let el = document.elementFromPoint(x, y)?.parentElement; el; el = el.parentElement) {
    const { left, top } = el.getBoundingClientRect(), style = getComputedStyle(el)
    if (el.scrollHeight > el.clientHeight + 1 && /auto|scroll/.test(style.overflowY)) {
      el.scrollTop += speed(y - top, top + el.clientHeight - y)
      return
    }
    if (el.scrollWidth > el.clientWidth + 1 && /auto|scroll/.test(style.overflowX)) {
      el.scrollLeft += speed(x - left, left + el.clientWidth - x)
      return
    }
  }
}

/** A drag from a thumbnail puts photos on a roll or an album, or elsewhere in
 * the order of an album. Outside the window it takes the finished photos to
 * another program: the window runs that drag, so Studio only hears where it
 * left and that the button went up again before the files were there. */
export function dragPhoto(e: PointerEvent<HTMLElement>, id: string) {
  if (e.button || e.ctrlKey || e.pointerType !== 'mouse') return
  const { clientX, clientY } = e,
    picture = e.currentTarget.querySelector('canvas')
  let started = false,
    outside = false,
    x = clientX,
    y = clientY,
    ghost: HTMLElement | undefined,
    copy: HTMLCanvasElement | undefined,
    mark: Landing | undefined,
    frame = 0,
    watch = 0
  const show = (next?: Landing) => {
    if (next?.el !== mark?.el) {
      delete mark?.el.dataset.lands
      ghost?.querySelector('div')?.remove()
      if (next) ghost?.append(tip(next))
    }
    mark = next
    if (next) next.el.dataset.lands = next.kind !== 'photo' ? 'on' : next.after ? 'after' : 'before'
  }
  /** While the window carries files, nothing here may look like a target. */
  const away = () => outside || !!get().state.draggingOut
  const draw = () => {
    if (ghost) {
      ghost.hidden = away()
      ghost.style.transform = `translate(${x + 14}px, ${y + 10}px)`
    }
    show(away() ? undefined : landing(x, y))
  }
  /** The thumbnail may be painted a moment after the drag began. */
  const paint = () => {
    if (!copy || !picture?.isConnected || !picture.width || !picture.height) return
    if (copy.width !== picture.width) copy.width = picture.width
    if (copy.height !== picture.height) copy.height = picture.height
    copy.getContext('2d')?.drawImage(picture, 0, 0)
  }
  const run = () => {
    paint()
    if (!away()) scrollAt(x, y)
    draw()
    frame = requestAnimationFrame(run)
  }
  const begin = () => {
    started = true
    const { selectedAssetIDs } = get().state,
      count = selectedAssetIDs.includes(id) ? selectedAssetIDs.length : 1
    ghost = document.createElement('div')
    ghost.className = 'dragged'
    ghost.setAttribute('aria-hidden', 'true')
    if (picture) {
      copy = document.createElement('canvas')
      ghost.append(copy)
    }
    if (count > 1) ghost.append(Object.assign(document.createElement('b'), { textContent: String(count) }))
    document.body.append(ghost)
    document.documentElement.dataset.dragging = 'true'
    // Another window may lie over the page, which only the host can tell.
    if (get().state.enabledCommands)
      watch = window.setInterval(() => { if (!away()) void command({ type: 'dragOut', id, place: 'inside' }) }, 300)
    run()
  }
  const leave = () => {
    if (outside) return
    outside = true
    draw()
    void command({ type: 'dragOut', id })
  }
  const stop = () => {
    window.removeEventListener('pointermove', move)
    window.removeEventListener('pointerup', end)
    window.removeEventListener('pointercancel', cancel)
    window.removeEventListener('keydown', key, true)
    window.removeEventListener('blur', leave)
    cancelAnimationFrame(frame)
    clearInterval(watch)
    unsubscribe()
    show()
    ghost?.remove()
    delete document.documentElement.dataset.dragging
  }
  const swallowClick = () => {
    // The way back to the thumbnail is no click.
    const swallow = (click: Event) => click.stopPropagation()
    window.addEventListener('click', swallow, { capture: true, once: true })
    window.setTimeout(() => window.removeEventListener('click', swallow, true))
  }
  const end = () => {
    if (!started) return stop()
    const target = away() ? undefined : mark
    const over = away()
    stop()
    swallowClick()
    if (over) return void command({ type: 'dragOut' })
    if (target?.kind === 'photo') void command({ type: 'photoAlbum', action: 'place', photo: id, target: target.id, after: target.after })
    else if (target) void command({ type: 'photoAlbum', action: target.kind === 'roll' ? 'roll' : 'add', photo: id, id: target.id })
    else if (watch) void command({ type: 'dragOut', place: 'back' })
  }
  const cancel = () => {
    const over = away()
    stop()
    if (started) void command(over ? { type: 'dragOut' } : { type: 'dragOut', place: 'back' })
  }
  const key = (e: KeyboardEvent) => {
    if (!started || e.key !== 'Escape') return
    e.preventDefault()
    e.stopPropagation()
    stop()
    window.addEventListener('pointerup', swallowClick, { once: true })
    void command({ type: 'dragOut', place: 'back' })
  }
  const move = (e: globalThis.PointerEvent) => {
    ;({ clientX: x, clientY: y } = e)
    if (!(e.buttons & 1)) return end()
    if (!started) {
      if (Math.hypot(x - clientX, y - clientY) < 6) return
      begin()
      window.addEventListener('blur', leave)
    }
    if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return leave()
    if (outside && !get().state.draggingOut) {
      outside = false
      void command({ type: 'dragOut', place: 'back' })
    }
  }
  const unsubscribe = subscribe(() => { if (started && get().state.draggingOut) draw() })
  window.addEventListener('pointermove', move)
  window.addEventListener('pointerup', end)
  window.addEventListener('pointercancel', cancel)
  window.addEventListener('keydown', key, true)
}
