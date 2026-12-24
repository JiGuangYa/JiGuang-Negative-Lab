import { useEffect, useRef, useState, type PointerEvent, type ReactNode } from 'react'
import {
  ArrowSwap20Regular,
  ChevronLeft20Regular,
  ChevronRight20Regular,
  LinkMultiple20Filled,
  LinkDismiss20Regular,
  ArrowBidirectionalLeftRight20Regular,
  ZoomIn20Regular,
  ZoomOut20Regular,
} from '@fluentui/react-icons'
import { client, get, subscribeDraft, ui, useUI, type UI } from './store'
import { Action } from './Action'
import { t } from './i18n'
import { B, clamp, Pick } from './design/Controls'
import { upload } from './bridge/client'
import { quality } from './bridge/generated/spec'
import type { FilmAsset } from './bridge/generated/studio'
import { useSize } from './Library'
import { tintOver } from './design/luminance'
import { samplePreview } from './Inspector'
import { paintClipping } from './Clipping'
import { activate, compare, inputs, layout, overlays, photos, reference, referenceFirst, title, type Layout } from './comparison'
import s from './Compare.module.css'

// Zoom is relative to the fitted picture and the offset is a share of it, so
// linked panes show the same place even if their pictures differ in size.
const samples = new WeakMap<HTMLCanvasElement, ImageData>()
type View = { z: number; x: number; y: number }
type Side = 'current' | 'reference'
const fit: View = { z: 1, x: 0, y: 0 }
const bounded = ({ z, x, y }: View): View => {
  const edge = Math.max(0, z - 1) / 2
  return { z, x: clamp(x, -edge, edge), y: clamp(y, -edge, edge) }
}

