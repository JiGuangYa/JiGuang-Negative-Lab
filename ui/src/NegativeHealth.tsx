import { useEffect, useState } from 'react'
import { Checkmark16Regular, ChevronRight12Regular, Copy16Regular, Eyedropper16Regular } from '@fluentui/react-icons'
import type { StudioCommand } from './bridge/generated/studio'
import { execute } from './commands'
import { CopyCheckButton } from './CopyCheck'
import { B } from './design/Controls'
import { studioText, t } from './i18n'
import { command, fail, useUI, held } from './store'
import s from './NegativeHealth.module.css'

const run = (action: Extract<StudioCommand, { type: 'negative' }>['action']) => void command({ type: 'negative', action })
const density = (value: number) => value.toFixed(2) + ' D'
const percent = (share: number) => (share > 0 && share < 0.005 ? '<1%' : Math.round(share * 100) + '%')

/** How the negative itself was exposed: one line under the histogram that
 *  opens for the figures. */
export function NegativePanel() {
  const n = useUI((u) => u.state.negative),
    id = useUI((u) => u.state.selectedAssetID),
    busy = useUI((u) => held(u) || !!u.state.testStrip),
    [copied, setCopied] = useState(false)
  useEffect(() => setCopied(false), [id])
  useEffect(() => {
    if (!copied) return
    const timer = window.setTimeout(() => setCopied(false), 2000)
    return () => clearTimeout(timer)
  }, [copied])
  if (!n) return null
  const figures = n.thinnest !== undefined && n.densest !== undefined && [
    ['thinnest', density(n.thinnest)], ['densest', density(n.densest)],
    ['range', density(n.densest - n.thinnest)], ['bare', percent(n.bareShare ?? 0)],
  ]
  return (
    <section className={s.panel} aria-label={t('inspector.negative')}>
      <button type="button" className={s.head} data-feature="inspector.negative" aria-expanded={n.isOpen}
        title={studioText(n.summary)} onClick={() => run('toggle')}>
        <strong>{t('inspector.negative')}</strong>
        <span>{studioText(n.summary)}</span>
        <ChevronRight12Regular aria-hidden />
      </button>
      {n.isOpen && (
        <div className={s.body}>
          {figures && (
            <dl>{figures.map(([key, value]) => <div key={key}><dt>{t('negative.' + key)}</dt><dd>{value}</dd></div>)}</dl>
          )}
          {n.roll && <p>{studioText(n.roll)}{t('negative.stop')}{t('negative.scenes')}</p>}
          <div className={s.actions}>
            {n.pending !== undefined ? (
              <>
                <progress aria-hidden />
                <span role="status">{t('negative.pending', n.pending)}</span>
                <B data-feature="inspector.negative.stop" label={t('inspector.negative.stop')} onClick={() => run('stop')} />
              </>
            ) : (
              <>
                {(n.status === 'needsMeasuring' || n.status === 'failed') && (
                  <B data-feature="inspector.negative.measure" label={t('inspector.negative.measure')} onClick={() => run('measure')} />
                )}
                {n.status === 'needsBase' && (
                  <B data-feature="inspector.negative.sample" icon={<Eyedropper16Regular />} disabled={busy}
                    onClick={() => execute('inspector.develop.dmin')}>{t('inspector.negative.sample')}</B>
                )}
                {n.unmeasured > 0 && (
                  <B data-feature="inspector.negative.measure-roll" label={t('inspector.negative.measure-roll')}
                    onClick={() => run('measureRoll')} />
                )}
                {figures && (
                  <B data-feature="inspector.negative.copy" icon={copied ? <Checkmark16Regular /> : <Copy16Regular />}
                    onClick={() => navigator.clipboard.writeText(n.lines.map((line) => studioText(line)).join('\n'))
                      .then(() => setCopied(true)).catch(fail)}>
                    {t(copied ? 'negative.copied' : 'inspector.negative.copy')}
                  </B>
                )}
              </>
            )}
          </div>
          <div className={s.actions}><CopyCheckButton /></div>
          {figures && <p>{t('negative.camera')}</p>}
        </div>
      )}
    </section>
  )
}
