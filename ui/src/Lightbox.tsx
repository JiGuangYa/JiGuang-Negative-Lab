import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import {
  ChevronLeft20Regular,
  ChevronRight20Regular,
  DarkTheme20Filled,
  DarkTheme20Regular,
  Dismiss20Regular,
  Heart20Filled,
  Heart20Regular,
  Info20Filled,
  Info20Regular,
  MoreHorizontal20Regular,
  Pause20Filled,
  Play20Filled,
  Star20Filled,
} from '@fluentui/react-icons'
import { client, command, current, fail, get, useUI } from './store'
import { can, execute, keyTitle, lightboxSettings, mark } from './commands'
import { Action } from './Action'
import { t } from './i18n'
import { B, below, Check, clamp, Colors, Dot, Menu, Pick, Rating, type Position } from './design/Controls'
import { upload } from './bridge/client'
import { lightboxIntervals, loupeScales, quality } from './bridge/generated/spec'
import type { FilmAsset, LightboxMark } from './bridge/generated/studio'
import { useSize } from './Library'
import { paintClipping } from './Clipping'
import s from './Lightbox.module.css'

type Box = { x: number; y: number; width: number; height: number }
const originalOf = (token: string) => token.endsWith(':original')
const assetOf = (token: string) => token.split(':')[0]

/** The native window fills the screen as long as the lightbox is open. */
function useFullscreen() {
  useEffect(() => {
    const filled = () => document.documentElement.dataset.fullscreen === 'true'
    if (filled()) return
    const toggle = () => client.invoke('host.window', { action: 'toggleFullscreen' }).catch(fail)
    void toggle()
    return () => {
      // The caption buttons and Windows itself can leave it, too.
      if (filled()) void toggle()
    }
  }, [])
}
/** A slideshow is watched without touching anything. */
function useAwake(needed: boolean) {
  useEffect(() => {
    if (!needed || !navigator.wakeLock) return
    let lock: WakeLockSentinel | undefined,
      done = false
    const request = () => {
      if (document.visibilityState === 'visible')
        navigator.wakeLock.request('screen').then((x) => (done ? void x.release() : (lock = x)), () => {})
    }
    request()
    document.addEventListener('visibilitychange', request)
    return () => {
      done = true
      document.removeEventListener('visibilitychange', request)
      void lock?.release()
    }
  }, [needed])
}

export function Lightbox() {
  const survey = useUI((s) => s.state.lightbox?.survey)
  return survey ? <Survey ids={survey} /> : <SinglePhoto />
}

function Survey({ ids }: { ids: string[] }) {
  const root = useRef<HTMLDivElement>(null)
  const backdrop = useUI((s) => s.state.lightboxSettings.backdrop)
  useFullscreen()
  useLayoutEffect(() => { root.current?.focus() }, [])
  return (
    <div ref={root} tabIndex={-1} className={'dark ' + s.root + ' ' + s.survey} data-feature="lightbox.survey"
      data-backdrop={backdrop} role="region" aria-label={t('lightbox.survey')}>
      <div className="row">
        <strong className="grow">{t('lightbox.survey')}</strong>
        <B label={t('lightbox.close')} icon={<Dismiss20Regular />} onClick={() => execute('lightbox.close')} />
      </div>
      <div className={s.grid} style={{ gridTemplateColumns: 'repeat(' + (ids.length <= 4 ? 2 : 3) + ', minmax(0, 1fr))' }}>
        {ids.map((id, i) => <SurveyPhoto key={id} id={id} slot={i} />)}
      </div>
    </div>
  )
}

