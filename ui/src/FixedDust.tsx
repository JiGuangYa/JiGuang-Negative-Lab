import { CheckmarkCircle28Regular, ImageMultiple28Regular } from '@fluentui/react-icons'
import { GuideLink } from './Guide'
import { B, Sheet } from './design/Controls'
import type { FixedDustFindState } from './bridge/generated/studio'
import { t, toolSummary } from './i18n'
import { command, useUI } from './store'
import s from './FixedDust.module.css'

const close = () => void command({ type: 'fixedDust', action: 'close' })

/** Dust that lies at the same place of every scan, on an empty frame. */
export function FixedDust() {
  const session = useUI((u) => u.state.fixedDust)
  if (!session) return null
  const { phase, finds, changes, seen, total, aspect } = session,
    everything = finds.every((f) => f.isIncluded),
    open = phase === 'looking' || phase === 'found'
  const apply = () => {
    if (!open) close()
    else if (changes) void command({ type: 'fixedDust', action: 'apply' })
  }
  return (
    <Sheet
      data-feature="dust.fixed"
      extra={<GuideLink topic="fixed-dust" />}
      title={t('fixedDust.title')}
      width={720}
      close={close}
      onEnter={apply}
      footer={
        <>
          <span className={'grow ' + s.summary} role="status">
            {toolSummary(session)}
          </span>
          {phase === 'found' && (
            <B
              data-feature="dust.fixed.all"
              label={t(everything ? 'fixedDust.none' : 'fixedDust.all')}
              onClick={() => command({ type: 'fixedDust', action: 'all', value: !everything })}
            />
          )}
          {open && (
            <B
              data-feature="dust.fixed.apply"
              primary
              disabled={!changes}
              label={changes ? t('fixedDust.applyCount', changes) : t('fixedDust.apply')}
              onClick={apply}
            />
          )}
          <B label={t(open ? 'cancel' : 'done')} primary={!open} onClick={close} />
        </>
      }
    >
      <div className={s.panel}>
        <strong className="cut">{session.title}</strong>
        <div className={s.map} style={{ aspectRatio: aspect, ['--aspect' as string]: aspect }}>
          {phase === 'looking' ? (
            <progress data-feature="dust.fixed.progress" aria-label={t('fixedDust.progress')} max={total} value={seen} />
          ) : phase === 'found' ? (
            finds.map((find) => <Place key={find.id} find={find} aspect={aspect} />)
          ) : phase === 'few' ? (
            <ImageMultiple28Regular />
          ) : (
            <CheckmarkCircle28Regular />
          )}
        </div>
        <span className={s.hint}>{t('fixedDust.hint')}</span>
      </div>
    </Sheet>
  )
}

function Place({ find, aspect }: { find: FixedDustFindState; aspect: number }) {
  const { id, path, radius, photos, isIncluded } = find,
    xs = path.map((p) => p.x),
    ys = path.map((p) => p.y),
    left = Math.min(...xs),
    top = Math.min(...ys),
    // The radius is of the shorter side.
    across = radius * 2 * Math.min(1, 1 / aspect) * 100,
    down = radius * 2 * Math.min(1, aspect) * 100
  const label = t('fixedDust.place', id + 1, photos)
  return (
    <button
      className={s.place}
      data-feature="dust.fixed.place"
      aria-label={label}
      aria-pressed={isIncluded}
      data-tip={label}
      style={{
        left: ((left + Math.max(...xs)) / 2) * 100 + '%',
        top: ((top + Math.max(...ys)) / 2) * 100 + '%',
        width: `max(16px, calc(${(Math.max(...xs) - left) * 100 + across}% + 6px))`,
        height: `max(16px, calc(${(Math.max(...ys) - top) * 100 + down}% + 6px))`,
      }}
      onClick={() => command({ type: 'fixedDust', action: 'include', id, value: !isIncluded })}
    />
  )
}
