import { useEffect, useRef, useState } from 'react'
import { Warning16Regular } from '@fluentui/react-icons'
import { upload } from './bridge/client'
import { B, Sheet } from './design/Controls'
import { t, toolSummary } from './i18n'
import { client, command, useUI } from './store'
import s from './WhiteSource.module.css'

const send = (action: 'apply' | 'remove' | 'close') => void command({ type: 'whiteSource', action })

/** The rolls that can lend their white, and three photos before and after. */
export function WhiteSource() {
  const session = useUI((u) => u.state.whiteSource),
    rolls = useUI((u) => u.state.rolls)
  if (!session) return null
  const { choices, selected, samples, current } = session,
    name = (id: string) => rolls.flatMap((r) => r.assets).find((a) => a.id === id)?.filename ?? ''
  return (
    <Sheet
      data-feature="white.source"
      title={t('whiteSource.title')}
      width={760}
      close={() => send('close')}
      onEnter={() => selected && send('apply')}
      footer={
        <>
          <span className={'grow ' + s.dim} role="status">{toolSummary(session)}</span>
          {current && <B data-feature="white.remove" onClick={() => send('remove')} />}
          <B label={t('cancel')} onClick={() => send('close')} />
          <B data-feature="white.apply" primary disabled={!selected} onClick={() => send('apply')} />
        </>
      }
    >
      <p className={s.dim + ' cut'}>{session.title}{current && ' · ' + t('whiteSource.current', current)}</p>
      <div className={s.columns}>
        <div className={s.list} role="radiogroup" aria-label={t('whiteSource.list')}>
          {session.isSearching && <progress aria-label={t('whiteSource.searching')} />}
          {choices.map((c) => (
            <label key={c.id} className={s.choice} data-feature="white.choice" data-selected={c.id === selected || undefined}>
              <input
                type="radio" name="white-source" checked={c.id === selected}
                onChange={() => command({ type: 'whiteSource', action: 'choose', id: c.id })}
              />
              <span>
                <span className="cut">{c.name}</span>
                <small className="cut">{c.filmStock} · {t('whiteSource.frames', c.frames)}</small>
                {(!c.hasSameCamera || !c.hasSameStock) && (
                  <small className={s.warn}>
                    <Warning16Regular />
                    {t(c.hasSameCamera ? 'whiteSource.stock' : 'whiteSource.camera')}
                  </small>
                )}
              </span>
            </label>
          ))}
        </div>
        {samples.length > 0 && (
          <div className={s.samples}>
            <small>{t('whiteSource.before')}</small>
            <small>{t('whiteSource.after')}</small>
            {samples.flatMap((id) =>
              (['before', 'after'] as const).map((side) => (
                <Picture key={side + id} id={id} side={side} version={side === 'after' ? selected ?? '' : ''}
                  label={name(id) + ' ' + t('whiteSource.' + side)} />
              )),
            )}
          </div>
        )}
      </div>
    </Sheet>
  )
}

function Picture({ id, side, version, label }: { id: string; side: 'before' | 'after'; version: string; label: string }) {
  const canvas = useRef<HTMLCanvasElement>(null),
    [ready, setReady] = useState(false),
    renderRevision = useUI((u) => u.state.renderRevisions[id])
  useEffect(
    () =>
      client.preview(
        { assetID: id, renderRevision, original: false, purpose: 'white-' + side + id, maxDimension: 400, match: side },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          setReady(true)
        },
        () => setReady(false),
      ),
    [id, side, version, renderRevision],
  )
  return (
    <span className={s.mat} role="img" aria-label={label} data-feature="white.picture">
      <canvas ref={canvas} data-ready={ready || undefined} aria-hidden="true" />
    </span>
  )
}
