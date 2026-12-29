import { useRef, useState, type KeyboardEvent, type ReactNode } from 'react'
import { ArrowDownload20Regular, CheckmarkCircle20Filled, Warning20Filled } from '@fluentui/react-icons'
import { B, Check, Sheet } from './design/Controls'
import { Thumbnail } from './Library'
import { recordFields } from './bridge/generated/spec'
import type { FrameImportPreview, FrameLogCommand, FrameLogState, FrameRecordField } from './bridge/generated/studio'
import { studioText, t } from './i18n'
import { command, sheet, useAssets, useUI, type UI } from './store'
import s from './FrameLog.module.css'

const run = (action: FrameLogCommand['action'], values: Partial<FrameLogCommand> = {}) =>
  command({ type: 'frameLog', action, ...values })

export const locked = ({ state }: UI) =>
  !!state.batch ||
  state.selectedSection === 'trash' ||
  ['locked', 'damaged', 'readonly'].includes(state.protection ?? '')

/** The exposure notes of a roll, filled in like a spreadsheet: Enter goes
 * down, Tab to the right, Ctrl+D repeats a note on the frames below. */
export function FrameLog() {
  const log = useUI((s) => s.state.frameLog)
  if (!log) return null
  if (log.isReading) return (
    <Sheet title={t('record.reading')} close={cancelImport} footer={<B label={t('cancel')} onClick={cancelImport} />}>
      <progress aria-label={t('record.reading')} />
    </Sheet>
  )
  return log.preview ? <Review preview={log.preview} /> : <Table log={log} />
}

const cancelImport = () => void run('cancelImport')

function Review({ preview: p }: { preview: FrameImportPreview }) {
  const [draft, setDraft] = useState(String(p.offset ?? 0))
  const disabled = useUI(locked)
  const gps = p.offset !== undefined
  const valid = /^[+-]?\d+$/.test(draft) && Math.abs(Number(draft)) <= p.offsetLimit
  const pending = gps && (!valid || Number(draft) !== p.offset)
  const refresh = () => {
    if (valid && pending) void run('reviewImport', { offset: Number(draft) })
  }
  return (
    <Sheet
      title={t('record.review') + ' · ' + p.filename}
      width={960}
      close={cancelImport}
      footer={
        <>
          <span className="grow" role="status">{t('record.changes', p.changed, p.filled, p.replaced)}</span>
          <B
            primary label={t('record.apply')} disabled={disabled || pending || !p.changed}
            title={disabled ? t('record.readOnly') : pending ? t('record.refresh') : !p.changed ? t('record.nothing') : undefined}
            onClick={() => void run('applyImport', { id: p.id })}
          />
          <B label={t('cancel')} onClick={cancelImport} />
        </>
      }
    >
      <div className={s.review}>
        {gps && <span>{t('record.rule')}</span>}
        <div className={'row ' + s.tools}>
          {gps && (
            <>
              <label className="row">
                {t('record.offset')}
                <input
                  type="number" min={-p.offsetLimit} max={p.offsetLimit} value={draft}
                  aria-invalid={!valid} aria-describedby="offset-help"
                  onChange={(e) => setDraft(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' && !e.nativeEvent.isComposing) {
                      e.preventDefault()
                      refresh()
                    }
                  }}
                />
              </label>
              <B label={t('record.refresh')} disabled={!pending || !valid} onClick={refresh} />
              <small id="offset-help">{t('record.offsetHelp')}</small>
            </>
          )}
          <Check
            box label={t('record.overwrite')} value={p.overwrite} disabled={pending}
            change={(overwrite) => void run('reviewImport', { overwrite })}
          />
        </div>
        <ul aria-label={t('record.review')} className={s.matches}>
          {p.matches.map((match) => (
            <li key={match.id}>
              <label>
                <input
                  type="checkbox" checked={match.selected} disabled={pending || !match.enabled}
                  onChange={() => void run('reviewImport', { id: match.id })}
                />
                <span>
                  <strong>№ {match.number} · <bdi>{match.filename}</bdi></strong>
                  {match.sourceTime && <small>{match.wallTime} ← {match.sourceTime}</small>}
                </span>
                <span>
                  {match.changes.map(({ field, before, after }) => (
                    <span key={field}>
                      {t('record.' + field)}　<bdi>{before || t('record.blank')}</bdi> → <bdi>{after}</bdi>
                      {(!match.selected || (before && !p.overwrite)) && <small> · {t('record.kept')}</small>}
                    </span>
                  ))}
                </span>
              </label>
            </li>
          ))}
        </ul>
        {disabled ? <span>{t('record.readOnly')}</span> : !p.changed && <span>{t('record.nothing')}</span>}
        <small role="status">{t('record.skips', p.missing, p.unmatched, p.ambiguous, p.locked, p.excluded, p.unchanged, p.invalid)}</small>
      </div>
    </Sheet>
  )
}

