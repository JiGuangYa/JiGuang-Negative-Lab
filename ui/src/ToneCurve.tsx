import { Target20Regular, ArrowCounterclockwise20Regular, ChevronDown16Regular } from '@fluentui/react-icons'
import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import { curveValues, isLine, line, movePoint, removePoint, takePoint } from './bridge/curve'
import { curveChannels, curveStyles } from './bridge/generated/spec'
import type { CurveTarget, NormalizedPoint, CurvePoint, FilmAsset, ToneCurve } from './bridge/generated/studio'
import { Action } from './Action'
import { B, Menu, below, type Position } from './design/Controls'
import { t } from './i18n'
import { Group, histogram, histogramBins } from './Inspector'
import { adjust, client, fail, get, revise, ui, useUI } from './store'
import s from './ToneCurve.module.css'

type Channel = keyof ToneCurve
const straight: ToneCurve = {
  master: line,
  red: line,
  green: line,
  blue: line,
}
const inputs = Array.from({ length: 121 }, (_, i) => i / 120)
const level = (v: number) => Math.round(v * 255)
const path = (points: CurvePoint[]) =>
  curveValues(points, inputs)
    .map((y, i) => (i ? 'L' : 'M') + (inputs[i] * 100).toFixed(2) + ' ' + (100 - y * 100).toFixed(2))
    .join('')

/** Tone curves for all channels together and for red, green and blue alone. */
export function ToneCurveGroup({ a }: { a: FilmAsset }) {
  const curve = a.adjustments.toneCurve ?? straight,
    // Channel curves would tint a black-and-white picture.
    channels = a.adjustments.monochrome?.isEnabled && !a.adjustments.pausedSections?.includes('monochrome') ? (['master'] as const) : curveChannels
  const targeting = useUI((s) => !!s.curveTool)
  const pairing = useUI((s) => s.tool === 'greyPair'),
    restoring = useUI((s) => s.tool === 'fade')
  const [picked, pick] = useState<Channel>('master')
  const [selected, select] = useState<number>()
  const [menu, openMenu] = useState<Position>()
  const channel = channels.find((c) => c === picked) ?? 'master',
    points = curve[channel],
    point = selected === undefined ? undefined : points[selected]
  useEffect(() => select(undefined), [channel, a.id])
  useEffect(() => {
    if (targeting) ui({ curveTool: channel })
  }, [targeting, channel])
  useEffect(() => () => ui({ curveTool: undefined }), [])
  const set = (next: CurvePoint[], group?: string, on = channel) =>
    revise('toneCurve', (v) => ({ ...(v ?? straight), [on]: next }), group)
  return (
    <div data-feature="inspector.curve">
      <Group
        section="curve" title="inspector.curve"
        extra={
          <>
            <B data-feature="inspector.curve.target" icon={<Target20Regular />} active={targeting}
              onClick={() => ui({ curveTool: targeting ? undefined : channel, tool: 'none' })} />
            <B
              className="ghost"
              data-feature="inspector.curve.style"
              aria-haspopup="menu"
              onClick={(e) => openMenu(menu ? undefined : below(e.currentTarget))}
            >
              {t('curve.style')}
              <ChevronDown16Regular />
            </B>
            <B
              className="ghost"
              data-feature="inspector.curve.reset"
              icon={<ArrowCounterclockwise20Regular />}
              disabled={!a.adjustments.toneCurve}
              onClick={() => {
                select(undefined)
                adjust({ toneCurve: undefined })
              }}
            />
          </>
        }
      >
        {menu && (
          <Menu point={menu} close={() => openMenu(undefined)}>
            {curveStyles.map(({ id, points }) => (
              <B
                key={id}
                onClick={() => {
                  pick('master')
                  select(undefined)
                  set(points, undefined, 'master')
                  openMenu(undefined)
                }}
              >
                <svg className={s.sample} viewBox="0 0 100 100" aria-hidden="true">
                  <path d={path(points)} />
                </svg>
                {t('curve.style.' + id)}
              </B>
            ))}
          </Menu>
        )}
        {channels.length > 1 && (
          <div
            className={s.channels}
            role="radiogroup"
            aria-label={t('inspector.curve.channel')}
            data-feature="inspector.curve.channel"
          >
            {curveChannels.map((c) => (
              <button
                key={c}
                type="button"
                role="radio"
                aria-checked={c === channel}
                data-channel={c}
                // A dot marks the curves that are in use.
                data-bent={!isLine(curve[c])}
                onClick={() => pick(c)}
              >
                {t('curve.' + c)}
              </button>
            ))}
          </div>
        )}
        <Plot channel={channel} curve={curve} shown={channels} selected={selected} select={select} change={set} />
        <small data-feature="inspector.curve.value" className={point ? '' : 'dim'}>
          {point ? t('curve.value', level(point.x), level(point.y)) : t('curve.hint')}
        </small>
        {channels.length > 1 && <Action data-feature="inspector.curve.grey-pair" active={pairing} />}
        {channels.length > 1 && <Action data-feature="inspector.curve.fade" active={restoring} data-tip={t('fade.help')} />}
      </Group>
    </div>
  )
}

