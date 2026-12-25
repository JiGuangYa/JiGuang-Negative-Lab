import { useState } from 'react'
import { Add20Regular, VideoClip20Regular, Warning16Regular } from '@fluentui/react-icons'
import { B, Sheet } from './design/Controls'
import { command, useUI } from './store'
import { t } from './i18n'
import s from './MoveRoll.module.css'

/** Where the photos go, and what changes with the roll. */
export function MoveRoll() {
  const draft = useUI((s) => s.state.moveDraft),
    rolls = useUI((s) => s.state.rolls)
  const [name, rename] = useState(draft?.name ?? '')
  if (!draft) return null
  const { rollID, isMoving, isSplit } = draft
  const close = () => {
    if (!isMoving) void command({ type: 'movePhotos', action: 'close' })
  }
  const choose = (rollID?: string) => void command({ type: 'movePhotos', action: 'change', rollID, name })
  const apply = () => {
    if (!isMoving) void command({ type: 'movePhotos', action: 'apply', rollID, name })
  }
  const targets = rolls.filter((r) => draft.targets.includes(r.id))
  return (
    <Sheet
      title={t(isSplit ? 'photo.split-roll' : 'photo.move')}
      close={close}
      onEnter={apply}
      width={480}
      footer={
        <>
          <B primary label={t('move.apply')} onClick={apply} disabled={isMoving} />
          <B label={t('cancel')} onClick={close} disabled={isMoving} />
        </>
      }
    >
      <div className={s.move} data-feature={isSplit ? 'photo.split-roll' : 'photo.move'}>
        <p className={s.photos}>
          {draft.count === 1 ? draft.first : t('move.photos', draft.count, draft.first, draft.last)}
          {draft.companions > 0 && <small>{t('move.along', draft.companions)}</small>}
        </p>
        {!isSplit && targets.length > 0 && (
          <div className={s.rolls} role="radiogroup" aria-label={t('photo.move')}>
            <label>
              <input type="radio" name="target" checked={!rollID} disabled={isMoving} onChange={() => choose()} />
              <Add20Regular />
              <span className="cut grow">{t('move.new')}</span>
            </label>
            {targets.map((r) => (
              <label key={r.id}>
                <input type="radio" name="target" checked={rollID === r.id} disabled={isMoving} onChange={() => choose(r.id)} />
                <VideoClip20Regular />
                <span className="cut grow" title={r.name}>{r.name}</span>
                <small className="cut">
                  {[r.filmStock, r.assets.filter((a) => !a.trashedAt).length].filter((x) => x !== '').join(' · ')}
                </small>
              </label>
            ))}
          </div>
        )}
        {!rollID && (
          <label className="row">
            {t('move.name')}
            <input
              type="text"
              className="grow"
              maxLength={200}
              value={name}
              disabled={isMoving}
              onChange={(e) => rename(e.target.value)}
              onFocus={(e) => e.target.select()}
            />
          </label>
        )}
        <div role="status">
          {draft.warnings.map(({ kind, count }) => (
            <p key={kind} className={s.warning}>
              <Warning16Regular className="warn" />
              {t('move.' + kind, count)}
            </p>
          ))}
        </div>
        <small>{t('move.files')}</small>
      </div>
    </Sheet>
  )
}