function Table({ log }: { log: FrameLogState }) {
  const roll = useUI((s) => s.state.rolls.find((r) => r.id === log.rollID)),
    assets = useAssets(),
    disabled = useUI(locked),
    grid = useRef<HTMLDivElement>(null)
  // Buttons take the focus, but still act on the cell in use.
  const [current, setCurrent] = useState<{ id: string; field: FrameRecordField }>()
  const [day, setDay] = useState('')
  const close = () => {
    void run('close')
    sheet()
  }
  const fill = () => current && void run('fill', current)
  const move = (id: string, field: string, step: number) => {
    const next = log.rows[log.rows.findIndex((r) => r.id === id) + step]
    if (next) grid.current?.querySelector<HTMLInputElement>(`[data-cell="${next.id}.${field}"]`)?.focus()
  }
  const { start, isDescending } = log.numbering
  const number = (values: Partial<typeof log.numbering>) =>
    void run('number', { numbering: { start, isDescending, ...values } })
  return (
    <Sheet
      title={t('record.table') + (roll ? ' · ' + roll.name : '')}
      width={1080}
      close={close}
      footer={
        <>
          <B data-feature="record.import" disabled={disabled} title={t(disabled ? 'record.readOnly' : 'record.importHelp')} onClick={() => void run('import')} />
          <B data-feature="record.export" onClick={() => void run('export')} />
          <span data-feature="record.notice" role="status" className={'row grow ' + s.notice}>
            {log.notice && (
              <>
                {log.isWarning ? <Warning20Filled className="warning" /> : <CheckmarkCircle20Filled className="good" />}
                <span>{studioText(log.notice)}</span>
              </>
            )}
          </span>
          <B primary label={t('done')} onClick={close} />
        </>
      }
    >
      <fieldset disabled={disabled} data-feature="record.table" className={s.log}>
        <div className={'row ' + s.tools}>
          <div className="row" data-feature="record.numbering">
            <label className="row">
              {t('record.start')}
              <input
                type="number"
                min={0}
                max={999}
                value={start}
                onChange={(e) => e.target.value && number({ start: +e.target.value })}
              />
            </label>
            <Check
              label={t('record.descending')}
              title={t('record.descendingHelp')}
              value={isDescending}
              change={(isDescending) => number({ isDescending })}
            />
            <B label={t('record.numbering')} onClick={() => number({})} />
          </div>
          <span className="grow" />
          <div className="row" data-feature="record.fill-dates" data-tip={t('record.fillDatesHelp')}>
            <input
              type="text" aria-label={t('record.date')} placeholder="2026-10-03"
              value={day} onChange={(e) => setDay(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && day) {
                  e.preventDefault()
                  void run('fillDates', { text: day })
                }
              }}
            />
            <B label={t('record.fill-dates')} disabled={!day} onClick={() => void run('fillDates', { text: day })} />
          </div>
          <B
            data-feature="record.fill"
            icon={<ArrowDownload20Regular />}
            title={t('record.fillHelp')}
            disabled={!current}
            onClick={fill}
          >
            {t('record.fill')}
          </B>
        </div>
        <div
          ref={grid} role="table" aria-label={t('record.table')} className={s.table}
          data-feature="record.gpx" aria-description={t('record.gpx')}
          onDragOver={(e) => {
            if (!e.dataTransfer.types.includes('Files')) return
            e.preventDefault()
            e.dataTransfer.dropEffect = disabled ? 'none' : 'copy'
          }}
          onDrop={(e) => {
            e.preventDefault()
            if (disabled || window.chrome?.webview) return
            const paths = [...e.dataTransfer.files].map((file) => file.name)
            if (!paths.some((path) => /\.(csv|tsv|txt|gpx)$/i.test(path))) return
            if (document.activeElement instanceof HTMLInputElement) document.activeElement.blur()
            void command({ type: 'import', paths })
          }}
        >
          <div role="row" className={s.head}>
            <span role="columnheader" />
            {recordFields.map((field) => (
              <span key={field} role="columnheader">{t('record.' + field)}</span>
            ))}
          </div>
          {log.rows.map((row) => (
            <div key={row.id} role="row" className={s.row} aria-current={current?.id === row.id || undefined}>
              <button
                className={s.photo}
                data-tip={row.filename}
                aria-label={row.filename}
                tabIndex={-1}
                onClick={() => void command({ type: 'select', id: row.id, mode: 'single' })}
              >
                {assets.get(row.id) && <Thumbnail a={assets.get(row.id)!} slot="log" width={120} />}
              </button>
              {recordFields.map((field, index) => (
                <span key={field} role="cell">
                  <Input
                    field={field}
                    saved={row.values[index]}
                    label={t('record.' + field) + ' ' + row.position}
                    cell={row.id + '.' + field}
                    focus={() => setCurrent({ id: row.id, field })}
                    commit={(text) => void run('set', { id: row.id, field, text })}
                    onKey={(e) => {
                      const step = { Enter: e.shiftKey ? -1 : 1, ArrowDown: 1, ArrowUp: -1 }[e.key]
                      if (step) {
                        e.preventDefault()
                        move(row.id, field, step)
                      } else if (e.key.toLowerCase() === 'd' && e.ctrlKey) {
                        e.preventDefault()
                        // Leaving the cell for a moment writes its text first.
                        const input = e.currentTarget
                        input.blur()
                        void run('fill', { id: row.id, field })
                        input.focus()
                      }
                    }}
                  />
                </span>
              ))}
            </div>
          ))}
        </div>
      </fieldset>
    </Sheet>
  )
}

