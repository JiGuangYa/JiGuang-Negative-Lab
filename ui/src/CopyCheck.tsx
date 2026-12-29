import type { CopyCheckAction } from './bridge/generated/studio'
import { B, Sheet } from './design/Controls'
import { command, useUI } from './store'
import { t } from './i18n'
import s from './Stand.module.css'

const send = (action: CopyCheckAction) => void command({ type: 'copyCheck', action })
const close = () => send('close')

export function CopyCheckButton({ tethered = false }: { tethered?: boolean }) {
  return <B data-feature="rig.focus" onClick={() => send(tethered ? 'latest' : 'open')} />
}

export function CopyCheckPanel() {
  const check = useUI((u) => u.state.copyCheck)
  if (!check) return null
  const { filename, total, completed, result, locations, differenceEV, compared, unreadable } = check
  const running = total > 0 && !result
  const progress = t('copyCheck.progress', Math.min(completed + 1, total), total)
  const details = locations.map((key) => t(key))
  if (differenceEV) details.push(differenceEV + ' EV')
  return (
    <Sheet title={t('rig.focus')} width={540} close={close} footer={
      <>
        {running && <B label={t('cancel')} onClick={() => send('cancel')} />}
        <B className="end" primary label={t('done')} onClick={close} />
      </>
    }>
      <div className={s.panel}>
        <strong>{filename}</strong>
        <small>{t('copyCheck.hint')}</small>
        {(['focus', 'blank'] as const).map((key) => (
          <section key={key}>
            <span id={'copy-' + key}>{t('copyCheck.' + key + 'Hint')}</span>
            <div className="row">
              <B label={t('copyCheck.' + key)} disabled={running} aria-describedby={'copy-' + key} onClick={() => send(key)} />
            </div>
          </section>
        ))}
        {running && <progress aria-label={progress} value={completed} max={total} />}
        <div role="status" aria-atomic="true">
          {running && progress}
          {result && (
            <section>
              {details.length > 0 && <strong>{details.join(' · ')}</strong>}
              <span>{t(result)}</span>
              {compared !== undefined && <small>{t('copyCheck.compared', compared)}</small>}
              {unreadable > 0 && <small>{t('copyCheck.skipped', unreadable)}</small>}
            </section>
          )}
        </div>
      </div>
    </Sheet>
  )
}
