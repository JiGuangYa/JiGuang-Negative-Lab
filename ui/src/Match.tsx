import { useEffect, useRef, useState } from 'react'
import { GuideLink } from './Guide'
import { upload } from './bridge/client'
import type { MatchFrameState } from './bridge/generated/studio'
import { B, Check, Sheet, Slider } from './design/Controls'
import { studioText, t, toolSummary } from './i18n'
import { client, command, useAssets, useUI } from './store'
import s from './Match.module.css'

const stem = (name: string) => name.replace(/\.[^.]+$/, '')
const close = () => void command({ type: 'match', action: 'close' })

/** Photos as they would look next to the one in front. Pointing at one shows
 *  it as it is now. */
export function Match() {
  const session = useUI((u) => u.state.match),
    assets = useAssets()
  if (!session) return null
  const { frames, changes, reference } = session,
    seen = frames.filter((f) => f.status !== 'waiting').length
  const apply = () => {
    if (changes) void command({ type: 'match', action: 'apply' })
  }
  return (
    <Sheet
      data-feature="match.show"
      extra={<GuideLink topic="match" />}
      title={t('match.title')}
      width={980}
      close={close}
      onEnter={apply}
      footer={
        <>
          {seen < frames.length && (
            <progress
              className={s.progress}
              data-feature="match.progress"
              aria-label={t('match.progress')}
              max={frames.length}
              value={seen}
            />
          )}
          <span className={'grow ' + s.summary} role="status">
            {toolSummary(session)}
          </span>
          <B
            data-feature="match.apply"
            primary
            disabled={!changes}
            label={changes ? t('match.applyCount', changes) : t('match.apply')}
            onClick={apply}
          />
          <B label={t('cancel')} onClick={close} />
        </>
      }
    >
      <div className={'row ' + s.head}>
        <span className={s.reference}>
          <Picture id={reference} side="before" version="" />
        </span>
        <span className={'grow ' + s.about}>
          <strong className="cut">{t('match.reference') + ' ' + stem(assets.get(reference)?.filename ?? '')}</strong>
          <span>{t('match.compare')}</span>
        </span>
        <Check
          data-feature="match.brightness"
          value={session.brightness}
          change={(brightness) => command({ type: 'match', action: 'settings', brightness })}
        />
        <Check
          data-feature="match.colour"
          value={session.colour}
          change={(colour) => command({ type: 'match', action: 'settings', colour })}
        />
        <span className={s.strength}>
          <Slider
            data-feature="match.strength"
            value={Math.round(session.strength * 100)}
            range={[0, 100, 1]}
            reset={100}
            change={(n) => command({ type: 'match', action: 'settings', strength: n / 100 })}
          />
        </span>
      </div>
      <div className={s.grid} data-feature="match.frame">
        {frames.map((frame) => (
          <Frame key={frame.id} frame={frame} name={stem(assets.get(frame.id)?.filename ?? '')} strength={session.strength} />
        ))}
      </div>
    </Sheet>
  )
}

function Frame({ frame, name, strength }: { frame: MatchFrameState; name: string; strength: number }) {
  const { status, picture } = frame,
    label = frame.labelParts ? studioText(frame.labelParts) : frame.label,
    note = status === 'light' ? t('match.status.light') : ''
  return (
    <div
      className={s.card}
      role="img"
      tabIndex={0}
      data-status={status}
      aria-label={[name, note, label].filter(Boolean).join(' · ')}
    >
      <span className={s.mat}>
        <Picture id={frame.id} side="before" version="" />
        {picture && status !== 'same' && (
          <span className={s.after} style={{ ['--strength' as string]: strength }}>
            <Picture id={frame.id} side="after" version={picture} />
          </span>
        )}
      </span>
      <span className={s.name}>
        <span className="cut">{name}</span>
        {status === 'waiting' ? <span className={s.busy} /> : <span>{note}</span>}
      </span>
      <small className="cut">{label || ' '}</small>
    </div>
  )
}

function Picture({ id, side, version }: { id: string; side: 'before' | 'after'; version: string }) {
  const canvas = useRef<HTMLCanvasElement>(null),
    [ready, setReady] = useState(false),
    renderRevision = useUI((u) => u.state.renderRevisions[id])
  useEffect(
    () =>
      client.preview(
        { assetID: id, renderRevision, original: false, purpose: 'match-' + side + id, maxDimension: 400, match: side },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          setReady(true)
        },
        // The card says so in words.
        () => setReady(false),
      ),
    [id, side, version, renderRevision],
  )
  return <canvas ref={canvas} data-ready={ready || undefined} aria-hidden="true" />
}