export function Compare({ a, children }: { a: FilmAsset; children?: ReactNode }) {
  const [ref, size] = useSize<HTMLDivElement>()
  const mode = useUI(layout),
    first = useUI(referenceFirst),
    swapped = useUI((s) => s.comparison!.swapped),
    linked = useUI((s) => s.comparison!.linked) || mode !== 'sideBySide',
    token = useUI(reference),
    zoom = useUI((s) => s.zoomRequest),
    displayWidth = useUI((s) => s.state.picture?.width ?? s.state.metadata[a.id].pixelWidth),
    displayHeight = useUI((s) => s.state.picture?.height ?? s.state.metadata[a.id].pixelHeight)
  const [views, setViews] = useState<Record<Side, View>>({ current: fit, reference: fit }),
    [divider, setDivider] = useState(0.5),
    [aspects, setAspects] = useState<Record<Side, number>>({ current: 1.5, reference: 1.5 })
  const width = mode === 'sideBySide' ? (size.width - 1) / 2 : size.width
  const box = (side: Side) => {
    const w = Math.max(1, width - 32),
      h = Math.max(1, size.height - 128)
    return aspects[side] > w / h ? { width: w, height: w / aspects[side] } : { width: h * aspects[side], height: h }
  }
  const set = (side: Side, next: (v: View) => View) =>
    setViews((v) => {
      const moved = bounded(next(v[side]))
      return linked ? { current: moved, reference: moved } : { ...v, [side]: moved }
    })
  const native = Math.max(displayWidth, displayHeight),
    shown = Math.max(box('current').width, box('current').height) * devicePixelRatio,
    actual = Math.max(1, native / shown),
    max = Math.max(6, actual * 2)
  const zoomTo = (z: number, x = 0, y = 0) => {
    const next = clamp(z, 1, max)
    const around = (v: View) => bounded({ z: next, x: x - ((x - v.x) * next) / v.z, y: y - ((y - v.y) * next) / v.z })
    setViews((v) => ({ current: around(v.current), reference: around(v.reference) }))
  }
  const z = views.current.z
  useEffect(() => {
    if (!zoom) return
    if (zoom.type === 'actual') zoomTo(actual)
    else if (zoom.type === 'fit' || z !== 1) setViews({ current: fit, reference: fit })
    else zoomTo(actual > 1.05 ? actual : 2, zoom.x, zoom.y)
    ui({ zoomRequest: undefined })
  }, [zoom])
  useEffect(() => setViews({ current: fit, reference: fit }), [token])
  useEffect(() => {
    const idle = setTimeout(() => ref.current && tintOver(ref.current, samples), 140)
    return () => clearTimeout(idle)
  }, [views, mode, first, size])
  const change = (patch: Partial<NonNullable<UI['comparison']>>) => ui({ comparison: { ...get().comparison!, ...patch } })

  const picture = (side: Side) => (
    <Picture
      key={side}
      a={a}
      side={side}
      size={box(side)}
      container={{ width, height: size.height }}
      view={views[side]}
      aspect={(value) => setAspects((v) => (Math.abs(v[side] - value) < 0.002 ? v : { ...v, [side]: value }))}
      stage={ref}
    />
  )
  const pane = (side: Side, children: ReactNode) => (
    <Pane
      key={side}
      side={side}
      view={views[side]}
      box={box(side)}
      max={max}
      set={(next) => set(side, next)}
      click={() => {
        if (mode === 'flip') change({ swapped: !swapped })
        else if (mode === 'sideBySide' && side === 'reference') activate()
      }}
    >
      {children}
    </Pane>
  )
  const sides: Side[] = first ? ['reference', 'current'] : ['current', 'reference']
  return (
    <>
      <div className={s.stage} ref={ref} data-feature="compare.stage" data-layout={mode}>
        {mode === 'sideBySide' ? (
          sides.map((side) => pane(side, <>{picture(side)}<Label side={side} /></>))
        ) : mode === 'flip' ? (
          pane(swapped ? 'reference' : 'current', (
            <>
              {/* Both stay mounted so the flip is instant. */}
              <div className={s.stack} data-hidden={swapped}>{picture('current')}</div>
              <div className={s.stack} data-hidden={!swapped}>{picture('reference')}</div>
              <Label side={swapped ? 'reference' : 'current'} />
            </>
          ))
        ) : (
          <>
            {pane('current', (
              <>
                <div className={s.stack}>{picture(sides[1])}</div>
                <div className={s.stack} style={{ clipPath: 'inset(0 ' + (1 - divider) * 100 + '% 0 0)' }}>
                  {picture(sides[0])}
                </div>
                <Label side={sides[0]} />
                <Label side={sides[1]} end />
              </>
            ))}
            <Divider value={divider} change={setDivider} width={size.width} />
          </>
        )}
      </div>
      <div className={s.hud}>
        {children}
        <div className="floating">
          <Action data-feature="preview.hud.previous" icon={<ChevronLeft20Regular />} />
          <Action data-feature="preview.hud.next" icon={<ChevronRight20Regular />} />
        </div>
        <div className="floating">
          <Modes value={mode} />
          <References a={a} />
        </div>
        <div className="floating">
          <B
            data-feature="compare.swap"
            icon={<ArrowSwap20Regular />}
            active={swapped}
            onClick={() => change({ swapped: !swapped })}
          />
          {mode === 'sideBySide' && (
            <B
              data-feature="compare.link"
              icon={linked ? <LinkMultiple20Filled /> : <LinkDismiss20Regular />}
              active={linked}
              onClick={() => {
                if (!linked) setViews((v) => ({ current: v.current, reference: v.current }))
                change({ linked: !linked })
              }}
            />
          )}
          <B label={t('preview.hud.minus')} icon={<ZoomOut20Regular />} onClick={() => zoomTo(z / 1.3)} />
          <B label={t('preview.hud.plus')} icon={<ZoomIn20Regular />} onClick={() => zoomTo(z * 1.3)} />
          <Action data-feature="preview.zoom" className="ghost">
            {z === 1 ? t('fit') : Math.round((z / actual) * 100) + '%'}
          </Action>
          <B data-feature="compare.end" primary label={t('done')} onClick={() => ui({ comparison: undefined })} />
        </div>
      </div>
    </>
  )
}
function Modes({ value }: { value: Layout }) {
  const allowed = useUI((s) => overlays(s))
  return (
    <Pick
      compact
      data-feature="compare.layout"
      value={value}
      options={(['flip', 'wipe', 'sideBySide'] as const).filter((k) => allowed || k !== 'wipe')}
      format={(k) => t('compare.' + k)}
      change={(k) => compare(k)}
    />
  )
}
function References({ a }: { a: FilmAsset }) {
  const state = useUI((s) => s)
  const options = [
    'original',
    ...(a.snapshots ?? []).map((x) => 'snapshot:' + x.id),
    ...state.state.developmentPresets.map((p) => 'preset:' + p.id),
    ...photos(state).map((p) => 'photo:' + p.id),
  ]
  return (
    <Pick
      compact
      data-feature="compare.reference"
      value={reference(state)}
      options={options}
      format={(k) => title(state, k)}
      change={(k) => compare(layout(get()), k)}
    />
  )
}
function Label({ side, end = false }: { side: Side; end?: boolean }) {
  const text = useUI((s) =>
    side === 'reference'
      ? title(s, reference(s))
      : reference(s).startsWith('photo:')
        ? s.assets.get(s.state.selectedAssetID!)!.filename
        : t('compare.current'),
  )
  return <span className={'floating ' + s.label} data-end={end}>{text}</span>
}
function Divider({ value, change, width }: { value: number; change: (v: number) => void; width: number }) {
  const drag = useRef<number | undefined>(undefined)
  const move = (e: PointerEvent) => {
    if (drag.current !== undefined) change(clamp((e.clientX - drag.current) / Math.max(1, width)))
  }
  return (
    <div
      className={s.divider}
      style={{ left: value * 100 + '%' }}
      role="slider"
      tabIndex={0}
      data-feature="compare.divider"
      aria-label={t('compare.divider')}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Math.round(value * 100)}
      onPointerDown={(e) => {
        drag.current = e.clientX - value * width
        e.currentTarget.setPointerCapture(e.pointerId)
      }}
      onPointerMove={move}
      onLostPointerCapture={() => (drag.current = undefined)}
      onKeyDown={(e) => {
        const step = { ArrowLeft: -0.02, ArrowRight: 0.02 }[e.key]
        if (!step) return
        e.preventDefault()
        e.stopPropagation()
        change(clamp(value + step * (e.shiftKey ? 5 : 1)))
      }}
    >
      <span className="floating"><ArrowBidirectionalLeftRight20Regular /></span>
    </div>
  )
}
function Pane({
  side, view, box, max, set, click, children,
}: {
  side: Side
  view: View
  box: { width: number; height: number }
  max: number
  set: (next: (v: View) => View) => void
  click: () => void
  children: ReactNode
}) {
  const ref = useRef<HTMLDivElement>(null),
    drag = useRef<{ x: number; y: number; view: View; moved: boolean } | undefined>(undefined)
  const live = useRef({ box, max, set })
  live.current = { box, max, set }
  useEffect(() => {
    const el = ref.current!
    const wheel = (e: WheelEvent) => {
      e.preventDefault()
      const { box, max, set } = live.current
      set((v) => {
        if (!e.ctrlKey && v.z > 1 && (e.deltaX !== 0 || Math.abs(e.deltaY) < 25))
          return { ...v, x: v.x - e.deltaX / box.width, y: v.y - e.deltaY / box.height }
        const z = clamp(v.z * Math.exp(-e.deltaY * 0.0025), 1, max),
          b = el.getBoundingClientRect()
        const x = (e.clientX - b.x - b.width / 2) / box.width,
          y = (e.clientY - b.y - b.height / 2) / box.height
        return { z, x: x - ((x - v.x) * z) / v.z, y: y - ((y - v.y) * z) / v.z }
      })
    }
    el.addEventListener('wheel', wheel, { passive: false })
    return () => el.removeEventListener('wheel', wheel)
  }, [])
  return (
    <div
      ref={ref}
      className={s.pane}
      data-side={side}
      data-feature="compare.pan"
      style={{ cursor: view.z > 1 ? 'grab' : undefined }}
      onDoubleClick={(e) => {
        const b = e.currentTarget.getBoundingClientRect()
        ui({
          zoomRequest: {
            type: 'toggle',
            x: (e.clientX - b.x - b.width / 2) / box.width,
            y: (e.clientY - b.y - b.height / 2) / box.height,
          },
        })
      }}
      onPointerDown={(e) => {
        if (e.button > 1) return
        drag.current = { x: e.clientX, y: e.clientY, view, moved: false }
        e.currentTarget.setPointerCapture(e.pointerId)
      }}
      onPointerMove={(e) => {
        const d = drag.current
        if (!d) return
        const dx = e.clientX - d.x,
          dy = e.clientY - d.y
        if (Math.hypot(dx, dy) > 3) d.moved = true
        if (d.moved && d.view.z > 1) set(() => ({ z: d.view.z, x: d.view.x + dx / box.width, y: d.view.y + dy / box.height }))
      }}
      onPointerUp={(e) => {
        if (drag.current && !drag.current.moved && e.button === 0 && e.detail < 2) click()
      }}
      onLostPointerCapture={() => (drag.current = undefined)}
    >
      {children}
    </div>
  )
}
function Picture({
  a, side, size, container, view, aspect, stage,
}: {
  a: FilmAsset
  side: Side
  size: { width: number; height: number }
  container: { width: number; height: number }
  view: View
  aspect: (value: number) => void
  stage: React.RefObject<HTMLDivElement | null>
}) {
  const canvas = useRef<HTMLCanvasElement>(null),
    warning = useRef<HTMLCanvasElement>(null),
    detail = useRef<HTMLCanvasElement>(null)
  const [loading, load] = useState(true),
    [failed, fail] = useState(false)
  const token = useUI((s) => (side === 'current' ? 'current' : reference(s))),
    // Only what changes these pixels, so dragging a slider redraws one side.
    key = useUI((s) => (side === 'current' ? String(s.state.renderRevisions[a.id]) : inputs(s))),
    q = useUI((s) => s.state.preferences.previewQuality),
    real = useUI((s) => !!s.state.enabledCommands),
    clipping = useUI((s) => !!s.state.preferences.showClipping),
    m = useUI((s) => s.state.metadata[token.startsWith('photo:') ? token.slice(6) : a.id])
  const warn = useRef(clipping)
  const paint = () => {
    if (warn.current && canvas.current?.width) paintClipping(canvas.current, warning.current!)
  }
  const request = () => ({
    assetID: a.id, renderRevision: get().state.renderRevisions[a.id], original: false, reference: token,
  })
  const purpose = side === 'current' ? 'compareCurrent' : 'compare'
  useEffect(() => {
    load(true)
    return client.preview(
      { ...request(), purpose, maxDimension: quality[q] },
      (header, buffer) => {
        upload(canvas.current!, header, buffer)
        detail.current!.hidden = true
        aspect(header.width / header.height)
        paint()
        samples.set(canvas.current!, samplePreview(canvas.current!))
        if (stage.current) tintOver(stage.current, samples)
        load(false)
        fail(false)
      },
      () => {
        load(false)
        fail(true)
      },
    )
  }, [a.id, token, key, q])
  useEffect(() => {
    if (side !== 'current' || !real) return
    let cancel: (() => void) | undefined
    const stop = subscribeDraft(() => {
      detail.current!.hidden = true
      const { reference, ...input } = request()
      cancel = client.preview({ ...input, purpose, draft: true, maxDimension: 320 }, (header, buffer) => {
        upload(canvas.current!, header, buffer)
        paint()
      })
    })
    return () => {
      stop()
      cancel?.()
    }
  }, [a.id, side, real])
  useEffect(() => {
    warn.current = clipping
    paint()
  }, [clipping])
  useEffect(() => {
    const el = detail.current!
    el.hidden = true
    const edge = Math.max(size.width, size.height) * view.z * devicePixelRatio
    if (loading || failed || view.z <= 1 || edge <= quality[q]) return
    // The visible part of the finished picture, measured from the bottom left.
    const w = Math.min(1, container.width / size.width / view.z),
      h = Math.min(1, container.height / size.height / view.z)
    const x = clamp(0.5 - view.x / view.z - w / 2, 0, 1 - w),
      top = clamp(0.5 - view.y / view.z - h / 2, 0, 1 - h)
    let cancel: (() => void) | undefined
    const timer = setTimeout(() => {
      cancel = client.preview(
        {
          ...request(), purpose: purpose + 'Detail', region: { x, y: 1 - top - h, width: w, height: h },
          maxDimension: Math.min(Math.max(m.pixelWidth, m.pixelHeight), Math.ceil(edge)),
        },
        (header, buffer) => {
          upload(el, header, buffer)
          Object.assign(el.style, { left: x * 100 + '%', top: top * 100 + '%', width: w * 100 + '%', height: h * 100 + '%' })
          el.hidden = false
        },
        () => {},
      )
    }, 180)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [loading, failed, view, size.width, size.height, container.width, container.height, key, q])
  return (
    <div
      className={s.picture}
      aria-busy={loading}
      style={{
        ...size,
        transform: 'translate(-50%,-50%) translate(' + view.x * size.width + 'px,' + view.y * size.height + 'px) scale(' + view.z + ')',
      }}
    >
      <canvas ref={canvas} data-compare={side} hidden={failed} />
      <canvas ref={detail} hidden />
      <canvas ref={warning} className={s.warning} hidden={!clipping || failed} />
      {failed && <p role="alert">{t('unavailable')}</p>}
    </div>
  )
}
