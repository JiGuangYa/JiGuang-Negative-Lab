import type { ExposureBracketDraft } from './bridge/generated/studio'
import { B, Sheet } from './design/Controls'
import { command, useUI } from './store'
import { GuideLink } from './Guide'
import { t } from './i18n'
import s from './ThreeLight.module.css'

export function ExposureBracket() {
  const draft = useUI((u) => u.state.exposureBracketDraft)
  return draft ? <Review key={draft.id} draft={draft} /> : null
}

function Review({ draft }: { draft: ExposureBracketDraft }) {
  const close = () => void command({ type: 'exposureBracket', action: 'close', id: draft.id })
  const apply = () => void command({ type: 'exposureBracket', action: 'combine', id: draft.id })
  return (
    <Sheet
      title={t('bracket.title')}
      width={560}
      extra={<GuideLink topic="exposure-bracket" />}
      close={close}
      onEnter={apply}
      footer={<><B primary label={t('bracket.combine')} title={t('bracket.combineHelp')} aria-description={t('bracket.combineHelp')} onClick={apply} /><B label={t('cancel')} onClick={close} /></>}
    >
      <div className={s.review} data-feature="photo.exposure-bracket">
        <p>{t('bracket.hint')}</p>
        <ol aria-label={t('bracket.title')}>
          {draft.names.map((name, i) => <li key={draft.ids[i]}><strong>{i + 1}</strong> <bdi>{name}</bdi> <small>{t('bracket.identity')}</small></li>)}
        </ol>
        <p>{t('bracket.measure')}</p>
      </div>
    </Sheet>
  )
}