function SurveyPhoto({ id, slot }: { id: string; slot: number }) {
  const a = useUI((s) => s.assets.get(id))
  const selected = useUI((s) => s.state.selectedAssetID === id)
  const offline = useUI((s) => s.state.missingOriginals.includes(id))
  const [stage, size] = useSize<HTMLDivElement>()
  if (!a) return null
  return (
    <div className={s.cell} data-active={selected}>
      <div ref={stage} className={s.picture}>
        <button className="ghost" aria-label={a.filename} aria-pressed={selected}
          onClick={() => command({ type: 'lightbox', action: 'focus', id })}>
          {offline ? t('preview.offline') : (
            <Page token={id} active visible fade={false} frame={{ x: 0, y: 0, ...size }} slot={slot}
              ready={() => {}} aspect={() => {}} />
          )}
        </button>
      </div>
      <div className="row">
        <span className="cut grow">{a.filename}</span>
        {a.isFavorite && <Heart20Filled />}
        {!!a.rating && <Stars n={a.rating} />}
        {!!a.colorLabel && <Dot n={a.colorLabel} />}
        <B label={t('survey.remove')} icon={<Dismiss20Regular />}
          onClick={() => command({ type: 'lightbox', action: 'remove', id })} />
      </div>
    </div>
  )
}