function Plot({
  channel,
  curve,
  shown,
  selected,
  select,
  change,
}: {
  channel: Channel
  curve: ToneCurve
  shown: readonly Channel[]
  selected?: number
  select: (index?: number) => void
  change: (points: CurvePoint[], group?: string) => void
}) {
  const points = curve[channel],
    area = useRef<HTMLDivElement>(null),
    drag = useRef<{
      take: NonNullable<ReturnType<typeof takePoint>>
      rect: DOMRect
      group: string
      sent: string
    }>(undefined),
    nudged = useRef({ group: '', time: 0 })
  const at = (e: { clientX: number; clientY: number }, r = area.current!.getBoundingClientRect()) => {
    return {
      x: (e.clientX - r.left) / r.width,
      y: (r.bottom - e.clientY) / r.height,
      reach: 13 / Math.min(r.width, r.height),
    }
  }
  // The keyboard follows the pointer to the point it took.
  const focus = (index?: number) =>
    requestAnimationFrame(() => area.current?.querySelectorAll('button')[index ?? -1]?.focus({ preventScroll: true }))
  function follow(e: PointerEvent) {
    const d = drag.current
    if (!d) return
    const next = d.take.at(at(e, d.rect)),
      text = JSON.stringify(next.points)
    select(next.index)
    if (text === d.sent) return
    d.sent = text
    change(next.points, d.group)
  }
  function press(e: PointerEvent) {
    if (e.button) return
    const p = at(e),
      take = takePoint(p, points, p.reach)
    if (!take) return
    e.preventDefault()
    area.current!.setPointerCapture(e.pointerId)
    // The first change can add a line further up and move the diagram. The
    // point follows the pointer, not the diagram.
    drag.current = {
      take,
      rect: area.current!.getBoundingClientRect(),
      group: crypto.randomUUID(),
      sent: JSON.stringify(points),
    }
    follow(e)
    focus(take.index)
  }
  function remove(index: number) {
    const next = removePoint(index, points)
    select(next.length === points.length ? index : undefined)
    change(next)
  }
  function key(e: KeyboardEvent, index: number) {
    if (e.ctrlKey || e.altKey || e.metaKey) return
    const [dx, dy] =
      {
        ArrowLeft: [-1, 0],
        ArrowRight: [1, 0],
        ArrowUp: [0, 1],
        ArrowDown: [0, -1],
      }[e.key] ?? []
    if (dx !== undefined) {
      const step = (e.shiftKey ? 10 : 1) / 255,
        now = Date.now()
      if (now - nudged.current.time > 1200) nudged.current.group = crypto.randomUUID()
      nudged.current.time = now
      change(
        movePoint(index, { x: points[index].x + dx * step, y: points[index].y + dy * step }, points),
        nudged.current.group,
      )
    } else if (e.key === 'Delete' || e.key === 'Backspace') remove(index)
    else if (e.key === 'Escape') {
      select(undefined)
      ;(e.currentTarget as HTMLElement).blur()
    } else return
    e.preventDefault()
    e.stopPropagation()
  }
  return (
    <div
      className={s.plot}
      data-channel={channel}
      onPointerDown={press}
      onPointerMove={follow}
      onPointerUp={() => (drag.current = undefined)}
      onPointerCancel={() => (drag.current = undefined)}
      onDoubleClick={(e) => {
        const p = at(e),
          take = takePoint(p, points, p.reach)
        if (take && take.index < points.length && selected !== undefined) remove(take.index)
      }}
    >
      <div ref={area} data-feature="inspector.curve.point" className={s.area}>
        <Bins channel={channel} />
        <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
          <path className={s.grid} d="M0 0H100V100H0ZM25 0V100M50 0V100M75 0V100M0 25H100M0 50H100M0 75H100" />
          <path className={s.diagonal} d="M0 100L100 0" />
          {shown.map(
            (c) =>
              c !== channel &&
              !isLine(curve[c]) && <path key={c} data-channel={c} className={s.other} d={path(curve[c])} />,
          )}
          <path data-channel={channel} className={s.curve} d={path(points)} />
        </svg>
        {points.map((p, i) => (
          <button
            key={i}
            type="button"
            aria-label={t('inspector.curve.point') + ' ' + (i + 1) + ' · ' + t('curve.value', level(p.x), level(p.y))}
            aria-pressed={i === selected}
            style={{ left: p.x * 100 + '%', top: 100 - p.y * 100 + '%' }}
            onFocus={() => select(i)}
            onKeyDown={(e) => key(e, i)}
          />
        ))}
      </div>
    </div>
  )
}

