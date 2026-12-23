import { useEffect, useRef, useState } from 'react'
import { CheckmarkCircle20Filled, Circle20Regular } from '@fluentui/react-icons'
import { B, Pick, Sheet } from './design/Controls'
import type { AutoLevelState, FilmAsset, LevelFrameState, LevelReference } from './bridge/generated/studio'
import { cropScale, degrees } from './bridge/helpers'
import { t } from './i18n'
import { Thumbnail } from './Library'
import { command, useUI } from './store'
import s from './Level.module.css'

const references: LevelReference[] = ['automatic', 'picture', 'frame']
const close = () => void command({ type: 'autoLevel', action: 'close' })

function summary({ frames, leftOut }: AutoLevelState) {
  const count = (status: string) => frames.filter((f) => f.status === status).length,
    waiting = count('waiting')
  if (waiting) return t('level.looking', waiting)
  return (
    [
      ['level.tilted', count('tilted')],
      ['level.even', count('level')],
      ['level.unknown', count('unknown')],
      ['level.leftOut', leftOut],
    ] as const
  )
    .filter(([, n]) => n)
    .map(([key, n]) => t(key, n))
    .join(' · ')
}

/** A roll as it would look level. Pointing at a frame shows it as it is now,
 *  with the edges it was judged by. */
export function Level() {
  const session = useUI((u) => u.state.autoLevel),
    rolls = useUI((u) => u.state.rolls)
  if (!session) return null
  const photos = new Map(rolls.flatMap((r) => r.assets).map((a) => [a.id, a])),
    { frames } = session,
    tilted = frames.filter((f) => f.status === 'tilted').length,
    included = frames.filter((f) => f.isIncluded).length,
    seen = frames.filter((f) => f.status !== 'waiting').length,
    everything = tilted > 0 && included === tilted
  const apply = () => {
    if (included) void command({ type: 'autoLevel', action: 'apply' })
  }
  return (
    <Sheet
      data-feature="level.show"
      title={t('level.title')}
      width={980}
      close={close}
      onEnter={apply}
      footer={
        <>
          {seen < frames.length && (
            <progress
              className={s.progress}
              data-feature="level.progress"
              aria-label={t('level.progress')}
              max={frames.length}
              value={seen}
            />
          )}
          <span className={'grow ' + s.summary} role="status">
            {summary(session)}
          </span>
          <B
            data-feature="level.all"
            label={t(everything ? 'level.none' : 'level.all')}
            disabled={!tilted}
            onClick={() => command({ type: 'autoLevel', action: 'all', value: !everything })}
          />
          <B
            data-feature="level.apply"
            primary
            disabled={!included}
            label={included ? t('level.applyCount', included) : t('level.apply')}
            onClick={apply}
          />
          <B label={t('cancel')} onClick={close} />
        </>
      }
    >
      <div className={'row ' + s.head}>
        <span className="grow">
          <strong className="cut">{session.title}</strong>
          <span>{t('level.hint')}</span>
        </span>
        <span data-tip={t('level.referenceHelp')}>{t('level.reference')}</span>
        <Pick
          data-feature="level.reference"
          compact
          value={session.reference}
          options={references}
          format={(r) => t('level.reference.' + r)}
          change={(reference) => command({ type: 'autoLevel', action: 'reference', reference })}
        />
      </div>
      <div className={s.grid} data-feature="level.frame">
        {frames.map((frame) => {
          const photo = photos.get(frame.id)
          return photo && <Frame key={frame.id} frame={frame} photo={photo} />
        })}
      </div>
    </Sheet>
  )
}

function Frame({ frame, photo }: { frame: LevelFrameState; photo: FilmAsset }) {
  const box = useRef<HTMLSpanElement>(null)
  const [shape, setShape] = useState(1.5)
  useEffect(() => {
    const canvas = box.current!.querySelector('canvas')!
    // The canvas takes the size of its picture when it arrives.
    const observer = new MutationObserver(
      () => canvas.width > 0 && canvas.height > 0 && setShape(canvas.width / canvas.height),
    )
    observer.observe(canvas, { attributes: true, attributeFilter: ['width', 'height', 'data-ready'] })
    return () => observer.disconnect()
  }, [])
  const { status, isIncluded, turn = 0 } = frame,
    name = photo.filename.replace(/\.[^.]+$/, ''),
    words = status === 'tilted' ? degrees(turn) : status === 'waiting' ? '' : t('level.status.' + status),
    details = [
      words,
      frame.reference && t('level.reference.' + frame.reference),
      frame.current && t('level.manual', degrees(frame.current)),
    ]
      .filter(Boolean)
      .join(' · ')
  return (
    <button
      className={s.card}
      aria-label={name + ' · ' + details}
      aria-pressed={isIncluded}
      data-status={status}
      data-tip={details}
      disabled={status === 'waiting'}
      onClick={() => command({ type: 'autoLevel', action: 'include', id: frame.id, value: !isIncluded })}
    >
      <span className={s.mat}>
        <span
          ref={box}
          className={s.picture}
          style={{ aspectRatio: shape, ['--fit' as string]: Math.min(1, shape / 1.4) }}
        >
          <span
            className={s.turned}
            style={isIncluded ? { transform: `rotate(${turn}deg) scale(${1 / cropScale(shape, turn)})` } : undefined}
          >
            <Thumbnail a={photo} slot="level" width={320} />
            <svg viewBox="0 0 1 1" preserveAspectRatio="none" aria-hidden="true">
              {frame.lines.map((l, i) => (
                <g key={i}>
                  <line {...l} />
                  <line {...l} />
                </g>
              ))}
            </svg>
          </span>
        </span>
        {status === 'tilted' && <i>{isIncluded ? <CheckmarkCircle20Filled /> : <Circle20Regular />}</i>}
      </span>
      <span className={s.name}>
        <span className="cut">{name}</span>
        {status === 'waiting' ? <span className={s.busy} /> : <b>{words}</b>}
      </span>
    </button>
  )
}
