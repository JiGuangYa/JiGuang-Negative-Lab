import { tintGlass } from './design/luminance'
import { useLayoutEffect, useEffect, useMemo, useRef, useState, type PointerEvent } from 'react'
import {
  ChevronLeft20Regular,
  ChevronRight20Regular,
  ArrowRotateCounterclockwise20Regular,
  ArrowRotateClockwise20Regular,
  FlipHorizontal20Regular,
  Crop20Regular,
  Eraser20Regular,
  Ruler20Regular,
  ZoomIn20Regular,
  ZoomOut20Regular,
  Heart20Regular,
  ImageAdd20Regular,
  Crop20Filled,
  Eraser20Filled,
  Ruler20Filled,
  Heart20Filled,
  ImageMultiple20Regular,
  FolderProhibited20Regular,
  SplitVertical20Regular,
  Target20Filled,
  Target20Regular,
  LayoutColumnTwo20Regular,
  FullScreenMaximize20Regular,
} from '@fluentui/react-icons'
import { get, ui, useUI, client, current, command, revise, fail, notice, subscribeDraft } from './store'
import { mark, execute, can } from './commands'
import { Action } from './Action'
import { t } from './i18n'
import { B, clamp, Rating, Menu, Dot, Colors, below, type Position } from './design/Controls'
import { upload } from './bridge/client'
import type { CropGrip, FilmAsset, NormalizedPoint as Point, NormalizedRect as Rect } from './bridge/generated/studio'
import { quality, frame, full, spotLimit, strokeLimit } from './bridge/generated/spec'
import { at, edgesOf, Handles, resized, within, inset, type Handle } from './Geometry'
import { spot } from './bridge/helpers'
import { useSize } from './Library'
import { analyzeHistogram, Ratio, samplePreview } from './Inspector'
import { FilmMark } from './design/FilmMark'
import { paintClipping } from './Clipping'
import { DensitometerLayer, measure, useZoneTint } from './Densitometer'
import { Compare } from './Compare'
import { comparing } from './comparison'
import s from './Preview.module.css'
export function Preview({ dropping }: { dropping: boolean }) {
  const a = useUI(current),
    offline = useUI((s) => s.state.missingOriginals.includes(s.state.selectedAssetID!)),
    protection = useUI((s) => s.state.protection),
    importing = useUI((s) => !!s.imports),
    empty = useUI((s) => !s.state.rolls.length),
    sides = useUI(comparing)
  return (
    <main className={s.stage} data-empty={empty} aria-label={t('preview')}>
      {a && !offline ? (
        sides ? <Compare a={a}><Notice /></Compare> : <Photo key={a.id} a={a} />
      ) : (
        <div className={s.empty} data-feature={empty ? 'contact.empty' : undefined}>
          {offline ? (
            <>
              <FolderProhibited20Regular />
              <h2 data-feature="preview.offline">{t('preview.offline')}</h2>
              <Action data-feature="library.relink" primary />
            </>
          ) : empty ? (
            <>
              <FilmMark />
              {protection ? (
                <>
                  <h1 data-feature="protection.readonly">{t(protection)}</h1>
                  {dropping && <p role="status">{t('shell.drop')}</p>}
                  {can('protection.recover') && <Action data-feature="protection.recover" primary />}
                </>
              ) : (
                <>
                  <h1 data-feature="preview.welcome">
                    {dropping ? <span role="status">{t('shell.drop')}</span> : t('preview.welcome')}
                  </h1>
                  <p>{t('welcome')}</p>
                  <Action primary data-feature="shell.import" icon={<ImageAdd20Regular />} disabled={importing || !can('shell.import')}>
                    {t('shell.import')}
                  </Action>
                </>
              )}
            </>
          ) : (
            <>
              <ImageMultiple20Regular />
              <h2 data-feature="preview.select">{t('preview.select')}</h2>
            </>
          )}
        </div>
      )}
      {importing && (
        <div className={'floating ' + s.importing} role="status">
          {t('importing')}
          <progress aria-label={t('importing')} />
        </div>
      )}
      {!a || offline ? <Notice /> : null}
      <Batch />
    </main>
  )
}
function Notice() {
  const message = useUI((s) =>
    s.sheet || s.prompt || s.error || s.imports || s.state.batch || (s.state.protection && s.toast === t('studio.readonly')) ? undefined : s.toast,
  )
  const action = useUI((s) => s.toastAction)
  if (!message) return null
  return (
    <div role="status" className={'acrylic ' + s.notice}>
      {message}
      {action && (
        <button
          type="button"
          className="ghost"
          data-feature="export.notice"
          onClick={() => {
            ui({ toast: undefined, toastAction: undefined, ...(action === 'queue' ? { sheet: 'queue' as const } : {}) })
            if (action === 'reveal') void command({ type: 'queue', action: 'follow' })
          }}
        >
          {t('export.notice.' + action)}
        </button>
      )}
    </div>
  )
}
function Batch() {
  const batch = useUI((s) => s.state.batch)
  return (
    batch && (
      <div className={'floating stack ' + s.batch} data-feature="batch.progress">
        <div className="row">
          <span className="cut grow">{batch.currentFilename}</span>
          {batch.completed} / {batch.total}
          <span className={batch.failed ? 'warn' : 'dim'} data-feature="batch.failed">
            {t('batch.failed')} {batch.failed}
          </span>
          <Action data-feature="edit.cancel" />
        </div>
        <progress aria-label={t('batch.progress')} value={batch.completed} max={batch.total} />
      </div>
    )
  )
}
/** `actual` keeps one photo pixel per screen pixel, whatever the window does. */
type View = { z: number; x: number; y: number; actual?: boolean }
const fit: View = { z: 1, x: 0, y: 0 }
// Browsing keeps the zoom and the place, so sharpness can be compared from
// frame to frame.
let kept = fit
// Edges and corners must not lie under the floating bars, where no hand
// reaches them; other tools let the bars float over the photo.
const hasEdges = (mode: string) => ['aperture', 'crop', 'colorChecker'].includes(mode)
// Dust is hunted and grey is picked zoomed in.
const keepsZoom = (mode: string) => ['none', 'healSpots', 'neutralWhiteBalance'].includes(mode)
const initialCorners = [
  { x: 0.19, y: 0.71 },
  { x: 0.79, y: 0.71 },
  { x: 0.79, y: 0.27 },
  { x: 0.19, y: 0.27 },
]
// SVG handles use source coordinates (y up). FrameCrop is normalized
// against the corrected, oriented picture with a top-left origin.
const flipY = (rect: Rect) => ({ ...rect, y: 1 - rect.y - rect.height })
function Photo({ a }: { a: FilmAsset }) {
  const [ref, size] = useSize<HTMLDivElement>(),
    [head, headSize] = useSize<HTMLDivElement>(),
    [bar, barSize] = useSize<HTMLDivElement>(),
    canvas = useRef<HTMLCanvasElement>(null),
    detail = useRef<HTMLCanvasElement>(null),
    warning = useRef<HTMLCanvasElement>(null),
    detailWarning = useRef<HTMLCanvasElement>(null),
    sample = useRef<ImageData>(undefined)
  const mode = useUI((s) => s.tool),
    overlay = useUI((s) => s.overlay),
    d = a.adjustments,
    compare = useUI((s) => s.compare)
  const original =
    compare || mode === 'densityFilmBase' || mode === 'densityMaximum' || mode === 'colorChecker'
  const q = useUI((s) => s.state.preferences.previewQuality),
    m = useUI((s) => s.state.metadata[a.id]),
    renderRevision = useUI((s) => s.state.renderRevisions[a.id])
  const degraded = useUI((s) => s.state.degraded[a.id])
  const clipping = useUI((s) => !!s.state.preferences.showClipping)
  const warn = useRef(clipping)
  // Painted together with the pixels it describes, so a draft frame during a
  // drag never shows the warning of the previous one.
  function paintWarning(source: HTMLCanvasElement, target: HTMLCanvasElement) {
    if (warn.current && source.width) paintClipping(source, target)
  }
  const [loading, load] = useState(true),
    [failed, setFailed] = useState(false),
    [attempt, retry] = useState(0),
    [raw, setView] = useState(kept),
    [popup, open] = useState<Position>(),
    [corners, setCorners] = useState(initialCorners)
  const zoom = useUI((s) => s.zoomRequest),
    real = useUI((s) => !!s.state.enabledCommands),
    editing = real && mode !== 'straightenLine' && (mode !== 'none' || overlay) ? mode : undefined,
    cropFrame = editing === 'crop',
    rendered = real && (!editing || cropFrame) && !original,
    cropWidth = useUI((s) => s.state.cropWidth),
    cropHeight = useUI((s) => s.state.cropHeight),
    displayWidth = useUI((s) => s.state.displayWidth),
    displayHeight = useUI((s) => s.state.displayHeight),
    turned = !!((d.rotationQuarterTurns ?? 0) % 2),
    sourceWidth = real ? (turned ? m.orientedPixelHeight : m.orientedPixelWidth) || m.pixelWidth : m.pixelWidth,
    sourceHeight = real ? (turned ? m.orientedPixelWidth : m.orientedPixelHeight) || m.pixelHeight : m.pixelHeight,
    width = (cropFrame ? cropWidth : rendered && displayWidth) || sourceWidth,
    height = (cropFrame ? cropHeight : rendered && displayHeight) || sourceHeight,
    turn = compare || rendered ? 0 : (d.rotationQuarterTurns ?? 0),
    odd = !!(turn % 2)
  const ap = cropFrame ? full : a.filmAnalysis?.manualAperture ?? a.filmAnalysis?.aperture ?? frame
  const crop = within(ap, d.crop?.rect ?? full)
  const viewport =
    rendered || original || !a.isConverted || mode === 'aperture'
      ? full
      : mode === 'crop'
        ? ap
        : overlay
          ? full
          : d.preserveSprockets
            ? full
            : crop
  const w = width * viewport.width,
    h = height * viewport.height
  const margin = hasEdges(mode) ? Math.max(56, barSize.height + 28, headSize.height + 26) : 56
  const scale = Math.max(
    0.001,
    Math.min((size.width - 32) / (odd ? h : w), (size.height - 2 * margin) / (odd ? w : h)),
  )
  const actual = 1 / (scale * devicePixelRatio),
    max = Math.max(6, actual)
  const px = width * scale,
    py = height * scale
  const pan = useRef<{ x: number; y: number } | undefined>(undefined)
  const shownWidth = (odd ? h : w) * scale,
    shownHeight = (odd ? w : h) * scale
  // The photo always covers the place it has unzoomed, so it cannot be lost.
  const bounded = (v: View): View => {
    if (!size.width) return v
    const z = v.actual ? Math.max(1, actual) : clamp(v.z, 1, max),
      x = (shownWidth * (z - 1)) / 2,
      y = (shownHeight * (z - 1)) / 2
    return { z, x: clamp(v.x, -x, x), y: clamp(v.y, -y, y), actual: v.actual }
  }
  const view = useMemo(() => bounded(raw), [raw, size, actual, max, shownWidth, shownHeight])
  // Wheel events can outrun rendering; each one builds on the last.
  const live = useRef(view)
  live.current = view
  const go = (next: View) => setView((kept = live.current = bounded(next)))
  // Points are measured from the middle of the stage.
  const zoomTo = (z: number, x = 0, y = 0, toActual = false) => {
    const v = live.current
    z = clamp(z, 1, max)
    go(z <= 1 && !toActual ? fit
      : { z, x: x - ((x - v.x) * z) / v.z, y: y - ((y - v.y) * z) / v.z, actual: toActual || undefined })
  }
  const toggleZoom = (x = 0, y = 0) => {
    if (view.z !== 1) go(fit)
    // A photo already shown pixel for pixel doubles instead.
    else if (actual > 1.05) zoomTo(actual, x, y, true)
    else zoomTo(2, x, y)
  }
  const fromMiddle = (e: { clientX: number; clientY: number }) => {
    const b = ref.current!.getBoundingClientRect()
    return [e.clientX - b.x - b.width / 2, e.clientY - b.y - b.height / 2] as const
  }
  const wheel = useRef<(e: WheelEvent) => void>(undefined)
  wheel.current = (e) => {
    e.preventDefault()
    const v = live.current
    if (!e.ctrlKey && v.z > 1 && (e.deltaX !== 0 || Math.abs(e.deltaY) < 25))
      go({ ...v, x: v.x - e.deltaX, y: v.y - e.deltaY })
    else zoomTo(v.z * Math.exp(-e.deltaY * 0.0025), ...fromMiddle(e))
  }
  useEffect(() => {
    const el = ref.current!
    const listen = (e: WheelEvent) => wheel.current!(e)
    el.addEventListener('wheel', listen, { passive: false })
    return () => el.removeEventListener('wheel', listen)
  }, [])
  useEffect(() => {
    if (!zoom) return
    if (zoom.type === 'actual') zoomTo(actual, 0, 0, true)
    else if (zoom.type === 'fit') go(fit)
    else toggleZoom()
    ui({ zoomRequest: undefined })
  }, [zoom])
  const opened = useRef({ mode, turn })
  useLayoutEffect(() => {
    const before = opened.current
    opened.current = { mode, turn }
    if ((before.mode !== mode && !keepsZoom(mode)) || before.turn !== turn) go(fit)
  }, [mode, turn])
  const hand = useUI((s) => s.hand)
  // Crop drags go to Studio as they are made on screen; it owns the geometry.
  const cropping = useRef<{ move: (e: { clientX: number; clientY: number; shiftKey: boolean; altKey: boolean }) => void; end: () => void } | undefined>(undefined)
  const [turning, turnPhoto] = useState(false)
  function startCrop(grip: CropGrip, e: PointerEvent) {
    e.stopPropagation()
    e.preventDefault()
    const b = ref.current!.querySelector('svg')!.getBoundingClientRect(),
      left = b.x + ap.x * b.width,
      top = b.y + (1 - ap.y - ap.height) * b.height
    const point = (p: { clientX: number; clientY: number }) => ({ x: p.clientX - left, y: p.clientY - top })
    const group = crypto.randomUUID(),
      start = point(e)
    let last = { clientX: e.clientX, clientY: e.clientY, shiftKey: e.shiftKey, altKey: e.altKey },
      frame = 0
    const send = () => {
      frame = 0
      void command({
        type: 'cropDrag', id: a.id, group, grip, start, point: point(last),
        width: ap.width * b.width, height: ap.height * b.height, keepsShape: last.shiftKey, fromCenter: last.altKey,
      })
    }
    const move = (p: typeof last) => {
      last = { clientX: p.clientX, clientY: p.clientY, shiftKey: p.shiftKey, altKey: p.altKey }
      frame ||= requestAnimationFrame(send)
    }
    // The shape follows Shift and Alt without waiting for the next movement.
    const key = (k: KeyboardEvent) => {
      if (k.key !== 'Shift' && k.key !== 'Alt') return
      k.preventDefault()
      move({ ...last, shiftKey: k.shiftKey, altKey: k.altKey })
    }
    document.addEventListener('keydown', key)
    document.addEventListener('keyup', key)
    cropping.current = {
      move,
      end() {
        document.removeEventListener('keydown', key)
        document.removeEventListener('keyup', key)
        cropping.current = undefined
        turnPhoto(false)
        if (!frame) return
        cancelAnimationFrame(frame)
        send()
      },
    }
    turnPhoto(grip === 'straighten')
    ref.current!.setPointerCapture(e.pointerId)
  }
  useEffect(() => () => cropping.current?.end(), [])
  // The size of the brush where it will paint.
  const brush = useUI((s) => s.brush),
    ring = useRef<HTMLDivElement>(null)
  const lastDrag = useRef(0)
  const [settled, settle] = useState(0)
  useLayoutEffect(() => {
    if (!real || original) return
    let cancel: (() => void) | undefined
    let timer = 0
    // The quiet period covers continuous gestures. A released pointer is
    // already settled, so start the full render on the next paint.
    const finish = () => {
      if (!timer) return
      clearTimeout(timer)
      timer = 0
      settle(lastDrag.current)
    }
    document.addEventListener('pointerup', finish)
    document.addEventListener('pointercancel', finish)
    const unsubscribe = subscribeDraft(() => {
      lastDrag.current = performance.now()
      detail.current!.hidden = detailWarning.current!.hidden = true
      cancel = client.preview(
        { assetID: a.id, renderRevision: get().state.renderRevisions[a.id], original, purpose: 'preview', editing, draft: true, maxDimension: 320 },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          paintWarning(canvas.current!, warning.current!)
          paintTint()
        },
      )
      clearTimeout(timer)
      timer = window.setTimeout(finish, 55)
    })
    return () => {
      clearTimeout(timer)
      document.removeEventListener('pointerup', finish)
      document.removeEventListener('pointercancel', finish)
      unsubscribe()
      cancel?.()
      lastDrag.current = 0
    }
  }, [a.id, real, original, editing])
  useEffect(() => {
    let cancel: (() => void) | undefined
    const handle = requestAnimationFrame(() => {
      if (lastDrag.current && lastDrag.current !== settled) return
      cancel = client.preview(
        { assetID: a.id, renderRevision, original, purpose: 'preview', editing, maxDimension: quality[q] },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          paintWarning(canvas.current!, warning.current!)
          paintTint()
          // The real backend sends its own histogram; the canvas sample then only tints the glass.
          sample.current = rendered && !cropFrame ? samplePreview(canvas.current!) : analyzeHistogram(canvas.current!)
          if (!ref.current!.dataset.moving) tintGlass(ref.current!, sample.current, viewport)
          setFailed(false)
          load(false)
        },
        (e) => {
          setFailed(true)
          load(false)
          fail(e)
        },
      )
    })
    return () => {
      cancelAnimationFrame(handle)
      cancel?.()
    }
  }, [a.id, renderRevision, original, q, editing, rendered, settled, attempt])
  useLayoutEffect(() => {
    const el = detail.current!,
      warned = detailWarning.current!
    el.hidden = warned.hidden = true
    if (loading || failed || view.z <= 1 || Math.max(px, py) * view.z * devicePixelRatio <= quality[q]) return
    let cancel: (() => void) | undefined
    const timer = setTimeout(() => {
      // Map the visible window back into source space, including rotation and mirror.
      const b = ref.current!.getBoundingClientRect(),
        svg = ref.current!.querySelector('svg')!
      const points = [b.left, b.right].flatMap((x) => [b.top, b.bottom].map((y) => at(svg, x, y)))
      const xs = points.map((p) => p.x),
        ys = points.map((p) => p.y)
      const x = Math.min(...xs),
        y = Math.min(...ys),
        region = { x, y, width: Math.max(...xs) - x, height: Math.max(...ys) - y }
      if (!region.width || !region.height) return
      cancel = client.preview(
        {
          assetID: a.id,
          renderRevision,
          original,
          region,
          editing,
          purpose: 'detail',
          maxDimension: Math.min(
            Math.max(m.pixelWidth, m.pixelHeight),
            Math.ceil(Math.max(px, py) * view.z * devicePixelRatio),
          ),
        },
        (header, buffer) => {
          upload(el, header, buffer)
          paintWarning(el, warned)
          for (const layer of [el, warned])
            Object.assign(layer.style, {
              left: x * 100 + '%',
              top: (1 - y - region.height) * 100 + '%',
              width: region.width * 100 + '%',
              height: region.height * 100 + '%',
            })
          el.hidden = warned.hidden = false
        },
      )
    }, 180)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [loading, failed, view, a.id, renderRevision, original, px, py, q, editing, settled])
  useLayoutEffect(() => {
    warn.current = clipping
    if (loading) return
    paintWarning(canvas.current!, warning.current!)
    if (!detail.current!.hidden) paintWarning(detail.current!, detailWarning.current!)
  }, [clipping])
  // The densitometer reads the finished picture, not what a tool shows.
  const metered = useUI((s) => s.state.densitometer),
    metering = !!metered && mode === 'none' && !overlay && !original && !loading && !failed
  const { tint, tinted, paintTint } = useZoneTint(canvas, metering)
  const pointer = useRef<{ clientX: number; clientY: number }>(undefined),
    pressed = useRef<{ x: number; y: number }>(undefined)
  const onStage = {
    x: size.width / 2 + view.x - (shownWidth * view.z) / 2,
    y: size.height / 2 + view.y - (shownHeight * view.z) / 2,
    width: shownWidth * view.z,
    height: shownHeight * view.z,
  }
  const spotAt = (e: { clientX: number; clientY: number }) => {
    const b = ref.current!.getBoundingClientRect()
    return { x: (e.clientX - b.x - onStage.x) / onStage.width, y: (e.clientY - b.y - onStage.y) / onStage.height }
  }
  // The reading follows the pointer, and the picture when that changes.
  useEffect(() => {
    if (!metering || !metered.isReady) measure(undefined)
    else if (pointer.current) measure(spotAt(pointer.current))
  }, [metering, metered, view])
  useEffect(() => () => measure(undefined), [])
  // Reblurring every HUD group across a moving canvas is expensive on
  // software compositors. Keep the rim and a stronger tint during motion.
  const previousView = useRef(view)
  useLayoutEffect(() => {
    const el = ref.current!
    if (view !== previousView.current) el.dataset.moving = 'true'
    previousView.current = view
    const idle = setTimeout(() => {
      delete el.dataset.moving
      if (sample.current) tintGlass(el, sample.current, viewport)
    }, 140)
    return () => clearTimeout(idle)
  }, [
    view,
    size,
    loading,
    mode,
    a.adjustments,
    original,
    viewport.x,
    viewport.y,
    viewport.width,
    viewport.height,
  ])
  const active = mode !== 'none'
  const angle = original || rendered ? 0 : (d.straightenDegrees ?? 0),
    v = original || rendered ? 0 : (d.keystoneVertical ?? 0),
    k = original || rendered ? 0 : (d.keystoneHorizontal ?? 0)
  const geometry =
    angle || v || k
      ? 'translate(50%,50%) perspective(' +
        Math.max(px, py) * 2 +
        'px) rotateX(' +
        -v * 24 +
        'deg) rotateY(' +
        k * 24 +
        'deg) rotate(' +
        angle +
        'deg) translate(-50%,-50%)'
      : ''
  return (
    <>
      <div
        className={s.viewport}
        ref={ref}
        data-feature="preview.pan"
        hidden={failed}
        aria-busy={loading}
        data-hand={hand || undefined}
        data-tool={mode}
        data-metering={metering || undefined}
        style={{ cursor: active || metering ? undefined : view.z === 1 ? 'zoom-in' : 'grab' }}
        onDoubleClick={(e) => (mode === 'crop' ? ui({ tool: 'none' }) : !active && !metering && toggleZoom(...fromMiddle(e)))}
        onClick={(e) => {
          const from = pressed.current
          pressed.current = undefined
          // A drag moved the photo; only a click leaves a spot.
          if (!metering || hand || !from || Math.hypot(e.clientX - from.x, e.clientY - from.y) > 4) return
          const at = spotAt(e)
          if (at.x >= 0 && at.x <= 1 && at.y >= 0 && at.y <= 1) void command({ type: 'densitometer', action: 'add', ...at })
        }}
        onPointerDownCapture={(e) => {
          // React also reports the menu of a spot here, which is not on the photo.
          if (!e.currentTarget.contains(e.target as Node)) return
          if (e.button === 0) pressed.current = { x: e.clientX, y: e.clientY }
          // Space or the wheel button moves the photo under any tool.
          const onSpot = (e.target as Element).closest('[data-feature="preview.densitometer.spot"]')
          if (hand || (!active && e.button === 0 && !onSpot) || e.button === 1) {
            if (hand || e.button === 1) e.stopPropagation()
            if (view.z <= 1) return
            pan.current = { x: e.clientX - view.x, y: e.clientY - view.y }
            e.currentTarget.setPointerCapture(e.pointerId)
          }
        }}
        onPointerDown={(e) => {
          if (mode === 'crop' && e.button === 0) startCrop('straighten', e)
        }}
        onPointerMove={(e) => {
          cropping.current?.move(e)
          pointer.current = { clientX: e.clientX, clientY: e.clientY }
          if (metering) measure(pan.current || hand ? undefined : spotAt(e))
          if (pan.current) go({ ...live.current, x: e.clientX - pan.current.x, y: e.clientY - pan.current.y })
          if (ring.current) {
            const [x, y] = fromMiddle(e)
            ring.current.style.translate = `${x}px ${y}px`
            ring.current.hidden = hand
          }
        }}
        onPointerLeave={() => {
          pointer.current = undefined
          if (metering) measure(undefined)
          if (ring.current) ring.current.hidden = true
        }}
        onLostPointerCapture={() => {
          pan.current = undefined
          cropping.current?.end()
        }}
      >
        <div
          className={s.layer}
          style={{
            width: px,
            height: py,
            transform:
              'translate(' +
              view.x +
              'px,' +
              view.y +
              'px) scale(' +
              view.z +
              ') scaleX(' +
              (!rendered && !compare && d.isHorizontallyFlipped ? -1 : 1) +
              ') rotate(' +
              turn * 90 +
              'deg) translate(' +
              -100 * (viewport.x + viewport.width / 2) +
              '%,' +
              -100 * (1 - viewport.y - viewport.height / 2) +
              '%) ' +
              geometry,
          }}
        >
          {/* The handles of a tool reach over the edge of the picture. */}
          <div className={s.picture} style={{ clipPath: inset(viewport) }}>
          <canvas ref={canvas} />
          <div className={s.warning} data-feature="preview.clipping" hidden={!clipping}>
            <canvas ref={warning} />
          </div>
          <canvas ref={detail} hidden />
          <div className={s.warning} hidden={!clipping}>
            <canvas ref={detailWarning} hidden />
          </div>
          <div className={s.warning} hidden={!tinted}>
            <canvas ref={tint} />
          </div>
          </div>
          <Overlay
            a={a}
            aperture={ap}
            corners={corners}
            setCorners={setCorners}
            aspect={sourceWidth / sourceHeight}
            size={{ width: px * view.z, height: py * view.z }}
            startCrop={startCrop}
            turning={turning}
          />
        </div>
        {metering && <DensitometerLayer stage={size} photo={onStage} spot={spotAt} />}
        {mode === 'healSpots' && (
          <div
            ref={ring}
            hidden
            className={s.ring}
            data-feature="heal.ring"
            style={{ width: 2 * brush * py * view.z, height: 2 * brush * py * view.z }}
          />
        )}
      </div>
      {failed && (
        <div className={'acrylic stack ' + s.retry}>
          <strong>{t('unavailable')}</strong>
          <B label={t('tryAgain')} onClick={() => {
            setFailed(false)
            load(true)
            retry(attempt + 1)
          }} />
        </div>
      )}
      {loading && (
        <div className={'floating ' + s.decoding} role="status">
          <progress aria-label={t('preview.loading')} />
        </div>
      )}
      <div ref={head} className={s.top} data-edges={hasEdges(mode) || undefined}>
        <span className="floating" data-feature="preview.status">
          {loading ? (
            <span data-feature="preview.loading">{t('preview.loading')}</span>
          ) : (
            failed ? t('unavailable') : t(original ? 'originalScan' : a.isConverted ? 'positive' : 'contact.negative')
          )}{' '}
          · {a.filename}
        </span>
        {degraded && (
          <span className="floating warn" data-feature="preview.degraded">
            {t('preview.degraded')} · {degraded}
          </span>
        )}
        {active && (
          <div className="floating wrap">
            {mode === 'crop' ? (
              <>
                <span data-feature="canvas.dimensions">
                  {turning
                    ? (d.straightenDegrees ?? 0).toFixed(1) + '°'
                    : Math.round(width * crop.width) + ' × ' + Math.round(height * crop.height)}
                </span>
                <Ratio a={a} />
                <Action data-feature="inspector.frame.orientation" />
                <Action data-feature="inspector.frame.clear" />
              </>
            ) : (
              <span>{t('tool.' + mode)}</span>
            )}
            {mode === 'colorChecker' && (
              <>
                <B
                  data-feature="inspector.develop.rotate"
                  icon={<ArrowRotateClockwise20Regular />}
                  onClick={() => setCorners([...corners.slice(1), corners[0]])}
                />
                <B
                  data-feature="inspector.develop.calibrate"
                  primary
                  onClick={() => {
                    void command({ type: 'sample', mode, points: corners })
                    ui({ tool: 'none' })
                  }}
                />
              </>
            )}
            {mode === 'crop' && <Action data-feature="canvas.cancel">{t('cancel')}</Action>}
            <B
              primary={mode === 'crop'}
              onClick={() => ui({ tool: 'none' })}
              label={t(
                [
                  'colorChecker',
                  'densityFilmBase',
                  'densityMaximum',
                  'neutralWhiteBalance',
                  'straightenLine',
                ].includes(mode)
                  ? 'cancel'
                  : 'done',
              )}
            />
          </div>
        )}
      </div>
      <div ref={bar} className={s.hud} data-edges={hasEdges(mode) || undefined}>
        <Notice />
        <div className={'floating ' + s.browse}>
          <Action data-feature="preview.hud.previous" icon={<ChevronLeft20Regular />} />
          <Action data-feature="preview.hud.next" icon={<ChevronRight20Regular />} />
        </div>
        <div className={'floating ' + s.tools}>
          <Action data-feature="preview.hud.rotate-left" icon={<ArrowRotateCounterclockwise20Regular />} />
          <Action data-feature="preview.hud.rotate-right" icon={<ArrowRotateClockwise20Regular />} />
          <Action data-feature="preview.hud.flip" icon={<FlipHorizontal20Regular />} />
          <Action
            data-feature="inspector.frame.line"
            icon={mode === 'straightenLine' ? <Ruler20Filled /> : <Ruler20Regular />}
            active={mode === 'straightenLine'}
          />
          <Action
            data-feature="inspector.frame.crop"
            icon={mode === 'crop' ? <Crop20Filled /> : <Crop20Regular />}
            active={mode === 'crop'}
          />
          <Action
            data-feature="heal.brush"
            icon={mode === 'healSpots' ? <Eraser20Filled /> : <Eraser20Regular />}
            active={mode === 'healSpots'}
          />
          <Action
            data-feature="preview.densitometer"
            icon={metered ? <Target20Filled /> : <Target20Regular />}
            active={!!metered}
          />
          <Action data-feature="compare.wipe" icon={<SplitVertical20Regular />} />
          <Action data-feature="compare.side" icon={<LayoutColumnTwo20Regular />} />
          <Action data-feature="lightbox.open" icon={<FullScreenMaximize20Regular />} />
        </div>
        <div className="floating">
          <B
            data-feature="preview.hud.minus"
            icon={<ZoomOut20Regular />}
            onClick={() => zoomTo(view.z / 1.3)}
          />
          <input
            data-feature="preview.hud.zoom"
            type="range"
            aria-label={t('preview.hud.zoom')}
            min="1"
            max={max}
            step=".01"
            value={view.z}
            style={{ '--fill': ((view.z - 1) * 100) / (max - 1) + '%' } as React.CSSProperties}
            onChange={(e) => zoomTo(+e.target.value)}
          />
          <B
            data-feature="preview.hud.plus"
            icon={<ZoomIn20Regular />}
            onClick={() => zoomTo(view.z * 1.3)}
          />
          <Action data-feature="preview.zoom" className="ghost">
            {view.z === 1 ? t('fit') : Math.round((view.z / actual) * 100) + '%'}
          </Action>
          <Action data-feature="preview.detail" className="ghost">
            {t('actual')}
          </Action>
        </div>
        <fieldset className="floating" disabled={!can('contact.favorite')}>
          <Rating data-feature="preview.hud.rating" value={a.rating} change={(rating) => mark({ rating })} />
          <B data-feature="preview.hud.label" className="ghost" onClick={(e) => open(popup ? undefined : below(e.currentTarget))}>
            <Dot n={a.colorLabel} />
          </B>
          <B
            data-feature="preview.hud.favorite"
            onClick={() => execute('contact.favorite')}
            className={'icon ghost ' + (a.isFavorite ? 'danger' : '')}
            icon={a.isFavorite ? <Heart20Filled /> : <Heart20Regular />}
          />
        </fieldset>
      </div>
      {popup && (
        <Menu point={popup} close={() => open(undefined)}>
          <Colors value={a.colorLabel} change={(colorLabel) => mark({ colorLabel })} />
        </Menu>
      )}
    </>
  )
}
function Overlay({
  a,
  aperture: ap,
  corners,
  setCorners,
  aspect,
  size,
  startCrop,
  turning,
}: {
  a: FilmAsset
  aperture: Rect
  corners: Point[]
  setCorners: (p: Point[]) => void
  aspect: number
  size: { width: number; height: number }
  startCrop: (grip: CropGrip, e: PointerEvent) => void
  turning: boolean
}) {
  const ref = useRef<SVGSVGElement>(null),
    drag = useRef<((p: Point, done: boolean) => void) | undefined>(undefined)
  const mode = useUI((s) => s.tool),
    overlay = useUI((s) => s.overlay),
    compare = useUI((s) => s.compare),
    mask = useUI((s) => s.mask),
    selected = useUI((s) => s.spot)
  const [path, draw] = useState<Point[]>([]),
    d = a.adjustments
  const point = (e: PointerEvent) => at(ref.current!, e.clientX, e.clientY)
  const capture = (e: PointerEvent, fn: (p: Point, done: boolean) => void) => {
    e.stopPropagation()
    e.preventDefault()
    ref.current!.setPointerCapture(e.pointerId)
    drag.current = fn
  }
  const pts = (p: Point[]) => p.map((v) => v.x + ',' + (1 - v.y)).join(' ')
  function handle(key: Handle, e: PointerEvent) {
    if (mode === 'crop') {
      if (e.button === 0) startCrop(key, e)
    } else if (mode === 'aperture') {
      const start = point(e),
        group = crypto.randomUUID()
      capture(e, (v) => {
        const rect = edgesOf(key as Exclude<Handle, 'move'>).reduce((r, edge) => resized(r, edge, v, start, 0.06), ap)
        void command({ type: 'aperture', rect, group })
      })
    }
  }
  function start(e: PointerEvent) {
    if (mode === 'none' || e.button !== 0) return
    const p = point(e)
    if (mode === 'densityFilmBase' || mode === 'densityMaximum' || mode === 'neutralWhiteBalance') {
      if (
        mode === 'neutralWhiteBalance' &&
        (p.x < ap.x || p.x > ap.x + ap.width || p.y < ap.y || p.y > ap.y + ap.height)
      )
        return notice(t('inside'))
      void command({ type: 'sample', mode, points: [p] })
      ui({ tool: 'none' })
      return
    }
    if (mode === 'straightenLine') {
      capture(e, (v, done) => {
        draw(done ? [] : [p, v])
        if (done) {
          const bounds = ref.current!.getBoundingClientRect()
          const dx = (v.x - p.x) * bounds.width, dy = (p.y - v.y) * bounds.height
          if (Math.hypot(dx, dy) < 12) return notice(t('shortLine'))
          void command({ type: 'level', assetID: a.id, dx, dy })
          ui({ tool: 'none' })
        }
      })
    }
    if (mode === 'healSpots') {
      const points = [p]
      capture(e, (v, done) => {
        const last = points.at(-1)!,
          distance = Math.hypot(v.x - last.x, v.y - last.y)
        const steps = Math.min(strokeLimit - points.length, Math.ceil(distance / Math.max(0.001, get().brush * 0.5)))
        if (distance > 0.0005)
          for (let i = 1; i <= steps; i++)
            points.push({
              x: last.x + ((v.x - last.x) * i) / steps,
              y: last.y + ((v.y - last.y) * i) / steps,
            })
        if (!done) return draw([...points])
        if ((d.healSpots?.length ?? 0) >= spotLimit) {
          draw([])
          notice(t('spotLimit'))
          return
        }
        const h = spot(points, get().brush, get().mode)
        void command({ type: 'heal', assetID: a.id, action: 'add', spot: h })
        ui({ spot: h.id })
        draw([])
      })
    }
  }
  const real = useUI((s) => !!s.state.enabledCommands)
  const corrected = real && mode === 'crop'
  const selectedCrop = d.crop
  const rect = within(ap, corrected && selectedCrop ? flipY(selectedCrop.rect) : selectedCrop?.rect ?? full)
  const rendered = real && mode === 'none' && !overlay
  const showCrop = mode === 'crop',
    guide = mode === 'aperture' || (overlay && !compare && mode === 'none')
  const refs = [
    d.densityCalibration?.filmBase?.point,
    d.densityCalibration?.maximumDensity?.point,
    d.neutralWhiteBalance?.point,
  ]
  return (
    <svg
      className={s.overlay}
      viewBox="0 0 1 1"
      preserveAspectRatio="none"
      ref={ref}
      onPointerDown={start}
      onPointerMove={(e) => drag.current?.(point(e), false)}
      onPointerUp={(e) => {
        drag.current?.(point(e), true)
        drag.current = undefined
      }}
      onPointerCancel={() => {
        drag.current = undefined
        draw([])
      }}
    >
      {!rendered && !compare && (showCrop || (d.crop && d.preserveSprockets && mode === 'none')) && (
        <path
          fillRule="evenodd"
          d={
            'M' +
            ap.x +
            ' ' +
            (1 - ap.y) +
            'h' +
            ap.width +
            'v-' +
            ap.height +
            'h-' +
            ap.width +
            'Z M' +
            rect.x +
            ' ' +
            (1 - rect.y) +
            'h' +
            rect.width +
            'v-' +
            rect.height +
            'h-' +
            rect.width +
            'Z'
          }
          fill={showCrop ? '#06070ba8' : d.borderTone === 'warmWhite' ? '#fff4df' : '#19191b'}
        />
      )}
      {showCrop && (
        <g data-feature="canvas.crop">
          <Handles rect={rect} crop start={handle} size={size} parts={turning ? 9 : 3} />
        </g>
      )}
      {guide && (
        <g
          data-feature="canvas.aperture"
          color="#68dcfd"
          pointerEvents={mode === 'aperture' ? 'auto' : 'none'}
        >
          <Handles rect={ap} start={handle} size={size} turned={!!((d.rotationQuarterTurns ?? 0) % 2)} mirrored={d.isHorizontallyFlipped} />
        </g>
      )}
      {/* Samples are often taken on the film edge, right where the handles are. */}
      {!rendered && !compare && mode !== 'aperture' && (
        <g data-feature="canvas.sample" style={{ pointerEvents: 'none' }}>
          {refs.map(
            (p, i) =>
              p && (
                <circle
                  key={i}
                  cx={p.x}
                  cy={1 - p.y}
                  r=".011"
                  stroke="white"
                  fill="#005f85"
                  strokeWidth=".003"
                />
              ),
          )}
        </g>
      )}
      {mode === 'colorChecker' && (
        <g data-feature="canvas.chart">
          <polygon
            points={pts(corners)}
            fill="none"
            stroke="white"
            strokeDasharray=".01 .006"
            strokeWidth=".003"
          />
          {corners.map((p, i) => (
            <g
              key={i}
              onPointerDown={(e) => {
                const from = point(e)
                capture(e, (v) => setCorners(corners.map((c, n) => (i === n ? { x: clamp(p.x + v.x - from.x), y: clamp(p.y + v.y - from.y) } : c))))
              }}
              style={{ cursor: 'move' }}
            >
              <ellipse
                cx={p.x}
                cy={1 - p.y}
                rx=".023"
                ry=".034"
                fill="#162e39"
                stroke="white"
                strokeWidth=".002"
              />
              <text x={p.x} y={1.01 - p.y} textAnchor="middle" fill="white" fontSize=".03">
                {[1, 6, 24, 19][i]}
              </text>
            </g>
          ))}
        </g>
      )}
      {mode === 'radialMask' &&
        d.localAdjustments?.map((item, i) => {
          const m = item.mask,
            c = m.center
          function move(e: PointerEvent, radius = false) {
            const group = crypto.randomUUID()
            ui({ mask: item.id })
            // What is grabbed stays under the pointer where it was grabbed.
            const start = point(e)
            const held = radius
              ? { x: c.x + m.radiusX - start.x, y: c.y - m.radiusY - start.y }
              : { x: c.x - start.x, y: c.y - start.y }
            capture(e, (v) => {
              const at = { x: v.x + held.x, y: v.y + held.y }
              const mask = radius
                ? { radiusX: clamp(Math.abs(at.x - c.x), 0.015), radiusY: clamp(Math.abs(at.y - c.y), 0.015) }
                : { center: { x: clamp(at.x), y: clamp(at.y) } }
              revise(
                'localAdjustments',
                (all) => all?.map((l) => (l.id === item.id ? { ...l, mask: { ...l.mask, ...mask } } : l)),
                group,
              )
            })
          }
          return (
            <g
              key={item.id}
              stroke={(mask ? mask === item.id : i === 0) ? '#fff' : '#8ce7ff'}
              strokeWidth=".003"
              fill="#0a182444"
              style={{ cursor: 'move' }}
            >
              <ellipse
                cx={c.x}
                cy={1 - c.y}
                rx={m.radiusX}
                ry={m.radiusY}
                fill="#ffffff09"
                onPointerDown={(e) => move(e)}
              />
              <ellipse
                cx={c.x}
                cy={1 - c.y}
                rx={m.radiusX * (1 - m.feather)}
                ry={m.radiusY * (1 - m.feather)}
                fill="none"
                strokeDasharray=".01 .008"
                pointerEvents="none"
              />
              <ellipse
                data-feature="canvas.mask"
                cx={c.x}
                cy={1 - c.y}
                rx=".015"
                ry=".022"
                onPointerDown={(e) => move(e)}
              />
              <rect
                data-feature="canvas.radius"
                style={{ cursor: 'nwse-resize' }}
                x={c.x + m.radiusX - 0.012}
                y={1 - c.y + m.radiusY - 0.018}
                width=".024"
                height=".036"
                onPointerDown={(e) => move(e, true)}
              />
            </g>
          )
        })}
      {mode === 'healSpots' && (
        <g data-feature="canvas.heal">
          {d.healSpots?.map((h) => {
            const c = h.points[0]
            function move(e: PointerEvent, source = false) {
              const start = point(e),
                group = crypto.randomUUID()
              ui({ spot: h.id })
              capture(e, (v) => {
                if (v.x === start.x && v.y === start.y) return
                const shift = (p: Point) => ({ x: clamp(p.x + v.x - start.x), y: clamp(p.y + v.y - start.y) })
                void command({
                  type: 'heal', action: source ? 'source' : 'move', assetID: a.id,
                  id: h.id, point: shift(source ? h.source : c), group,
                })
              })
            }
            return (
              <g
                key={h.id}
                stroke={h.isPendingReview ? '#ffba57' : selected === h.id ? '#fff' : '#66e5fd'}
                strokeDasharray={h.isEnabled ? undefined : '.006 .004'}
                strokeWidth=".0028"
                style={{ cursor: 'move' }}
                fill="#022a4633"
              >
                {/* A speck is smaller than a hand is steady: 7 px around it count. */}
                <ellipse
                  cx={c.x}
                  cy={1 - c.y}
                  rx={Math.max(h.radius / aspect, 7 / size.width)}
                  ry={Math.max(h.radius, 7 / size.height)}
                  fill="transparent"
                  stroke="none"
                  onPointerDown={(e) => move(e)}
                />
                <polyline
                  points={pts(h.points)}
                  strokeWidth={h.radius * 1.5}
                  opacity=".38"
                  strokeLinecap="round"
                  onPointerDown={(e) => move(e)}
                />
                <ellipse
                  data-feature="canvas.spot"
                  cx={c.x}
                  cy={1 - c.y}
                  rx={h.radius / aspect}
                  ry={h.radius}
                  onPointerDown={(e) => move(e)}
                />
                {selected === h.id && (
                  <>
                    <polyline points={pts([c, h.source])} strokeWidth=".0015" />
                    <ellipse
                      cx={h.source.x}
                      cy={1 - h.source.y}
                      rx={Math.max(h.radius / aspect, 9 / size.width)}
                      ry={Math.max(h.radius, 9 / size.height)}
                      fill="transparent"
                      stroke="none"
                      onPointerDown={(e) => move(e, true)}
                    />
                    <ellipse
                      data-feature="canvas.source"
                      cx={h.source.x}
                      cy={1 - h.source.y}
                      rx={h.radius / aspect}
                      ry={h.radius}
                      strokeDasharray=".005 .003"
                      onPointerDown={(e) => move(e, true)}
                    />
                  </>
                )}
              </g>
            )
          })}
        </g>
      )}
      {path.length > 0 && (
        <polyline
          data-feature="canvas.line"
          fill="none"
          points={pts(path)}
          stroke="white"
          strokeWidth={mode === 'straightenLine' ? 0.004 : get().brush}
          strokeLinecap="round"
        />
      )}
    </svg>
  )
}