function SinglePhoto() {
  const a = useUI(current),
    box = useUI((s) => s.state.lightbox)!,
    settings = useUI((s) => s.state.lightboxSettings),
    offline = useUI((s) => s.state.missingOriginals.includes(s.state.selectedAssetID!)),
    autoAdvance = useUI((s) => s.state.preferences.autoAdvance)
  const [stage, size] = useSize<HTMLDivElement>(),
    root = useRef<HTMLDivElement>(null),
    pointer = useRef<{ x: number; y: number } | undefined>(undefined)
  const [idle, rest] = useState(false),
    [held, hold] = useState(false),
    [menu, open] = useState<{ name: 'label' | 'options'; point: Position }>(),
    [aspects, setAspect] = useState<Record<string, number>>({})
  useFullscreen()
  useAwake(box.isPlaying)

  // The previous photo stays until the next one has pixels, and beneath it
  // while a slideshow fades over.
  const token = (a?.id ?? '') + (box.showsOriginal ? ':original' : '')
  const [shown, show] = useState(token),
    [leaving, leave] = useState<string>()
  const ready = (next: string) => {
    if (next !== token) return
    if (shown !== next) {
      leave(box.isPlaying ? shown : undefined)
      show(next)
    }
  }
  useEffect(() => {
    if (!leaving) return
    const timer = setTimeout(() => leave(undefined), 700)
    return () => clearTimeout(timer)
  }, [leaving])
  const pages = [...new Set([leaving, shown, token])].filter((x): x is string => !!x && get().assets.has(assetOf(x)))

  const frame = (key: string): Box => {
    const margin = Math.max(20, Math.min(size.width, size.height) * 0.03),
      width = Math.max(1, size.width - margin * 2),
      height = Math.max(1, size.height - margin * 2 - (settings.showsDetails ? 28 : 0)),
      aspect = aspects[key] ?? aspects[shown] ?? 1.5
    const fit = aspect > width / height ? { width, height: width / aspect } : { width: height * aspect, height }
    return { x: margin + (width - fit.width) / 2, y: margin + (height - fit.height) / 2, ...fit }
  }

  // Controls appear with the pointer and leave the photo alone afterwards.
  const timer = useRef(0)
  const wake = () => {
    rest(false)
    clearTimeout(timer.current)
    timer.current = window.setTimeout(() => {
      if (!root.current?.querySelector('[data-hud]:is(:hover, :focus-within)')) rest(true)
    }, 2500)
  }
  useLayoutEffect(() => {
    const old = document.activeElement as HTMLElement | null
    root.current!.focus({ preventScroll: true })
    wake()
    return () => {
      clearTimeout(timer.current)
      old?.focus?.({ preventScroll: true })
    }
  }, [])

  // Space held down is the loupe at the pointer. A focused button keeps it.
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (e.key !== ' ' || e.ctrlKey || e.altKey || e.metaKey || get().sheet || get().prompt || get().error) return
      if (e.target instanceof Element && e.target.closest('button:focus-visible,select,input,dialog,.acrylic')) return
      e.preventDefault()
      hold(true)
    }
    const up = (e: KeyboardEvent) => {
      if (e.key === ' ') hold(false)
    }
    const release = () => hold(false)
    document.addEventListener('keydown', down)
    document.addEventListener('keyup', up)
    window.addEventListener('blur', release)
    return () => {
      document.removeEventListener('keydown', down)
      document.removeEventListener('keyup', up)
      window.removeEventListener('blur', release)
    }
  }, [])
  const press = useRef(0)
  if (!a) return null
  const toggle = (name: 'label' | 'options', el: HTMLElement) => {
    const point = below(el)
    open(menu?.name === name ? undefined : { name, point: { ...point, y: point.y - 340 } })
  }
  const release = () => {
    clearTimeout(press.current)
    press.current = 0
    hold(false)
  }
  return (
    <div
      ref={root}
      className={'dark ' + s.root}
      data-backdrop={settings.backdrop}
      data-idle={idle && !menu && !held}
      data-held={held}
      data-details={settings.showsDetails}
      role="region"
      aria-label={t('lightbox.open')}
      tabIndex={-1}
      onContextMenu={(e) => e.preventDefault()}
      onPointerMove={(e) => {
        const last = pointer.current
        pointer.current = { x: e.clientX, y: e.clientY }
        if (!last || Math.hypot(last.x - e.clientX, last.y - e.clientY) >= 1) wake()
      }}
      onFocus={(e) => e.target !== root.current && wake()}
    >
      <div
        ref={stage}
        className={s.stage}
        data-feature="lightbox.photo"
        aria-label={a.filename + '. ' + t('lightbox.hint')}
        role="img"
        onPointerDown={(e) => {
          if (e.button !== 0) return
          e.currentTarget.setPointerCapture(e.pointerId)
          pointer.current = { x: e.clientX, y: e.clientY }
          // A click only wakes the controls.
          press.current = window.setTimeout(() => hold(true), 120)
        }}
        onPointerUp={release}
        onPointerCancel={release}
        onLostPointerCapture={release}
      >
        {offline ? (
          <p role="alert">{t('preview.offline')}</p>
        ) : (
          pages.map((key) => (
            <Page
              key={key}
              token={key}
              active={key === token}
              visible={key === shown || key === leaving}
              fade={box.isPlaying && key === shown && !!leaving}
              frame={frame(key)}
              ready={() => ready(key)}
              aspect={(value) => setAspect((v) => (Math.abs((v[key] ?? 0) - value) < 0.002 ? v : { ...v, [key]: value }))}
            />
          ))
        )}
        {held && !offline && shown === token && (
          <Loupe
            key={token}
            a={a}
            token={token}
            frame={frame(token)}
            scale={settings.loupeScale}
            diameter={clamp(size.height * 0.46, 240, 440)}
            pointer={pointer}
            stage={stage}
          />
        )}
      </div>
      {box.showsOriginal && <span className={'floating ' + s.original}>{t('compare.original')}</span>}
      <div className={s.chrome}>
        <Marked mark={box.mark} />
        <div className={s.hud} data-hud="">
          <div className="floating">
            <Action data-feature="lightbox.previous" title={t('lightbox.previous') + '  ' + keyTitle('ArrowLeft') + ' / A'} icon={<ChevronLeft20Regular />} />
            <Action
              data-feature="lightbox.play"
              label={t(box.isPlaying ? 'lightbox.pause' : 'lightbox.play')}
              icon={box.isPlaying ? <Pause20Filled /> : <Play20Filled />}
              active={box.isPlaying}
            />
            <Action data-feature="lightbox.next" title={t('lightbox.next') + '  ' + keyTitle('ArrowRight') + ' / D'} icon={<ChevronRight20Regular />} />
          </div>
          <fieldset className="floating" data-feature="lightbox.mark" aria-label={t('lightbox.mark')} disabled={!can('contact.favorite')}>
            <Rating value={a.rating} change={(rating) => mark({ rating })} />
            <B label={t('contact.label')} className="ghost" onClick={(e) => toggle('label', e.currentTarget)}>
              <Dot n={a.colorLabel} />
            </B>
            <B
              label={t('contact.favorite')}
              title={t('contact.favorite') + '  W'}
              onClick={() => execute('contact.favorite')}
              className={'icon ghost ' + (a.isFavorite ? 'danger' : '')}
              icon={a.isFavorite ? <Heart20Filled /> : <Heart20Regular />}
            />
          </fieldset>
          <div className="floating">
            <Action data-feature="lightbox.backdrop" label={t('lightbox.backdrop') + ' · ' + t('lightbox.' + settings.backdrop)} icon={<i className={s.swatch} />} />
            <Action
              data-feature="lightbox.details"
              icon={settings.showsDetails ? <Info20Filled /> : <Info20Regular />}
              active={settings.showsDetails}
            />
            <Action
              data-feature="preview.compare"
              icon={box.showsOriginal ? <DarkTheme20Filled /> : <DarkTheme20Regular />}
              active={box.showsOriginal}
            />
            <B
              data-feature="lightbox.options"
              icon={<MoreHorizontal20Regular />}
              aria-expanded={menu?.name === 'options'}
              onClick={(e) => toggle('options', e.currentTarget)}
            />
          </div>
          <div className="floating">
            <Action data-feature="lightbox.close" title={t('lightbox.close') + '  ' + keyTitle('Escape')} icon={<Dismiss20Regular />} />
          </div>
        </div>
        {settings.showsDetails && <Details a={a} />}
      </div>
      {menu && (
        <Menu point={{ ...menu.point, y: innerHeight }} close={() => open(undefined)}>
          {menu.name === 'label' ? (
            <Colors value={a.colorLabel} change={(colorLabel) => mark({ colorLabel })} />
          ) : (
            <div className={s.options}>
              <label>
                {t('lightbox.interval')}
                <Pick
                  compact
                  data-feature="lightbox.interval"
                  value={String(settings.interval)}
                  options={lightboxIntervals.map(String)}
                  format={(v) => t('lightbox.seconds', v)}
                  change={(v) => lightboxSettings({ interval: +v })}
                />
              </label>
              <Check data-feature="lightbox.loop" value={settings.loops} change={(loops) => lightboxSettings({ loops })} />
              <Check
                data-feature="lightbox.advance"
                value={autoAdvance}
                change={(value) => command({ type: 'preferences', values: { autoAdvance: value } })}
              />
              <label>
                {t('lightbox.zoom')}
                <Pick
                  compact
                  data-feature="lightbox.zoom"
                  value={String(settings.loupeScale)}
                  options={loupeScales.map(String)}
                  format={(v) => +v * 100 + '%'}
                  change={(v) => lightboxSettings({ loupeScale: +v })}
                />
              </label>
            </div>
          )}
        </Menu>
      )}
    </div>
  )
}

