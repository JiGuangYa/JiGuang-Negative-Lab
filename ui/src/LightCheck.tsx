import { useEffect, useRef } from 'react'
import { B, Sheet } from './design/Controls'
import { command, useUI } from './store'
import { t } from './i18n'
import s from './Stand.module.css'

const close = () => void command({ type: 'lightCheck', action: 'close' })
export function LightCheckPanel() {
  const check = useUI((u) => u.state.lightCheck)
  const canvas = useRef<HTMLCanvasElement>(null)
  useEffect(() => {
    const ctx = canvas.current?.getContext('2d')
    if (!ctx || !check) return
    check.pixels.forEach((value, i) => {
      ctx.fillStyle = 'rgb(' + value + ' ' + value + ' ' + value + ')'
      ctx.fillRect(i % check.columns, Math.floor(i / check.columns), 1, 1)
    })
  }, [check])
  if (!check) return null
  const { rows, comparing, pixels, columns, name, difference, saved } = check
  const save = () => {
    const keys = ['light.title', 'light.difference', ...rows.flatMap((r) => [r.title, r.result, r.advice])]
    const labels = Object.fromEntries(keys.map((key) => [key, t(key)]))
    void command({ type: 'lightCheck', action: 'save', labels })
  }
  return (
    <Sheet title={t('light.title')} data-feature="rig.light" close={close} width={584} footer={
      <>
        <B label={t('light.compare')} disabled={comparing} onClick={() => command({ type: 'lightCheck', action: 'compare' })} />
        <B label={t('light.save')} disabled={comparing} onClick={save} />
        <B className="end" primary label={t(comparing ? 'cancel' : 'done')} onClick={close} />
      </>
    }>
      <div className={s.panel}>
        <div className={s.reference}>
          <canvas ref={canvas} aria-hidden width={columns} height={pixels.length / columns} />
          <div>
            <strong className="cut">{name}</strong>
            <span>{t('light.map')}</span>
            <small>{t('light.hint')}</small>
          </div>
        </div>
        {rows.map((r) => (
          <section key={r.title}>
            <div className="row">
              <strong>{t(r.title)}</strong>
              <span data-grade={r.result}>{t(r.result)}</span>
              <span className="end">{r.value}</span>
            </div>
            <small>{t(r.advice)}</small>
          </section>
        ))}
        <div role="status">
          {comparing && <progress aria-label={t('light.progress')} />}
          {difference && <div>{t('light.difference')} · {difference}</div>}
          {saved && <div>{t('light.saved', saved)}</div>}
        </div>
      </div>
    </Sheet>
  )
}
