import { useEffect, useRef, useState } from 'react'
import { client, command, useUI } from './store'
import { t } from './i18n'
import { shownValue } from './film'
import { B } from './design/Controls'
import { upload } from './bridge/client'
import { useSize } from './Library'
import type { FilmAsset, TestStripCell, TestStripPage, TestStripState, TestStripStep } from './bridge/generated/studio'
import { CastBadge, CastLayer } from './CastBadge'
import s from './TestStrip.module.css'

const gap = 8
const digits = { exposure: 2, contrast: 2, temperature: 0, tint: 0 }
const axes = { color: ['temperature', 'tint'], tone: ['exposure', 'contrast'] } as const
const signed = (value: number, places: number) => {
  const text = Math.abs(value).toFixed(places)
  return (+text === 0 ? '' : value > 0 ? '+' : '−') + text
}
const strip = (values: Omit<Parameters<typeof command>[0] & { type: 'testStrip' }, 'type'>) =>
  command({ type: 'testStrip', ...values })

/** The photo nine times, each a step further, in place of the preview. */
export function TestStrip({ a, state }: { a: FilmAsset; state: TestStripState }) {
  const [ref, size] = useSize<HTMLDivElement>(),
    grid = useRef<HTMLDivElement>(null),
    width = useUI((s) => s.state.picture?.width ?? s.state.metadata[a.id].pixelWidth),
    height = useUI((s) => s.state.picture?.height ?? s.state.metadata[a.id].pixelHeight),
    mono = !!a.adjustments.monochrome?.isEnabled,
    cast = useUI((s) => !!s.state.castView)
  const scale = Math.max(0.001, Math.min((size.width - 28 - 2 * gap) / 3 / width, (size.height - 128 - 2 * gap) / 3 / height))
  // The focus follows the arrow keys, wherever they were pressed.
  useEffect(() => {
    grid.current?.querySelectorAll('button')[state.focus]?.focus({ preventScroll: true })
  }, [state.focus, state.values, state.page, state.step])
  const reason = !state.pages.includes('tone') ? 'testStrip.tonePaused'
    : !state.pages.includes('color') ? (mono ? 'testStrip.monoOnly' : 'testStrip.whitePaused') : undefined
  return (
    <div className={s.stage} ref={ref} data-feature="edit.test-strip" role="group" aria-label={t('testStrip.title')}>
      <div className={s.grid} ref={grid} style={{ gridTemplateColumns: `repeat(3, ${width * scale}px)`, gridAutoRows: height * scale }}>
        {state.cells.map((cell, index) => (
          <Cell key={index} a={a} cell={cell} index={index} page={state.page} focused={state.focus === index} />
        ))}
      </div>
      <div className={'floating ' + s.bar}>
        <Choice<TestStripPage> label="testStrip.page" value={state.page} options={['color', 'tone']} allowed={state.pages}
          reason={reason} change={(page) => strip({ action: 'page', page })} />
        <Choice<TestStripStep> label="testStrip.step" value={state.step} options={['small', 'medium', 'large']}
          change={(step) => strip({ action: 'step', step })} />
        <B label={t('cancel')} data-tip={t('testStrip.cancel') + ' (Esc)'} onClick={() => strip({ action: 'close' })} />
        <B primary label={t('done')} data-tip={t('testStrip.finish')} onClick={() => strip({ action: 'finish' })} />
      </div>
      <div className={s.head}>
        {cast && <CastBadge />}
        <small className={'floating ' + s.hint}>{t('testStrip.hint')}</small>
      </div>
    </div>
  )
}
function Choice<T extends string>(p: {
  label: string
  value: T
  options: readonly T[]
  allowed?: readonly T[]
  reason?: string
  change: (value: T) => void
}) {
  return (
    <div className={s.choice} role="radiogroup" aria-label={t(p.label)} data-tip={p.reason ? t(p.reason) : t(p.label)}>
      {p.options.map((option) => (
        <button key={option} type="button" role="radio" aria-checked={option === p.value}
          disabled={p.allowed && !p.allowed.includes(option)} onClick={() => p.change(option)}>
          {t('testStrip.' + option)}
        </button>
      ))}
    </div>
  )
}
function Cell({ a, cell, index, page, focused }: {
  a: FilmAsset
  cell: TestStripCell
  index: number
  page: TestStripPage
  focused: boolean
}) {
  const canvas = useRef<HTMLCanvasElement>(null),
    { values, isAvailable } = cell,
    key = Object.values(values).join(),
    [shown, show] = useState<string>(),
    [failed, fail] = useState<string>(),
    renderRevision = useUI((s) => s.state.renderRevisions[a.id])
  useEffect(() => {
    if (!isAvailable) return
    return client.preview(
      { assetID: a.id, renderRevision, original: false, purpose: 'cell' + index, maxDimension: 720, strip: values },
      (header, buffer) => {
        upload(canvas.current!, header, buffer)
        show(key)
      },
      () => fail(key),
    )
  }, [a.id, renderRevision, key, isAvailable, index])
  const now = index === 4,
    names = axes[page].map((id) => t('inspector.develop.' + id) + ' ' + signed(shownValue(id, values[id]), digits[id])),
    numbers = axes[page].map((id) => signed(shownValue(id, values[id]), digits[id])).join('  ')
  return (
    <button
      type="button"
      className={s.cell}
      data-now={now || undefined}
      data-focused={focused || undefined}
      data-ready={shown === key || undefined}
      tabIndex={focused ? 0 : -1}
      aria-disabled={!isAvailable}
      aria-label={names.join(', ') + (now ? ', ' + t('testStrip.now') : '') + (isAvailable ? '' : ', ' + t('testStrip.end'))}
      onFocus={() => !focused && strip({ action: 'focus', index })}
      onClick={(e) => {
        // The keyboard finishes on the middle one; a click there is harmless.
        if (now && e.detail === 0) void strip({ action: 'finish' })
        else if (isAvailable) void strip({ action: 'take', index })
      }}
    >
      {/* A picture of another setting must not stay under these numbers. */}
      <canvas ref={canvas} hidden={!isAvailable || shown !== key} />
      <CastLayer source={canvas} version={isAvailable && shown === key && key} />
      {!isAvailable ? <span className={s.empty}>{t('testStrip.end')}</span>
        : failed === key ? <span className={s.empty}>{t('testStrip.failed')}</span>
        : shown !== key && <progress className={s.wait} aria-hidden />}
      {isAvailable && <span className={'floating ' + s.numbers}>{now && t('testStrip.now') + '  '}{numbers}</span>}
    </button>
  )
}
