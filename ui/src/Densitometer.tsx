import { useEffect, useRef, useState, type MouseEvent, type PointerEvent, type ReactNode, type RefObject } from 'react'
import { Target16Regular } from '@fluentui/react-icons'
import type { DensityReading, DensitometerSpotState } from './bridge/generated/studio'
import { densityLabel, meanDensity, paintZone, zoneGray, zones } from './bridge/density'
import { percentage } from './Clipping'
import { B, Menu, type Position } from './design/Controls'
import { t } from './i18n'
import { client, command, get, ui, useUI } from './store'
import s from './Densitometer.module.css'

const channels = ['red', 'green', 'blue'] as const
const spoken = (r?: DensityReading) =>
  r
    ? [
        t('densitometer.zone', zones[r.zone]),
        'L* ' + Math.round(r.lightness),
        'RGB ' + channels.map((c) => r[c]).join(' '),
        ...(r.density
          ? [t('densitometer.density') + ' ' + channels.map((c) => densityLabel(r.density![c])).join(' ')]
          : []),
      ].join(' · ')
    : '—'
const remove = (id: string) => void command({ type: 'densitometer', action: 'remove', id })
/** The menu of a spot, in the panel and over the photo. */
function useSpotMenu() {
  const [at, open] = useState<{ id: string; point: Position }>()
  return {
    openMenu: (id: string) => (e: MouseEvent) => {
      e.preventDefault()
      e.stopPropagation()
      open({ id, point: { x: e.clientX, y: e.clientY } })
    },
    menu: at && (
      <Menu point={at.point} close={() => open(undefined)}>
        <B onClick={() => remove(at.id)}>{t('densitometer.remove')}</B>
      </Menu>
    ),
  }
}

/** Readings under the histogram: the zones of the whole picture, the spot
 *  under the pointer and the spots kept on the photo. */
export function DensitometerPanel() {
  const d = useUI((u) => u.state.densitometer),
    pointed = useUI((u) => u.pointed?.reading),
    { openMenu, menu } = useSpotMenu()
  if (!d) return null
  const largest = Math.max(0.01, ...d.zones)
  return (
    <section className={s.panel} data-feature="inspector.densitometer" aria-label={t('preview.densitometer')}>
      <div
        className={s.zones}
        data-feature="inspector.densitometer.zones"
        role="group"
        aria-label={t('densitometer.zones')}
      >
        {zones.map((name, zone) => {
          const share = d.zones[zone] ?? 0,
            label = t('densitometer.zone', name) + ' · ' + t('zone.' + zone) + ' · ' + percentage(share)
          return (
            <button
              key={name}
              aria-label={label}
              title={label}
              aria-pressed={d.zone === zone}
              data-pointed={pointed?.zone === zone || undefined}
              onClick={() => command({ type: 'densitometer', action: 'zone', zone })}
            >
              <i style={{ height: share && Math.max(1, (26 * share) / largest) }} />
              <b style={{ background: `rgb(${zoneGray(zone)} ${zoneGray(zone)} ${zoneGray(zone)})` }} />
              <span>{name}</span>
            </button>
          )
        })}
      </div>
      <table>
        <thead>
          <tr>
            <th />
            <th>{t('densitometer.zones')}</th>
            <th>L*</th>
            <th colSpan={3}>RGB</th>
            <th colSpan={3} title={t('densitometer.densityHelp')}>
              {t('densitometer.density')}
            </th>
          </tr>
        </thead>
        <tbody>
          <Row
            reading={pointed}
            label={pointed ? spoken(pointed) : t('densitometer.hint')}
            marker={<Target16Regular />}
          />
          {d.spots.map((spot, i) => (
            <Row
              key={spot.id}
              reading={spot.reading}
              label={i + 1 + ' · ' + spoken(spot.reading)}
              marker={<em>{i + 1}</em>}
              openMenu={openMenu(spot.id)}
            />
          ))}
        </tbody>
      </table>
      <div className={s.foot}>
        <span>
          {d.range ? (
            <strong>
              {d.range.density === undefined
                ? t('densitometer.rangeZones', String(d.range.zones))
                : t('densitometer.range', String(d.range.zones), densityLabel(d.range.density))}
            </strong>
          ) : (
            !d.spots.length && <span>{t('densitometer.hint')}</span>
          )}
          {d.base && <span>{t(d.base === 'frameHighlight' ? 'densitometer.noBase' : 'densitometer.base')}</span>}
        </span>
        {d.spots.length > 0 && (
          <B
            data-feature="inspector.densitometer.clear"
            label={t('densitometer.clear')}
            title={t('inspector.densitometer.clear')}
            onClick={() => command({ type: 'densitometer', action: 'clear' })}
          />
        )}
      </div>
      {menu}
    </section>
  )
}
function Row({
  reading: r,
  label,
  marker,
  openMenu,
}: {
  reading?: DensityReading
  label: string
  marker: ReactNode
  openMenu?: (e: MouseEvent) => void
}) {
  return (
    <tr aria-label={label} onContextMenu={openMenu}>
      <td>{marker}</td>
      <td>
        <strong>{r ? zones[r.zone] : '—'}</strong>
      </td>
      <td>{r ? Math.round(r.lightness) : '—'}</td>
      {channels.map((c) => (
        <td key={c}>{r ? r[c] : '—'}</td>
      ))}
      {channels.map((c) => (
        <td key={c} data-channel={c}>
          {r?.density ? densityLabel(r.density[c]) : '—'}
        </td>
      ))}
    </tr>
  )
}

