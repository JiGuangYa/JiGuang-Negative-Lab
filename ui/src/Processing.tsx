import { useState, type KeyboardEvent, type ReactNode } from 'react'
import { ArrowRepeatAll20Regular, ChevronRight12Regular } from '@fluentui/react-icons'
import { B, EditableCombo } from './design/Controls'
import { colourProcesses, processingFields } from './bridge/generated/spec'
import type { FilmRoll, ProcessingField } from './bridge/generated/studio'
import { t } from './i18n'
import { command, isActive, useUI } from './store'
import { locked } from './FrameLog'
import s from './Processing.module.css'

/** Earlier entries, the most frequent first. */
function entries(rolls: FilmRoll[], field: ProcessingField) {
  if (field !== 'process' && field !== 'developer' && field !== 'lab') return []
  const usual = field === 'process' ? [...colourProcesses, t('processing.process.blackAndWhite')] : []
  const uses = new Map<string, number>(usual.map((entry) => [entry, 1]))
  for (const { processing } of rolls.filter(isActive)) {
    const entry = processing?.[field]
    if (entry) uses.set(entry, (uses.get(entry) ?? 0) + 1)
  }
  return [...uses].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).map(([entry]) => entry)
}

function Entry({ roll, field, edited }: { roll: FilmRoll; field: ProcessingField; edited: () => void }) {
  const rolls = useUI((s) => s.state.rolls)
  const [draft, setDraft] = useState<string>()
  const saved = roll.processing?.[field] ?? ''
  const commit = (text = draft) => {
    setDraft(undefined)
    if (text === undefined || text === saved) return
    edited()
    void command({ type: 'processing', action: 'set', rollID: roll.id, field, text })
  }
  const label = t('processing.' + field)
  return (
    <label className={s[field]}>
      <small className="cut">{label}</small>
      <EditableCombo
        data-feature="inspector.info.processing-entries"
        label={label}
        placeholder={t('processing.' + field + '.example')}
        maxLength={120}
        options={entries(rolls, field)}
        value={draft ?? saved}
        change={setDraft}
        choose={commit}
        input={{
          name: field,
          onBlur: () => commit(),
          onKeyDown: (e: KeyboardEvent<HTMLInputElement>) => {
            if (e.nativeEvent.isComposing) return
            if (e.key === 'Enter') {
              e.preventDefault()
              e.currentTarget.blur()
            } else if (e.key === 'Escape' && draft !== undefined) {
              e.preventDefault()
              e.stopPropagation()
              setDraft(undefined)
            }
          },
        }}
      />
    </label>
  )
}

/** How the film was developed and where its negatives are kept. Folded until
 * there is something to show. */
export function Processing({ roll, group: Group }: {
  roll: FilmRoll
  group: (props: { title: ReactNode; children: ReactNode }) => ReactNode
}) {
  const [chosen, setOpen] = useState<boolean>()
  const disabled = useUI(locked),
    source = useUI((s) => s.state.processingSource)
  const open = chosen ?? !!roll.processing
  return (
    <Group
      title={
        <button type="button" className={s.fold} data-feature="inspector.info.processing" aria-expanded={open} onClick={() => setOpen(!open)}>
          {t('inspector.info.processing')}
          <ChevronRight12Regular aria-hidden />
        </button>
      }
    >
      {open && (
        <fieldset disabled={disabled} aria-label={t('inspector.info.processing')} className={s.entries}>
          {processingFields.map((field) => (
            // Clearing the last entry must not fold the section under the pointer.
            <Entry key={field} roll={roll} field={field} edited={() => setOpen(true)} />
          ))}
          <B
            data-feature="inspector.info.repeat-processing"
            icon={<ArrowRepeatAll20Regular />}
            title={source ? t('processing.repeatHelp', source) : t('processing.repeatNone')}
            disabled={!source}
            onClick={() => {
              setOpen(true)
              void command({ type: 'processing', action: 'repeat', rollID: roll.id })
            }}
          >
            {t('inspector.info.repeat-processing')}
          </B>
        </fieldset>
      )}
    </Group>
  )
}