/** The histogram of the picture as it is now. */
function Bins({ channel }: { channel: Channel }) {
  const data = useUI((s) => s.state.histogram),
    [sampled, sample] = useState(histogramBins)
  useEffect(() => {
    const draw = () => sample(histogramBins())
    histogram.addEventListener('draw', draw)
    return () => histogram.removeEventListener('draw', draw)
  }, [])
  const bins = data ? [data.red, data.green, data.blue] : sampled
  return (
    <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
      {(['red', 'green', 'blue'] as const).map(
        (c, k) =>
          (channel === 'master' || channel === c) &&
          bins[k]?.length > 1 && (
            <path
              key={c}
              data-channel={c}
              className={s.bins}
              d={
                'M0 100' +
                bins[k]
                  .map(
                    (v, i) =>
                      `L${((i / (bins[k].length - 1)) * 100).toFixed(1)} ${(100 - Math.min(1, v) * 90).toFixed(1)}`,
                  )
                  .join('') +
                'L100 100Z'
              }
            />
          ),
      )}
    </svg>
  )
}

/** One pre-curve reading for the press, even if the pointer moves before it arrives. */
export function useCurveTool(id: string, height: number) {
  const channel = useUI((s) => s.curveTool)
  const drag = useRef<{
    start: number; group: string; target?: CurveTarget; pointer: NormalizedPoint; ended?: boolean; changed?: boolean
  }>(undefined)
  const [label, setLabel] = useState<{ x: number; y: number; text: string }>()
  useEffect(() => {
    drag.current = undefined
    setLabel(undefined)
  }, [id, channel])
  function update() {
    const d = drag.current
    if (!d?.target || !channel || get().state.selectedAssetID !== id || get().curveTool !== channel) return
    const { points, index } = d.target, p = points[index]
    const y = Math.min(1, Math.max(0, p.y + (d.start - d.pointer.y) / Math.max(height, 1)))
    if (d.start !== d.pointer.y || d.changed) {
      d.changed = true
      const next = points.with(index, { x: p.x, y })
      revise('toneCurve', (v) => ({ ...(v ?? straight), [channel]: next }), d.group)
    }
    if (!d.ended) setLabel({ ...d.pointer, text: level(p.x) + ' → ' + level(y) })
  }
  function start(at: NormalizedPoint, pointer: NormalizedPoint) {
    if (!channel || at.x < 0 || at.y < 0 || at.x > 1 || at.y > 1) return
    const group = crypto.randomUUID()
    drag.current = { group, start: pointer.y, pointer }
    void client.invoke('studio.curveTarget', { id, channel, ...at }).then((target) => {
      if (drag.current?.group !== group) return
      drag.current.target = target
      update()
    }).catch(fail)
  }
  function move(pointer: NormalizedPoint) {
    if (!drag.current || drag.current.ended) return
    drag.current.pointer = pointer
    update()
  }
  function end() {
    if (drag.current) drag.current.ended = true
    setLabel(undefined)
  }
  return { channel, start, move, end, label }
}