const Stars = ({ n }: { n: number }) => (
  <span className={s.stars} aria-label={t('stars', n)}>
    {Array.from({ length: n }, (_, i) => <Star20Filled key={i} />)}
  </span>
)
/** What the last key did. The next photo may be on screen by now. */
function Marked({ mark }: { mark?: LightboxMark }) {
  const [visible, show] = useState<LightboxMark>(),
    first = useRef(mark?.number)
  useEffect(() => {
    if (!mark || mark.number === first.current) return
    first.current = undefined
    show(mark)
    const timer = setTimeout(() => show(undefined), 1200)
    return () => clearTimeout(timer)
  }, [mark?.number])
  if (!visible) return null
  return (
    <div className={'floating ' + s.marked} data-feature="lightbox.marked" role="status" aria-label={t('lightbox.marked')}>
      <span className="cut">{visible.filename}</span>
      {visible.rating ? <Stars n={visible.rating} /> : <span>{t('lightbox.cleared')}</span>}
      {visible.colorLabel > 0 && <Dot n={visible.colorLabel} />}
      {visible.isFavorite && <Heart20Filled className="danger" />}
    </div>
  )
}
function Details({ a }: { a: FilmAsset }) {
  const { position, count, details } = useUI((s) => s.state.lightbox)!
  return (
    <div className={s.details}>
      <strong>{a.filename}</strong>
      <span aria-label={t('lightbox.position', position, count)}>{position} / {count}</span>
      {a.rating > 0 && <Stars n={a.rating} />}
      {a.colorLabel > 0 && <Dot n={a.colorLabel} />}
      {a.isFavorite && <Heart20Filled className="danger" />}
      <span className="cut">{details.join('  ·  ')}</span>
    </div>
  )
}

