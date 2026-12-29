import { useState } from 'react'
import type { LibraryCheckChange, LibraryCheckReport } from './bridge/generated/studio'
import { B, Check, Pick } from './design/Controls'
import { displayPath } from './design/paths'
import { t } from './i18n'
import { command, useUI } from './store'
import s from './LibraryCheckSettings.module.css'

const label = (key: string) => t('check.' + key)

export function LibraryCheckSettings() {
  const report = useUI((ui) => ui.state.libraryCheck)
  const rolls = useUI((ui) => ui.state.rolls).filter((roll) => !roll.removedAt)
  const [folder, setFolder] = useState('')
  const [checksums, setChecksums] = useState(false)
  const [consent, review] = useState<{ id: string; change: LibraryCheckChange }>()
  const preview = report?.phase === 'ready' && consent?.id === report.id ? consent.change : undefined
  const busy = report?.phase === 'checking' || report?.phase === 'saving'
  const rollID = rolls.find((r) => r.id === folder)?.id
  const start = () => void command({ type: 'libraryCheck', action: 'start', rollID, checksums })
  return (
    <section className={s.card} data-feature="settings.library-check" aria-label={t('settings.library-check')}>
      <strong>{t('settings.library-check')}</strong>
      <small>{label('help')}</small>
      <Pick label={label('scope')} value={rollID ?? ''} options={['', ...rolls.map((r) => r.id)]}
        format={(id) => rolls.find((r) => r.id === id)?.name ?? label('none')}
        disabled={busy || !!preview} change={setFolder} />
      <Check label={label('full')} value={checksums} disabled={busy || !!preview} change={setChecksums} />
      <small>{label('hint')}</small>
      {busy ? (
        <div className="wrap">
          <progress aria-label={label(report.phase)} value={report.total ? report.completed : undefined} max={report.total || 1} />
          <B label={t('cancel')} onClick={() => command({ type: 'libraryCheck', action: 'cancel', id: report.id })} />
        </div>
      ) : !preview && (
        <div className="wrap">
          <B label={label(report ? 'retry' : 'start')} onClick={start} />
          {report && <B label={label('close')} onClick={() => command({ type: 'libraryCheck', action: 'close', id: report.id })} />}
        </div>
      )}
      <strong role="status">{report && label(report.phase)}</strong>
      {report?.phase === 'ready' && (
        <Results key={report.id} report={report} preview={preview}
          review={(change) => review(change ? { id: report.id, change } : undefined)} />
      )}
      {report?.backup && <><small>{label('restore')}</small><span className={s.path}>{displayPath(report.backup)}</span></>}
    </section>
  )
}

function Results({ report, preview, review }: {
  report: LibraryCheckReport
  preview?: LibraryCheckChange
  review: (change?: LibraryCheckChange) => void
}) {
  const [filter, setFilter] = useState('')
  const [page, go] = useState(0)
  const groups = new Map<string, number>()
  for (const row of report.items) groups.set(row.kind, (groups.get(row.kind) ?? 0) + 1)
  const rows = report.items.filter((row) => preview ? row.change === preview : !filter || row.kind === filter)
  const pages = Math.ceil(rows.length / 50)
  return <>
    {preview ? (
      <>
        <strong>{label(preview)} · {rows.length}</strong>
        <small>{label('consent')}</small>
      </>
    ) : (
      <>
        <small>{label(report.blocked ? 'blocked' : 'guidance')}</small>
        <Pick label={label('all')} value={filter} options={['', ...Array.from(groups.keys()).sort()]}
          format={(key) => label(key || 'all') + ' · ' + (groups.get(key) ?? report.items.length)}
          change={(key) => { setFilter(key); go(0) }} />
      </>
    )}
    {!!rows.length && <ul key={(preview ?? filter) + page} aria-label={label('all')} tabIndex={0} className={s.rows}>
      {rows.slice(50 * page, 50 * (page + 1)).map((row, i) => (
        <li key={i}>
          <strong>{[row.roll, label(row.kind)].filter(Boolean).join(' · ')}</strong>
          <span className={s.path}>{displayPath(row.path)}</span>
          {row.value && <span className={s.path}>{row.value}</span>}
        </li>
      ))}
    </ul>}
    {pages > 1 && <div className="wrap">
      <B label={t('previousPage')} disabled={!page} onClick={() => go(page - 1)} />
      <span aria-live="polite">{page + 1} / {pages}</span>
      <B label={t('nextPage')} disabled={page + 1 === pages} onClick={() => go(page + 1)} />
    </div>}
    {preview ? (
      <div className="wrap">
        <B primary label={label('apply')} onClick={() => command({ type: 'libraryCheck', action: 'apply', id: report.id, change: preview })} />
        <B label={t('cancel')} onClick={() => { review(); go(0) }} />
      </div>
    ) : !report.blocked && (['filename', 'baseline', 'refresh'] as const).map((change) => {
      const count = report.items.filter((row) => row.change === change).length
      return count ? <div key={change} className="wrap">
        <B label={label('review') + ' · ' + label(change) + ' (' + count + ')'} onClick={() => { go(0); review(change) }} />
      </div> : null
    })}
  </>
}
