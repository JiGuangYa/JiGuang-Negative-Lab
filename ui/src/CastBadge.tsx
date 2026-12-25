import { useLayoutEffect, useRef, type RefObject } from 'react'
import { Dismiss12Regular } from '@fluentui/react-icons'
import { useUI } from './store'
import { execute } from './commands'
import { B } from './design/Controls'
import { t } from './i18n'
import { paintCast, type CastReading } from './CastView'
import s from './CastBadge.module.css'

const bands = ['shadows', 'midtones', 'highlights']
export const castText = (reading: CastReading) =>
  reading.some(Boolean)
    ? bands
        .map((band, i) => {
          const cast = reading[i]
          return t('cast.' + band) + ' ' + (cast ? [cast.hue && t('cast.' + cast.hue), cast.amount].filter((v) => v !== undefined).join(' ') : '—')
        })
        .join(' · ')
    : t('cast.noGray')

/** Stays on the photo while the magnified cast does, so that nobody takes it
 *  for the real picture. */
export function CastBadge({ reading }: { reading?: CastReading }) {
  return (
    <div className={'floating ' + s.badge} role="group" aria-label={t('preview.cast')} data-feature="preview.cast-reading">
      <strong>{t('cast.badge')}</strong>
      {reading && <span>{castText(reading)}</span>}
      <B icon={<Dismiss12Regular />} label={t('cast.end')} onClick={() => execute('preview.cast')} />
    </div>
  )
}

/** The magnified cast over another picture of the photo. `version` changes
 *  with the pixels of the source. */
export function CastLayer({ source, version, className }: {
  source: RefObject<HTMLCanvasElement | null>
  version: unknown
  className?: string
}) {
  const canvas = useRef<HTMLCanvasElement>(null),
    on = useUI((s) => !!s.state.castView)
  useLayoutEffect(() => {
    if (on && source.current && canvas.current) paintCast(source.current, canvas.current)
  }, [on, version])
  return on ? <canvas ref={canvas} className={className} hidden={!version} data-cast /> : null
}