const canvases = new Map<string, HTMLCanvasElement>()
function Page({
  token, active, visible, fade, frame, ready, aspect, slot,
}: {
  token: string
  slot?: number
  active: boolean
  visible: boolean
  fade: boolean
  frame: Box
  ready: () => void
  aspect: (value: number) => void
}) {
  const id = assetOf(token),
    canvas = useRef<HTMLCanvasElement>(null),
    warning = useRef<HTMLCanvasElement>(null)
  const revision = useUI((s) => s.state.renderRevisions[id]),
    q = useUI((s) => s.state.preferences.previewQuality),
    clipping = useUI((s) => !!s.state.preferences.showClipping)
  const [state, set] = useState<'loading' | 'late' | 'sharp' | 'failed'>('loading')
  const warn = useRef(clipping)
  const paint = () => {
    if (warn.current && canvas.current?.width) paintClipping(canvas.current, warning.current!)
  }
  const done = useRef(ready)
  done.current = ready
  useEffect(() => {
    canvases.set(token, canvas.current!)
    return () => {
      canvases.delete(token)
    }
  }, [token])
  useEffect(() => {
    if (!active) return
    const input = { assetID: id, renderRevision: revision, original: false, reference: originalOf(token) ? 'original' : 'current' }
    let sharp = false
    const draw = (header: Parameters<typeof upload>[1], buffer: ArrayBuffer) => {
      upload(canvas.current!, header, buffer)
      aspect(header.width / header.height)
      paint()
      done.current()
    }
    const cancel = client.preview(
      { ...input, purpose: slot == null ? 'lightbox' : 'survey' + slot, maxDimension: slot == null ? quality[q] : 1600 },
      (header, buffer) => {
        sharp = true
        draw(header, buffer)
        set('sharp')
      },
      () => {
        set('failed')
        done.current()
      },
    )
    // A photo that was not rendered ahead starts with its own thumbnail
    // rather than with the previous photo.
    let cancelDraft: (() => void) | undefined
    const draft = setTimeout(() => {
      if (sharp || originalOf(token) || canvas.current!.width > 320) return
      cancelDraft = client.preview(
        { ...input, purpose: slot == null ? 'lightboxDraft' : 'surveyDraft' + slot, draft: true, maxDimension: 320 },
        (header, buffer) => sharp || draw(header, buffer),
        () => {},
      )
    }, 120)
    const late = setTimeout(() => sharp || set((v) => (v === 'loading' ? 'late' : v)), 450)
    return () => {
      clearTimeout(draft)
      clearTimeout(late)
      cancel()
      cancelDraft?.()
    }
  }, [active, token, revision, q, slot])
  useEffect(() => {
    warn.current = clipping
    paint()
  }, [clipping])
  return (
    <div
      className={s.page}
      data-fade={fade}
      hidden={!visible}
      aria-busy={active && state !== 'sharp' && state !== 'failed'}
      style={{ left: frame.x, top: frame.y, width: frame.width, height: frame.height, zIndex: active ? 1 : 0 }}
    >
      <canvas ref={canvas} width={1} height={1} data-lightbox={token} />
      <canvas ref={warning} className={s.warning} hidden={!clipping} />
      {state === 'late' && <progress aria-label={t('preview.loading')} />}
      {state === 'failed' && <p role="alert">{t('unavailable')}</p>}
    </div>
  )
}

