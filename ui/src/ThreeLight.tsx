import { useState } from 'react'
import type { ThreeLightDraft } from './bridge/generated/studio'
import { B, Pick, Sheet } from './design/Controls'
import { command, useUI } from './store'
import { GuideLink } from './Guide'
import { t } from './i18n'
import s from './ThreeLight.module.css'

export function ThreeLight() {
  const draft = useUI((u) => u.state.threeLightDraft)
  return draft ? <Review key={draft.id} draft={draft} /> : null
}

function Review({ draft }: { draft: ThreeLightDraft }) {
  const [orders, choose] = useState<string[]>(() => Array(draft.ids.length / 3).fill(''))
  const [values, enter] = useState(['', '', ''])
  const gains = values.map((x) => Number(x.trim().replace(',', '.')))
  const ready =
    orders.every((x) => draft.orders.includes(x)) &&
    gains.every((x) => x >= draft.minimum && x <= draft.maximum)
  const close = () => void command({ type: 'threeLight', action: 'close', id: draft.id })
  const apply = () => {
    if (ready)
      void command({
        type: 'threeLight',
        action: 'combine',
        id: draft.id,
        orders,
        gains,
      })
  }
  return (
    <Sheet
      title={t('rgb.title')}
      width={560}
      extra={<GuideLink topic="three-light" />}
      close={close}
      onEnter={apply}
      footer={
        <>
          <B
            primary
            label={t('rgb.combine')}
            disabled={!ready}
            title={ready ? t('rgb.target') : t('rgb.check')}
            aria-description={ready ? t('rgb.target') : t('rgb.check')}
            onClick={apply}
          />
          <B label={t('cancel')} onClick={close} />
        </>
      }
    >
      <div className={s.review}>
        <p>{t('rgb.hint')}</p>
        <div className={s.groups}>
          {orders.map((order, i) => (
            <section key={i} aria-label={t('rgb.order', i + 1)}>
              <Pick
                label={t('rgb.order', i + 1)}
                value={order}
                options={['', ...draft.orders]}
                format={(v) => v || t('rgb.choose')}
                change={(v) => choose(orders.with(i, v))}
              />
              {draft.names.slice(i * 3, i * 3 + 3).map((name, j) => (
                <div key={j}>
                  <strong>{order[j] || '–'}</strong> <bdi>{name}</bdi>
                </div>
              ))}
            </section>
          ))}
        </div>
        <p>{t('rgb.reference')}</p>
        <div className={s.gains}>
          {['R', 'G', 'B'].map((light, i) => (
            <label key={light}>
              {t('rgb.gain', light)}
              <input
                type="text"
                inputMode="decimal"
                value={values[i]}
                onChange={(e) => enter(values.with(i, e.target.value))}
              />
            </label>
          ))}
        </div>
        <small>{t('rgb.target')}</small>
      </div>
    </Sheet>
  )
}
