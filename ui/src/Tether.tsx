import { useEffect, useRef, useState } from 'react'
import { GuideLink } from './Guide'
import { Folder20Regular, Options20Regular, Warning16Regular, Warning20Filled } from '@fluentui/react-icons'
import { B, below, Check, Menu, Pick, Sheet, type Position } from './design/Controls'
import type { TetherCommand, TetherSettings } from './bridge/generated/studio'
import { t } from './i18n'
import { command, useUI } from './store'
import s from './Tether.module.css'

const send = (c: TetherCommand) => void command({ type: 'tether', ...c })
const close = () => send({ action: 'close' })

function Toggles({ settings }: { settings: TetherSettings }) {
  const update = (values: Partial<TetherSettings>) => send({ action: 'settings', settings: { ...settings, ...values } })
  return (
    <>
      <Check data-feature="tether.convert" value={settings.converts} change={(converts) => update({ converts })} />
      <Check
        data-feature="tether.carry"
        value={settings.carriesSettings}
        disabled={!settings.converts}
        change={(carriesSettings) => update({ carriesSettings })}
      />
      <Check
        data-feature="tether.follow"
        value={settings.followsNewest}
        change={(followsNewest) => update({ followsNewest })}
      />
      <Check data-feature="tether.sound" value={settings.playsSound} change={(playsSound) => update({ playsSound })} />
    </>
  )
}

/** Where the camera's software saves to, and what happens to each photo. */
export function Tether() {
  const rig = useUI((u) => u.state.defaultRigName)
  const tether = useUI((u) => u.state.tether),
    // Typing stays local; an input method must not lose its text to a reply.
    [name, rename] = useState<string>()
  const draft = tether?.draft
  if (!draft) return null
  const start = () => {
    if (draft.canStart) send({ action: 'start' })
  }
  return (
    <Sheet
      data-feature="tether.setup"
      extra={<GuideLink topic="tether" />}
      title={t('tether.title')}
      close={close}
      onEnter={start}
      footer={
        <>
          <B data-feature="tether.start" primary disabled={!draft.canStart} onClick={start} />
          <B label={t('cancel')} onClick={close} />
        </>
      }
    >
      <div className={s.setup}>
        <p>{t('tether.subtitle')}</p>
        <section className={s.hint}>
          <small>{t('tether.copyingChecklist')}</small>
          <GuideLink topic="copying" />
        </section>
        <section>
          <div className={'row ' + s.folder} data-feature="tether.folder">
            <Folder20Regular />
            <span className="grow">
              <span className="cut">{draft.folder?.split(/[\\/]/).filter(Boolean).pop() ?? t('tether.folder')}</span>
              {draft.problem ? (
                <small className="warn" role="alert">
                  {t('tether.problem.' + draft.problem)}
                </small>
              ) : (
                <small className="cut" data-tip={draft.folder}>
                  {draft.folder ?? t('tether.noFolder')}
                </small>
              )}
            </span>
            <B label={t(draft.folder ? 'tether.change' : 'tether.choose')} onClick={() => send({ action: 'choose' })} />
          </div>
          {draft.existing > 0 && (
            <Check
              data-feature="tether.existing"
              label={t('tether.existingCount', draft.existing)}
              value={draft.includesExisting}
              change={(includesExisting) => send({ action: 'draft', includesExisting })}
            />
          )}
        </section>
        <small className={s.hint}>{t('tether.hint')}</small>
        <section>
          {!draft.usesRoll && rig && <small>{t('rig.default', rig)}</small>}
          {draft.roll !== undefined && (
            <Pick
              data-feature="tether.target"
              value={draft.usesRoll ? 'roll' : 'new'}
              options={['new', 'roll'] as const}
              format={(v) => (v === 'roll' ? draft.roll! : t('tether.newRoll'))}
              change={(v) => send({ action: 'draft', usesRoll: v === 'roll' })}
            />
          )}
          {!draft.usesRoll && (
            <label className="row">
              <span className="grow">{t('tether.name')}</span>
              <input
                type="text"
                data-feature="tether.name"
                maxLength={120}
                value={name ?? draft.name}
                onChange={(e) => {
                  rename(e.target.value)
                  send({ action: 'draft', name: e.target.value })
                }}
              />
            </label>
          )}
        </section>
        <h2>{t('tether.each')}</h2>
        <section>
          <Toggles settings={tether.settings} />
        </section>
      </div>
    </Sheet>
  )
}

let audio: AudioContext | undefined
/** Two short soft notes: the photo is in, the film can move on. */
function chime() {
  audio ??= new AudioContext()
  const start = audio.currentTime
  for (const [frequency, delay] of [
    [1175, 0],
    [1568, 0.09],
  ]) {
    const tone = audio.createOscillator(),
      volume = audio.createGain(),
      at = start + delay
    tone.frequency.value = frequency
    volume.gain.setValueAtTime(0, at)
    volume.gain.linearRampToValueAtTime(0.12, at + 0.008)
    volume.gain.exponentialRampToValueAtTime(0.0001, at + 0.28)
    tone.connect(volume).connect(audio.destination)
    tone.start(at)
    tone.stop(at + 0.3)
  }
}

/** Above the photo for as long as photos may come in. */
export function TetherBar() {
  const tether = useUI((u) => u.state.tether),
    [menu, open] = useState<Position>(),
    received = useRef(0)
  const session = tether?.session,
    count = session?.received ?? 0,
    sounds = tether?.settings.playsSound
  useEffect(() => {
    if (count > received.current && sounds) chime()
    received.current = count
  }, [count, sounds])
  if (!tether || !session) return null
  const { status, failures, unseen, warnings } = session
  return (
    <div className={s.bar} data-status={status}>
      <span className={s.status} data-feature="tether.status" role="status" data-tip={session.folder}>
        {status === 'offline' ? <Warning20Filled className="warn" /> : <i />}
        <strong className="cut">{session.roll}</strong>
        <span className="cut">
          {status === 'offline' || status === 'receiving'
            ? t('tether.' + status)
            : count
              ? t('tether.received', count)
              : t('tether.waiting')}
        </span>
      </span>
      {failures.length > 0 && (
        <span
          className={'warn cut ' + s.failed}
          data-feature="tether.failures"
          data-tip={failures
            .slice(-8)
            .map((f) => f.filename + ' · ' + t('tether.failure.' + f.reason))
            .join('\n')}
        >
          {t('tether.failed', failures.length)}
        </span>
      )}
      {warnings && (
        <span className={'cut ' + s.scan} data-feature="tether.scan-warning" role="status" data-tip={[...warnings.map((x) => t('scan.' + x)), t('tether.scanHint')].join('\n')}>
          <Warning16Regular />
          {warnings.map((x) => t('scan.brief.' + x)).join(' · ')}
        </span>
      )}
      <span className="grow" />
      {count > 0 && (
        <B
          data-feature="tether.newest"
          className={unseen ? s.unseen : ''}
          label={unseen ? t('tether.unseen', unseen) : t('tether.newest')}
          onClick={() => send({ action: 'newest' })}
        />
      )}
      <B
        data-feature="tether.options"
        icon={<Options20Regular />}
        active={!!menu}
        onClick={(e) => open(menu ? undefined : below(e.currentTarget))}
      />
      <B data-feature="tether.stop" title={t('tether.stopHelp')} onClick={() => send({ action: 'stop' })} />
      {menu && (
        <Menu point={menu} close={() => open(undefined)}>
          <Toggles settings={tether.settings} />
          <hr />
          <B label={t('tether.reveal')} onClick={() => send({ action: 'reveal' })} />
        </Menu>
      )}
    </div>
  )
}
