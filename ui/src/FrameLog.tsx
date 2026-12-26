import { useRef, useState, type KeyboardEvent, type ReactNode } from 'react'
import { ArrowDownload20Regular, CheckmarkCircle20Filled, Warning20Filled } from '@fluentui/react-icons'
import { B, Check, Sheet } from './design/Controls'
import { Thumbnail } from './Library'
import { recordFields } from './bridge/generated/spec'
import type { FrameLogCommand, FrameLogState, FrameRecordField } from './bridge/generated/studio'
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
  return log ? <Table log={log} /> : null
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
          <B data-feature="record.import" disabled={disabled} title={t('record.importHelp')} onClick={() => void run('import')} />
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
        <div ref={grid} role="table" aria-label={t('record.table')} className={s.table}>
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
