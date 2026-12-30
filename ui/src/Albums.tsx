import { useRef, useState } from 'react'
import {
  Add20Regular,
  Delete20Regular,
  ImageMultiple20Regular,
} from '@fluentui/react-icons'
import { B, EditableCombo, Pick, Sheet } from './design/Controls'
import { albumFields, albumLimits, labels } from './bridge/generated/spec'
import type { AlbumDraftState, SmartAlbum, SmartAlbumComparison, SmartAlbumField, SmartAlbumRule } from './bridge/generated/studio'
import { albumField, needsValue } from './bridge/helpers'
import { t } from './i18n'
import { albumEditRefusal } from './commands'
import { command, sheet, useUI } from './store'
import s from './Albums.module.css'

const isDay = (field: SmartAlbumField) => field === 'date' || field === 'developed' || field === 'imported'
const relation = (field: SmartAlbumField, comparison: SmartAlbumComparison) =>
  t('album.is.' + (isDay(field) && comparison === 'equals' ? 'on' : comparison))
const choice = (field: SmartAlbumField, value: string) =>
  field === 'rating' ? (value === '0' ? '0' : '★'.repeat(+value)) : field === 'push' ? value : t(field === 'state' ? 'album.state.' + value : labels[+value])

/** The rules in words: the name an album gets if none was typed. */
export const summary = ({ matchesAll, rules }: SmartAlbum) =>
  rules
    .filter((r) => !needsValue(r) || r.value.trim())
    .slice(0, 3)
    .map(({ field, comparison, value }) => {
      const words = relation(field, comparison)
      const bound = { atLeast: '≥ ', atMost: '≤ ' }[comparison as string] ?? ''
      if (field === 'favorite') return comparison === 'equals' ? t('album.field.favorite') : words + ' ' + t('album.field.favorite')
      if (!needsValue({ field, comparison })) return t('album.field.' + field) + ' ' + words
      if (field === 'rating') return bound + choice(field, value)
      if (field === 'push') return t('album.field.push') + ' ' + bound + value
      if (field === 'iso') return 'ISO ' + bound + value
      const text = albumField(field).choices.length ? choice(field, value) : value.trim()
      return comparison === 'equals' || comparison === 'contains' ? text : words + ' ' + text
    })
    .join(matchesAll ? ' · ' : ' / ')

/** The rules of a smart album. Studio counts the photos while they change. */
export function Album() {
  const draft = useUI((s) => s.state.albumDraft)
  return draft ? <Editor draft={draft} /> : null
}

function Editor({ draft }: { draft: AlbumDraftState }) {
  const refusal = useUI(albumEditRefusal)
  // Typing is quicker than the answers of the host.
  const latest = useRef(draft.album),
    pending = useRef(0)
  if (!pending.current) latest.current = draft.album
  const [name, setName] = useState(draft.album.name)
  const change = (values: Partial<SmartAlbum>) => {
    latest.current = { ...latest.current, ...values }
    pending.current++
    void command({ type: 'album', action: 'change', album: latest.current }).finally(() => pending.current--)
  }
  const edit = (id: string, values: Partial<SmartAlbumRule>) =>
    change({ rules: latest.current.rules.map((r) => (r.id === id ? { ...r, ...values } : r)) })
  const close = () => {
    void command({ type: 'album', action: 'cancel' })
    sheet()
  }
  const save = () => {
    if (draft.canSave) void command({ type: 'album', action: 'save', name: summary(latest.current).slice(0, albumLimits.name) })
  }
  const { rules, matchesAll } = draft.album
  return (
    <Sheet
      title={t(draft.isNew ? 'album.new' : 'album.edit')}
      width={680}
      close={close}
      onEnter={save}
      footer={
        <>
          <span data-feature="album.count" role="status" className="row grow">
            <ImageMultiple20Regular />
            {refusal ?? (draft.canSave ? t(draft.count === 1 ? 'album.one' : 'album.matches', draft.count) : t('album.incomplete'))}
          </span>
          <B primary data-feature="album.save" disabled={!draft.canSave} onClick={save} />
          <B label={t('cancel')} onClick={close} />
        </>
      }
    >
      <div className={s.album}>
        <label>
          <small>{t('album.name')}</small>
          <input
            type="text"
            data-feature="album.name"
            maxLength={albumLimits.name}
            placeholder={summary(draft.album) || t('smartAlbum')}
            value={name}
            onChange={(e) => {
              setName(e.target.value)
              change({ name: e.target.value })
            }}
          />
        </label>
        <Pick
          data-feature="album.match"
          options={['all', 'any'] as const}
          format={(v) => t('album.match.' + v)}
          value={matchesAll ? 'all' : 'any'}
          change={(v) => change({ matchesAll: v === 'all' })}
        />
        <div data-feature="album.rules" role="list" aria-label={t('album.rules')} className={s.rules}>
          {rules.map((rule) => (
            <div key={rule.id} role="listitem" className={s.rule}>
              <Pick
                compact
                label={t('album.what')}
                options={albumFields.map((f) => f.id)}
                format={(f) => t('album.field.' + f)}
                value={rule.field}
                change={(field) => edit(rule.id, { field })}
              />
              <Pick
                compact
                label={t('album.how')}
                options={albumField(rule.field).comparisons}
                format={(c) => relation(rule.field, c)}
                value={rule.comparison}
                change={(comparison) => edit(rule.id, { comparison })}
              />
              <Value
                key={rule.field + (rule.comparison === 'within')}
                rule={rule}
                suggestions={draft.suggestions[rule.field]}
                change={(value) => edit(rule.id, { value })}
              />
              <B
                label={t('album.remove')}
                icon={<Delete20Regular />}
                disabled={rules.length < 2}
                onClick={() => change({ rules: latest.current.rules.filter((r) => r.id !== rule.id) })}
              />
            </div>
          ))}
        </div>
        <B
          data-feature="album.add"
          icon={<Add20Regular />}
          disabled={rules.length >= albumLimits.rules}
          onClick={() =>
            change({
              rules: [...latest.current.rules, { id: crypto.randomUUID().toUpperCase(), field: 'stock', comparison: 'contains', value: '' }],
            })
          }
        >
          {t('album.add')}
        </B>
        {!!draft.leftOut.length && (
          <small data-feature="album.left-out" role="note">{t('album.left-out', draft.leftOut.join(t('listSeparator')))}</small>
        )}
      </div>
    </Sheet>
  )
}

function Value({ rule, suggestions = [], change }: {
  rule: SmartAlbumRule
  suggestions?: string[]
  change: (value: string) => void
}) {
  const { field, comparison } = rule,
    { choices } = albumField(field)
  const [text, setText] = useState(rule.value)
  const write = (value: string) => {
    setText(value)
    change(value)
  }
  if (!needsValue(rule)) return <span />
  if (choices.length)
    return (
      <Pick compact label={t('album.value')} options={choices} format={(v) => choice(field, v)} value={rule.value} change={change} />
    )
  const days = field === 'imported' && comparison === 'within'
  return (
    <span className={s.value}>
      {days || field === 'iso' ? (
        <input type="number" min={1} aria-label={t('album.value')} value={text} onChange={(e) => write(e.target.value)} />
      ) : (
        <EditableCombo
          data-feature="album.suggest"
          label={t('album.value')}
          maxLength={albumLimits.value}
          placeholder={t(isDay(field) ? 'album.dateExample' : 'album.textExample')}
          options={suggestions}
          value={text}
          change={write}
        />
      )}
      {days && <span>{t('album.days')}</span>}
    </span>
  )
}