/** The kept spots and the reading beside the pointer. They stay the same size
 *  on screen, so they are laid out over the stage and not in the photo. */
export function DensitometerLayer({
  stage,
  photo,
  spot,
}: {
  stage: { width: number; height: number }
  /** Where the picture is on the stage. */
  photo: { x: number; y: number; width: number; height: number }
  spot: (e: { clientX: number; clientY: number }) => { x: number; y: number }
}) {
  const d = useUI((u) => u.state.densitometer),
    pointed = useUI((u) => u.pointed)
  const drag = useRef<{ id: string; x: number; y: number; frame: number }>(undefined),
    { openMenu, menu } = useSpotMenu()
  if (!d?.isReady) return null
  const place = (p: { x: number; y: number }) => ({ x: photo.x + p.x * photo.width, y: photo.y + p.y * photo.height })
  const grip = (p: DensitometerSpotState) => ({
    onPointerDown(e: PointerEvent<HTMLButtonElement>) {
      if (e.button) return
      e.stopPropagation()
      const from = spot(e)
      // The spot stays where it was picked up under the pointer.
      drag.current = { id: p.id, x: p.x - from.x, y: p.y - from.y, frame: 0 }
      e.currentTarget.setPointerCapture(e.pointerId)
      ui({ pointed: undefined })
    },
    onPointerMove(e: PointerEvent) {
      e.stopPropagation()
      const held = drag.current
      if (!held) return
      const at = spot(e)
      cancelAnimationFrame(held.frame)
      held.frame = requestAnimationFrame(
        () => void command({ type: 'densitometer', action: 'move', id: held.id, x: at.x + held.x, y: at.y + held.y }),
      )
    },
    onLostPointerCapture() {
      drag.current = undefined
    },
  })
  const at = pointed && place(pointed),
    reading = pointed?.reading
  const mean = reading && meanDensity(reading)
  return (
    <div className={s.layer}>
      {d.spots.map((p, i) => {
        const { x, y } = place(p)
        if (p.x < 0 || p.x > 1 || p.y < 0 || p.y > 1) return null
        return (
          <button
            key={p.id}
            className={s.spot}
            data-feature="preview.densitometer.spot"
            data-left={x + 70 > stage.width || undefined}
            style={{ translate: `${x}px ${y}px` }}
            aria-label={i + 1 + ' · ' + spoken(p.reading)}
            title={t('densitometer.spotHelp')}
            onClick={(e) => e.stopPropagation()}
            onDoubleClick={(e) => {
              e.stopPropagation()
              remove(p.id)
            }}
            onContextMenu={openMenu(p.id)}
            onKeyDown={(e) => {
              if (e.key !== 'Delete' && e.key !== 'Backspace') return
              e.preventDefault()
              e.stopPropagation()
              remove(p.id)
            }}
            {...grip(p)}
          >
            <span>
              <b>{i + 1}</b>
              {p.reading && ' ' + zones[p.reading.zone]}
            </span>
          </button>
        )
      })}
      {at && reading && (
        <div
          className={s.readout}
          data-left={at.x + 120 > stage.width || undefined}
          data-above={at.y + 40 > stage.height || undefined}
          style={{ translate: `${at.x}px ${at.y}px` }}
        >
          <span>
            <b>{zones[reading.zone]}</b>{' '}
            {mean === undefined ? 'L* ' + Math.round(reading.lightness) : 'D ' + densityLabel(mean)}
          </span>
        </div>
      )}
      {menu}
    </div>
  )
}

/** Asks Studio what is under the pointer, one question at a time. */
let asking = false
let waiting: { x: number; y: number } | undefined
export function measure(at: { x: number; y: number } | undefined) {
  waiting = at && at.x >= 0 && at.x <= 1 && at.y >= 0 && at.y <= 1 ? at : undefined
  if (!waiting) {
    if (get().pointed) ui({ pointed: undefined })
    return
  }
  if (asking) return
  const point = waiting
  asking = true
  void client
    .invoke('studio.measure', point)
    .then(({ reading }) => {
      if (waiting) ui({ pointed: { ...point, reading } })
    })
    .catch(() => undefined)
    .finally(() => {
      asking = false
      if (waiting && waiting !== point) measure(waiting)
    })
}

/** The chosen zone over the photo, painted from the pixels on screen. */
export function useZoneTint(source: RefObject<HTMLCanvasElement | null>, visible: boolean) {
  const target = useRef<HTMLCanvasElement>(null),
    zone = useUI((u) => u.state.densitometer?.zone)
  const shown = visible ? zone : undefined
  const paint = () => {
    if (shown !== undefined && source.current?.width && target.current) paintZone(source.current, target.current, shown)
  }
  const latest = useRef(paint)
  latest.current = paint
  useEffect(paint, [shown])
  return { tint: target, tinted: shown !== undefined, paintTint: () => latest.current() }
}
