import { useRef, useState } from 'react'
import { GuideLink } from './Guide'
import { Delete20Regular } from '@fluentui/react-icons'
import { can, execute } from './commands'
import type { EditStripCommand, NormalizedPoint } from './bridge/generated/studio'
import { useUI, command, sheet, studioPrompt, current } from './store'
import { ranges, stripBatchModes, stripCounts } from './bridge/generated/spec'
import { at, Handles, type Edge } from './Geometry'
import { B, clamp, Pick, Sheet, Slider, Badge } from './design/Controls'
import { Thumbnail, useSize } from './Library'
import { templateText, t } from './i18n'
import s from './Sheets.module.css'
export function Split() {
  const ready = useUI((s) => !!current(s) && !!s.state.stripLayout && s.state.stripRevision !== undefined)
  return ready ? <Strip /> : null
}
function Strip() {
  const a = useUI(current)!
  const state = useUI((s) => s.state)
  const templates = state.filmStripTemplates
  const [selected, select] = useState(1)
  // The edge keeps its distance to the pointer.
  const [dragging, drag] = useState<{ edge: Edge; offset: number }>()
  const ref = useRef<SVGSVGElement>(null),
    [strip, size] = useSize<HTMLDivElement>()
  const params = state.stripLayout!
  const revision = state.stripRevision!
  const { frames, axis, targetCount, batchPerStrip, replacing, templateID: template } = params
  const automatic = state.stripAnalyses[a.id]
  const active = frames.find((f) => f.index === selected) ?? frames[0]
  const custom = templates.some((item) => item.id === template && !item.isBuiltIn)
  const suggestion = templates.find((item) => item.id === params.recommendedTemplateID && item.id !== template)
  const layout = (edit: Omit<EditStripCommand, 'revision'>) =>
    void command({ type: 'editStrip', revision, ...edit })
  function applyTemplate(id: string) {
    if (!id) return
    select(1)
    layout({ templateID: id })
  }
  const along = (edge: Edge, p: NormalizedPoint) => (edge === 'left' || edge === 'right' ? p.x : p.y)
  function move(edge: Edge, position: number) {
    if (active) layout({ edge, frame: active.index, position: clamp(position) })
  }
  function edge(key: Edge) {
    const r = active.crop
    return {
      value: { left: r.x, right: r.x + r.width, top: r.y + r.height, bottom: r.y }[key],
      range: [0, 1, 0.001] as const,
      change: (v: number) => move(key, v),
    }
  }
  function create() {
    void command({ type: 'split', revision: revision! })
    sheet()
  }
  const cancel = () => {
    void command({ type: 'split', revision, cancel: true })
    sheet()
  }
  const replacement = batchPerStrip ? t('split.batchAutoReplace') : t('replaceCount', replacing)
  const submit = () => {
    if (!params.canCommit) return
    if (replacing && !state.enabledCommands) studioPrompt(t('split.replace'), create, replacement)
    else create()
  }
  return (
    <Sheet
      width={1080}
      extra={<GuideLink topic="strips" />}
      title={t('inspector.frame.split')}
      close={cancel}
      onEnter={submit}
      footer={
        <>
          {replacing > 0 && (
            <span data-feature="split.replace" className="warn">
              {replacement}
            </span>
          )}
          {targetCount > 1 && (
            <span data-feature="split.batch">
              {t('split.batch')} × {targetCount}
            </span>
          )}
          <span className="grow" />
          <B data-feature="split.create" primary disabled={!params.canCommit} onClick={submit}>
            {batchPerStrip ? t('split.batchAutoCreate', targetCount) : t('split.create') + ' · ' + frames.length * targetCount}
          </B>
          <B label={t('cancel')} onClick={cancel} />
        </>
      }
    >
      <div className={s.split}>
        <div className={s.photo}>
          <div className="row">
            <span className="cut" data-tip={a.filename}>{a.filename}</span>
            <span data-feature="split.confidence" className="end">
              <Badge>
                {automatic
                  ? t('autoFrames', automatic.frames.length, Math.round(automatic.confidence * 100))
                  : t('manualHint')}
              </Badge>
            </span>
          </div>
          <div className={s.strip} ref={strip}>
            <Thumbnail a={a} original width={1600} />
            <svg
              ref={ref}
              viewBox="0 0 1 1"
              preserveAspectRatio="none"
              data-feature="split.drag"
              onPointerMove={(e) => {
                if (dragging) move(dragging.edge, along(dragging.edge, at(ref.current!, e.clientX, e.clientY)) + dragging.offset)
              }}
              onLostPointerCapture={() => drag(undefined)}
            >
              {frames.map(({ crop: c, index: number }) => (
                <rect
                  key={number}
                  x={c.x}
                  y={1 - c.y - c.height}
                  width={c.width}
                  height={c.height}
                  vectorEffect="non-scaling-stroke"
                  stroke={number === active.index ? 'var(--accent)' : 'white'}
                  strokeWidth={number === active.index ? 2.5 : 1}
                  fill={number === active.index ? 'transparent' : '#10151544'}
                  onPointerDown={() => select(number)}
                />
              ))}
              {active && (
                <Handles
                  rect={active.crop}
                  size={size}
                  start={(h, e) => {
                    ref.current!.setPointerCapture(e.pointerId)
                    const side = h as Edge
                    drag({ edge: side, offset: edge(side).value - along(side, at(ref.current!, e.clientX, e.clientY)) })
                  }}
                />
              )}
            </svg>
            {frames.map(({ crop: c, index: number }) => (
              <span
                key={number}
                data-active={number === active.index}
                style={{
                  position: 'absolute',
                  top: (1 - c.y - c.height) * 100 + '%',
                  left: c.x * 100 + '%',
                  pointerEvents: 'none',
                }}
              >
                <Badge>{number}</Badge>
              </span>
            ))}
          </div>
          <p>{t(batchPerStrip ? 'split.batchAutoEdit' : 'splitHint')}</p>
        </div>
        <div className="stack">
          {targetCount > 1 && (
            <Pick
              data-feature="split.batch-auto"
              options={stripBatchModes}
              value={batchPerStrip ? 'automaticPerStrip' : 'sharedLayout'}
              format={(mode) => t('split.' + mode)}
              change={(mode) => layout({ batchPerStrip: mode === 'automaticPerStrip' })}
            />
          )}
          {batchPerStrip && <p>{t('split.batchAutoHint')}</p>}
          <Pick
            data-feature="split.mode"
            options={automatic || batchPerStrip ? ['automatic', 'manual'] : ['manual']}
            value={params.automatic ? 'automatic' : 'manual'}
            change={(v) => layout({ automatic: v === 'automatic' })}
          />
          <Pick
            data-feature="split.templates"
            value={template ?? ''}
            options={['', ...templates.map((item) => item.id)]}
            format={(id) => {
              const item = templates.find((item) => item.id === id)
              return item ? templateText(item) : t('choose')
            }}
            change={applyTemplate}
          />
          {params.orientationWarning && <p className="warn">{t('split.orientationWarning')}</p>}
          <div className="row">
            <B
              data-feature="split.save"
              disabled={!active}
              onClick={() =>
                studioPrompt(
                  t('split.save'),
                  (name) => command({ type: 'template', action: 'save', name, revision }),
                  undefined,
                  '',
                )
              }
            />
            <B
              data-feature="split.delete"
              icon={<Delete20Regular />}
              disabled={!custom}
              onClick={() =>
                studioPrompt(t('split.delete'), () => {
                  void command({ type: 'template', action: 'delete', id: template })
                })
              }
            />
            <span className="grow" />
            <B
              data-feature="split.import-templates"
              disabled={!can('split.import-templates')}
              onClick={() => execute('split.import-templates')}
            >
              {t('split.import')}
            </B>
            <B
              data-feature="split.export-template"
              disabled={!can('split.export-template')}
              onClick={() => execute('split.export-template')}
            >
              {t('split.export')}
            </B>
          </div>
          {suggestion && (
            <div className={s.recommendation}>
              <span className="cut" data-tip={templateText(suggestion)}>
                {t('split.recommended', templateText(suggestion))}
              </span>
              <B data-feature="split.recommend-template" onClick={() => applyTemplate(suggestion.id)}>
                {t('split.apply')}
              </B>
            </div>
          )}
          <hr />
          <Pick
            data-feature="split.axis"
            value={axis}
            options={['horizontal', 'vertical'] as const}
            change={(axis) => layout({ axis })}
          />
          <Pick
            data-feature="split.count"
            value={String(params.count)}
            options={stripCounts.map(String)}
            format={String}
            change={(n) => layout({ count: +n })}
          />
          <Slider
            data-feature="split.leading"
            range={ranges.inset}
            value={params.leading}
            change={(leading) => layout({ leading })}
          />
          <Slider
            data-feature="split.trailing"
            range={ranges.inset}
            value={params.trailing}
            change={(trailing) => layout({ trailing })}
          />
          <Slider
            data-feature="split.cross"
            range={ranges.cross}
            value={params.cross}
            change={(cross) => layout({ cross })}
          />
          <Slider
            data-feature="split.gap"
            range={ranges.gap}
            value={params.gap}
            change={(gap) => layout({ gap })}
          />
          {active && (
            <>
              <hr />
              <Pick
                data-feature="split.select"
                value={String(active.index)}
                options={frames.map((f) => String(f.index))}
                format={String}
                change={(v) => select(+v)}
              />
              <Slider data-feature="split.left" {...edge('left')} />
              <Slider data-feature="split.top" {...edge('top')} />
              <Slider data-feature="split.right" {...edge('right')} />
              <Slider data-feature="split.bottom" {...edge('bottom')} />
            </>
          )}
        </div>
      </div>
    </Sheet>
  )
}
