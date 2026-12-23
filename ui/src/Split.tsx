import { useRef, useState } from 'react'
import { Delete20Regular } from '@fluentui/react-icons'
import { can, execute } from './commands'
import type { EditStripCommand, NormalizedPoint } from './bridge/generated/studio'
import { useUI, command, sheet, studioPrompt, current } from './store'
import { ranges, stripCounts } from './bridge/generated/spec'
import { at, Handles, type Edge } from './Geometry'
import { B, Pick, Sheet, Slider, Badge } from './design/Controls'
import { Thumbnail } from './Library'
import { templateText, t } from './i18n'
import s from './Sheets.module.css'
export function Split() {
  const a = useUI(current)!
  const state = useUI((s) => s.state)
  const templates = state.filmStripTemplates
  const [selected, select] = useState(1)
  const [dragging, drag] = useState<Edge>()
  const ref = useRef<SVGSVGElement>(null)
  const params = state.stripLayout
  const revision = state.stripRevision
  if (!params || revision === undefined || !a) return null
  const { frames, axis, targetCount, replacing, templateID: template } = params
  const automatic = state.stripAnalyses[a.id]
  const active = frames.find((f) => f.index === selected) ?? frames[0]
  const r = active.crop
  const vertical = axis === 'vertical'
  const custom = templates.some((item) => item.id === template && !item.isBuiltIn)
  const suggestion = templates.find((item) => item.id === params.recommendedTemplateID && item.id !== template)
  const layout = (edit: Omit<EditStripCommand, 'revision'>) =>
    void command({ type: 'editStrip', revision, ...edit })
  function applyTemplate(id: string) {
    if (!id) return
    select(1)
    layout({ templateID: id })
  }
  function move(edge: Edge, p: NormalizedPoint) {
    layout({ edge, frame: active.index, position: edge === 'left' || edge === 'right' ? p.x : p.y })
  }
  function edge(key: Edge) {
    return {
      value: { left: r.x, right: r.x + r.width, top: r.y + r.height, bottom: r.y }[key],
      range: [0, 1, 0.001] as const,
      change: (v: number) => move(key, { x: v, y: v }),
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
  const submit = () => {
    if (!params.canCommit) return
    if (replacing && !state.enabledCommands) studioPrompt(t('split.replace'), create, t('replaceCount', replacing))
    else create()
  }
  return (
    <Sheet
      width={1080}
      title={t('inspector.frame.split')}
      close={cancel}
      onEnter={submit}
      footer={
        <>
          {replacing > 0 && (
            <span data-feature="split.replace" className="warn">
              {t('replaceCount', replacing)}
            </span>
          )}
          {targetCount > 1 && (
            <span data-feature="split.batch">
              {t('split.batch')} × {targetCount}
            </span>
          )}
          <span className="grow" />
          <B data-feature="split.create" primary disabled={!params.canCommit} onClick={submit}>
            {t('split.create')} · {frames.length * targetCount}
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
          <div className={s.strip}>
            <Thumbnail a={a} original width={1600} />
            <svg
              ref={ref}
              viewBox="0 0 1 1"
              preserveAspectRatio="none"
              data-feature="split.drag"
              onPointerMove={(e) => {
                if (dragging) move(dragging, at(ref.current!, e.clientX, e.clientY))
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
              <Handles
                rect={r}
                unit={vertical ? 0.015 : 0.006}
                start={(h, e) => {
                  ref.current!.setPointerCapture(e.pointerId)
                  drag(h as Edge)
                }}
              />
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
          <p>{t('splitHint')}</p>
        </div>
        <div className="stack">
          <Pick
            data-feature="split.mode"
            options={automatic ? ['automatic', 'manual'] : ['manual']}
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
        </div>
      </div>
    </Sheet>
  )
}
