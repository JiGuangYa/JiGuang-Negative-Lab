import { useState } from 'react'
import { B, Pick, Sheet } from './design/Controls'
import { Thumbnail } from './Library'
import { t, language } from './i18n'
import { command, held, useUI } from './store'
import type { RetakeGroup, RetakesCommand, FilmAsset } from './bridge/generated/studio'
import s from './Stand.module.css'

const send = (c: RetakesCommand) => void command({ type: 'retakes', ...c })
const close = () => send({ action: 'close' })

export function Retakes() {
  const session = useUI((u) => u.state.retakes)
  const roll = useUI((u) => u.state.rolls.find((r) => r.id === session?.rollID))
  if (!session) return null
  const { name, progress, groups, reviewed, skipped, canEdit } = session
  const group = groups[0]
  return (
    <Sheet title={t('retake.title')} data-feature="rig.retakes" width={612} close={close}
      footer={<>
        {skipped > 0 && <span className="dim">{t('retake.skipped', skipped)}</span>}
        <B label={t(progress ? 'cancel' : 'done')} className="end" onClick={close} />
      </>}>
      <div className={s.panel}>
        <div className="row">
          <strong className="cut grow">{name}</strong>
          {group && <span>{reviewed + 1} / {reviewed + groups.length}</span>}
        </div>
        {progress ? (
          <section role="status">
            <strong>{t('retake.busy')}</strong>
            <small className="cut">{progress.filename}</small>
            <progress aria-label={t('retake.busy')} max={progress.total} value={progress.completed} />
          </section>
        ) : group && roll ? (
          <Review key={group.id} group={group} canEdit={canEdit} photos={roll.assets} />
        ) : <div role="status">{t(reviewed ? 'retake.reviewed' : 'retake.none')}</div>}
      </div>
    </Sheet>
  )
}

function Review({ group, photos, canEdit }: { group: RetakeGroup; photos: FilmAsset[]; canEdit: boolean }) {
  const [keep, select] = useState<string>()
  const [source, transfer] = useState('')
  const { id: groupID, shots } = group
  const find = (id: string) => photos.find((a) => a.id === id)
  const choice = keep && find(keep)
  const fixed = useUI((u) => shots.filter((x) => held(u, x.id)).map((x) => x.id).join())
  const kept = fixed ? fixed.split(',') : []
  return (
    <>
      <small>{t(canEdit ? 'retake.hint' : 'retake.readOnly')}</small>
      {shots.map(({ id, focus }, index) => {
        const a = find(id)
        return a && (
          <B key={id} className={s.shot} active={id === keep} disabled={!canEdit}
            onClick={() => { select(id); transfer('') }}>
            <span className={s.thumb}><Thumbnail a={a} slot="retake" width={240} /></span>
            <span className="cut grow">
              <strong>{a.filename}</strong>
              <small>{a.capturedAt === undefined ? t('retake.unknown') :
                new Date((a.capturedAt + 978307200) * 1000).toLocaleString(language)}</small>
            </span>
            <span>
              {t('retake.focus', focus)}
              {index === 0 && <small>{t('retake.best')}</small>}
            </span>
          </B>
        )
      })}
      {choice && (
        <section>
          <Pick label={t('retake.transfer')} disabled={kept.includes(choice.id)} value={source} options={['', ...shots.map((x) => x.id).filter((id) => id !== keep)]}
            format={(id) => find(id)?.filename ?? t('retake.own')} change={transfer} />
          {source && <small>{t('retake.local')}</small>}
          {!!kept.length && <small>{t('retake.locked')}</small>}
          <div role="status">{t('retake.confirm', choice.filename)}</div>
        </section>
      )}
      <div className="row">
        <B label={t('retake.survey')} disabled={shots.length > 9} title={shots.length > 9 ? t('retake.tooMany') : undefined}
          onClick={() => send({ action: 'survey', groupID })} />
        <B label={t('retake.all')} onClick={() => send({ action: 'dismiss', groupID })} />
        <B className="end" label={t('retake.trash')} disabled={!choice || !canEdit || shots.every((x) => x.id === keep || kept.includes(x.id))}
          onClick={() => send({ action: 'keep', groupID, keepID: keep, sourceID: source || undefined })} />
      </div>
    </>
  )
}