/** The part of the photo under the pointer, pixel for pixel or enlarged. */
function Loupe({
  a, token, frame, scale, diameter, pointer, stage,
}: {
  a: FilmAsset
  token: string
  frame: Box
  scale: number
  diameter: number
  pointer: React.RefObject<{ x: number; y: number } | undefined>
  stage: React.RefObject<HTMLDivElement | null>
}) {
  const lens = useRef<HTMLDivElement>(null),
    canvas = useRef<HTMLCanvasElement>(null)
  const m = useUI((s) => s.state.metadata[a.id]),
    width = useUI((s) => s.state.picture?.width ?? m.orientedPixelWidth ?? m.pixelWidth),
    height = useUI((s) => s.state.picture?.height ?? m.orientedPixelHeight ?? m.pixelHeight),
    revision = useUI((s) => s.state.renderRevisions[a.id])
  const ratio = devicePixelRatio,
    fitted = (frame.width * ratio) / width,
    // Mirrors LightboxSettings.magnification.
    factor = Math.max(scale, Math.ceil(fitted * 1.2))
  useLayoutEffect(() => {
    const el = canvas.current!,
      pixels = Math.round(diameter * ratio)
    el.width = el.height = pixels
    const base = canvases.get(token)
    const context = el.getContext('2d', { colorSpace: base?.getContext('2d')?.getContextAttributes?.().colorSpace ?? 'srgb' })!
    const tile = document.createElement('canvas')
    let area: Box | undefined, // The tile in the photo, measured from the top left.
      loading = false,
      retry = 0,
      cancel: (() => void) | undefined
    const full = { width: width * factor, height: height * factor }
    const draw = () => {
      const bounds = stage.current!.getBoundingClientRect(),
        at = pointer.current ?? { x: bounds.x + frame.x + frame.width / 2, y: bounds.y + frame.y + frame.height / 2 }
      const x = clamp((at.x - bounds.x - frame.x) / frame.width),
        y = clamp((at.y - bounds.y - frame.y) / frame.height)
      Object.assign(lens.current!.style, {
        left: frame.x + x * frame.width - diameter / 2 + 'px', top: frame.y + y * frame.height - diameter / 2 + 'px',
      })
      context.clearRect(0, 0, pixels, pixels)
      const layer = (source: HTMLCanvasElement, rect: Box) => {
        // Whole pixels, or the sharpest part would be resampled.
        context.imageSmoothingEnabled = source.width < rect.width * full.width * 0.99 ? factor === 1 || source !== tile : true
        context.drawImage(
          source,
          Math.round(pixels / 2 + (rect.x - x) * full.width), Math.round(pixels / 2 + (rect.y - y) * full.height),
          Math.round(rect.width * full.width), Math.round(rect.height * full.height),
        )
      }
      if (base?.width) layer(base, { x: 0, y: 0, width: 1, height: 1 })
      if (area) layer(tile, area)
      // A tile around the pointer that is large enough to move about in.
      const w = pixels / full.width,
        h = pixels / full.height
      const covers =
        area && area.x <= Math.max(0, x - w / 2) && area.y <= Math.max(0, y - h / 2) &&
        area.x + area.width >= Math.min(1, x + w / 2) && area.y + area.height >= Math.min(1, y + h / 2)
      if (loading || covers || (base && Math.max(base.width, base.height) >= Math.max(width, height))) return
      loading = true
      const left = clamp(x - w * 1.5),
        top = clamp(y - h * 1.5),
        next = { x: left, y: top, width: clamp(x + w * 1.5) - left, height: clamp(y + h * 1.5) - top }
      cancel = client.preview(
        {
          assetID: a.id, renderRevision: revision, original: false, reference: originalOf(token) ? 'original' : 'current',
          purpose: 'lightboxLoupe', maxDimension: Math.max(width, height),
          region: { ...next, y: 1 - next.y - next.height },
        },
        (header, buffer) => {
          loading = false
          upload(tile, header, buffer)
          area = next
          draw()
        },
        () => {
          retry = window.setTimeout(() => {
            loading = false
          }, 400)
        },
      )
    }
    draw()
    document.addEventListener('pointermove', draw)
    return () => {
      document.removeEventListener('pointermove', draw)
      clearTimeout(retry)
      cancel?.()
    }
  }, [token, revision, frame.x, frame.y, frame.width, frame.height, factor, diameter, width, height, ratio])
  return (
    <div ref={lens} className={s.loupe} data-feature="lightbox.loupe" style={{ width: diameter, height: diameter }}>
      <canvas ref={canvas} aria-label={t('lightbox.loupe')} />
      <span className="floating">{factor * 100}%</span>
    </div>
  )
}