function Input({ field, saved, label, cell, focus, commit, onKey, multiline = false }: {
  field: FrameRecordField
  saved: string
  label?: string
  cell?: string
  focus?: () => void
  commit: (text: string) => void
  onKey?: (e: KeyboardEvent<HTMLInputElement | HTMLTextAreaElement>) => void
  multiline?: boolean
}) {
  const [draft, setDraft] = useState<string>()
  const props = {
    name: 'record.' + field,
    'aria-label': label,
    'data-cell': cell,
    'data-tip': label && saved.length > 14 ? saved : undefined,
    placeholder: label ? undefined : t('record.' + field + '.example'),
    value: draft ?? saved,
    onFocus: focus,
    onChange: (e: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => setDraft(e.target.value),
    onBlur: () => {
      if (draft !== undefined && draft !== saved) commit(draft)
      setDraft(undefined)
    },
    onKeyDown: (e: KeyboardEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      if (e.nativeEvent.isComposing) return
      if (e.key === 'Escape' && draft !== undefined) {
        e.preventDefault()
        e.stopPropagation()
        setDraft(undefined)
      } else if (onKey) onKey(e)
      else if (e.key === 'Enter' && !e.shiftKey) {
        e.preventDefault()
        e.currentTarget.blur()
      }
    },
  }
  return multiline ? <textarea rows={2} {...props} /> : <input type="text" {...props} />
}

/** The notes of the photo in the Info tab. */
export function Record({ group: Group }: {
  group: (props: { title: string; panel?: string; extra?: ReactNode; children: ReactNode }) => ReactNode
}) {
  const record = useUI((s) => s.state.record),
    id = useUI((s) => s.state.selectedAssetID),
    count = useUI((s) => s.state.selectedAssetIDs.length),
    disabled = useUI(locked)
  if (!record || !id) return null
  const field = (name: FrameRecordField, multiline = false) => (
    <label key={name} className={s[name]}>
      <small>{t('record.' + name)}</small>
      <Input
        // The text belongs to the photo it was typed for.
        key={id}
        field={name}
        saved={record.values[recordFields.indexOf(name)]}
        multiline={multiline}
        commit={(text) => void run('set', { field: name, text, id: count > 1 ? undefined : id })}
      />
    </label>
  )
  return (
    <Group
      panel="record" title="record.photo"
      extra={
        <>
          {record.exposureValue && (
            <small data-feature="record.ev" data-tip={t('record.evHelp')}>{record.exposureValue}</small>
          )}
          <B data-feature="record.open" onClick={() => void run('open')} />
        </>
      }
    >
      {count > 1 && <small>{t('record.selection')}</small>}
      <fieldset disabled={disabled} data-feature="record.photo" aria-label={t('record.photo')} className={s.record}>
        {field('number')}
        {field('date')}
        {field('aperture')}
        {field('shutter')}
        {field('lens')}
        {field('place')}
        {field('note', true)}
      </fieldset>
    </Group>
  )
}
