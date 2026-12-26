import { command, useAssets, useUI } from './store'
import { studioText, t } from './i18n'
import { Thumbnail } from './Library'
import { B, Sheet } from './design/Controls'
import s from './Failures.module.css'

/** The photos a batch left as they were, with the reason of each. */
export function Failures() {
  const failures = useUI((s) => s.state.failures),
    assets = useAssets(),
    busy = useUI((s) => !!s.state.batch)
  if (!failures) return null
  const { photos, work } = failures
  const close = () => void command({ type: 'failures', action: 'close' })
  return (
    <Sheet
      data-feature="failures.show"
      width={520}
      title={t('failures.title', photos.length)}
      close={close}
      footer={
        <>
          <span className="grow" />
          <B label={t('close')} onClick={close} />
          <B
            primary
            data-feature="failures.retry"
            label={t(work === 'splitting' ? 'failures.split' : 'failures.retry')}
            disabled={busy || !photos.length}
            onClick={() => void command({ type: 'failures', action: 'retry' })}
          />
        </>
      }
    >
      <p>{t('failures.hint')}</p>
      <ul className={s.list}>
        {photos.map(({ id, filename, reason }) => {
          const a = assets.get(id)
          return (
            <li key={id} data-feature="failures.photo">
              <span className={s.image}>{a && <Thumbnail a={a} slot="thumbFailure" width={96} />}</span>
              <span className={s.text}>
                <span className="cut">{filename}</span>
                <small className="dim">{studioText(reason)}</small>
              </span>
            </li>
          )
        })}
      </ul>
    </Sheet>
  )
}
