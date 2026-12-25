import { useState } from 'react'
import { B, Pick, Sheet } from './design/Controls'
import type { ScanRigsCommand } from './bridge/generated/studio'
import { presetText, t, language } from './i18n'
import { command, useUI } from './store'
import s from './Tether.module.css'

const send = (c: ScanRigsCommand) => void command({ type: 'scanRigs', ...c })
const close = () => send({ action: 'close' })

export function ScanRigs() {
  const state = useUI((s) => s.state.scanRigs)
  const presets = useUI((s) => s.state.developmentPresets)
  const [name, rename] = useState('')
  const [presetID, preset] = useState('')
  const [selected, select] = useState<string>()
  const [deleting, remove] = useState(false)
  if (!state) return null
  const { items, defaultID, target, canEdit, canSave, canApply, progress } = state
  const rig = items.find((r) => r.id === selected) ?? items.find((r) => r.id === defaultID) ?? items.at(-1)
  const ids = items.map((r) => r.id)
  const label = (id: string) => items.find((r) => r.id === id)?.name ?? t('rig.none')
  return (
    <Sheet data-feature="rig.setup" title={t('rig.title')} close={close}
      footer={<B label={t(progress ? 'cancel' : 'done')} primary onClick={close} />}>
      <div className={s.setup}>
        {progress ? (
          <section role="status">
            <strong>{t('rig.check')}</strong>
            <small className="cut">{progress.filename}</small>
            <progress aria-label={t('rig.check')} max={progress.total} value={progress.completed} />
          </section>
        ) : (
          <>
            {rig && (
              <>
                <section>
                  <Pick label={t('rig.new')} options={['', ...ids]} value={defaultID ?? ''} format={label}
                    disabled={!canEdit} change={(id) => send({ action: 'choose', id: id || undefined })} />
                </section>
                <section>
                  <Pick label={t('rig.selected')} options={ids} value={rig.id} format={label}
                    change={(id) => { select(id); remove(false) }} />
                  {target && <small>{t('rig.changed', target)}</small>}
                  <div>{[t('rig.raw', t(rig.policy)), t('rig.rotation', rig.turns * 90), t(rig.flipped ? 'rig.flip' : 'rig.normal')].join(' · ')}</div>
                  {rig.preset && <div>{t('rig.preset')} · {rig.presetKey ? t(rig.presetKey) : rig.preset}</div>}
                  {rig.flat && <>
                    <span className="cut">{t('rig.flat', rig.flat)}</span>
                    <small>{t('rig.saved', new Date((rig.created! + 978307200) * 1000).toLocaleDateString(language))}</small>
                    <small>{t('rig.caution')}</small>
                  </>}
                  {target && !canApply && canEdit && <small>{t('rig.busy')}</small>}
                  {deleting && <small role="alert">{t('rig.remove')}</small>}
                  <div className="row">
                    <B label={t('rig.delete')} disabled={!canEdit} onClick={() => {
                      if (deleting) send({ action: 'delete', id: rig.id })
                      remove(!deleting)
                    }} />
                    {deleting ? <B label={t('cancel')} onClick={() => remove(false)} /> :
                      <B className="end" label={t('rig.apply')} disabled={!canApply} onClick={() => send({ action: 'apply', id: rig.id })} />}
                  </div>
                </section>
              </>
            )}
            {canSave ? (
              <section>
                <label className="row">
                  <span className="grow">{t('rig.name')}</span>
                  <input type="text" value={name} maxLength={64} onChange={(e) => rename(e.target.value)} />
                </label>
                <Pick label={t('rig.preset')} value={presetID} options={['', ...presets.map((p) => p.id)]} change={preset}
                  format={(id) => id ? presetText(presets.find((p) => p.id === id)!) : t('rig.none')} />
                <small>{t('rig.hint')}</small>
                <B label={t('rig.save')} disabled={!name.trim()} onClick={() => {
                  send({ action: 'save', name, presetID: presetID || undefined })
                  rename('')
                  select(undefined)
                }} />
              </section>
            ) : <p>{t(!canEdit ? 'studio.locked' : state.full ? 'rig.limit' : 'rig.require')}</p>}
          </>
        )}
      </div>
    </Sheet>
  )
}
