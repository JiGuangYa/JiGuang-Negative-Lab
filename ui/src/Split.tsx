import { useRef, useState } from 'react'
import type { FilmStripFrame, FilmStripTemplate, NormalizedPoint } from './bridge/generated/studio'
import { get, useUI, command, sheet, studioPrompt, current } from './store'
import { equalFrames } from './bridge/helpers'
import { ranges } from './bridge/generated/spec'
import { at, Handles, resized, type Edge } from './Geometry'
import { B, Pick, Sheet, Slider, clamp, Badge } from './design/Controls'
import { Thumbnail } from './Library'
import { studioText, t } from './i18n'
import s from './Sheets.module.css'
export function moveEdge(frames: FilmStripFrame[], index: number, edge: Edge, v: number, vertical: boolean) {
  const before = frames[index - 1]?.crop,
    after = frames[index + 1]?.crop
  const pos = clamp(
    v,
    ...(vertical
      ? ([
          edge === 'bottom' && after ? after.y + after.height + 0.001 : 0,
          edge === 'top' && before ? before.y - 0.001 : 1,
        ] as const)
      : ([
          edge === 'left' && before ? before.x + before.width + 0.001 : 0,
          edge === 'right' && after ? after.x - 0.001 : 1,
        ] as const)),
  )
  return frames.map((f, i) =>
    i !== index ? f : { ...f, crop: resized(f.crop, edge, { x: pos, y: pos }, { x: 0, y: 0 }, 0, 0.02) },
  )
}
export function Split() {
  const a = useUI(current)!,
    templates = useUI((s) => s.state.filmStripTemplates),
    state = get()
  const ids = state.state.selectedAssetIDs.filter(
    (id) => !state.assets.get(id)?.sourceAssetID && !state.state.missingOriginals.includes(id),
  )
  const replacing = [...state.assets.values()].filter((a) => ids.includes(a.sourceAssetID ?? '')).length
  const automatic = state.state.stripAnalyses[a.id]
  const auto = !!automatic
  const [mode, setMode] = useState(auto ? 'automatic' : 'manual'),
    [axis, setAxis] = useState<FilmStripTemplate['axis']>(automatic?.axis ?? 'horizontal')
  const [params, set] = useState({
    count: automatic?.frames.length ?? 4,
    leading: 0.012,
    trailing: 0.012,
    cross: 0.08,
    gap: 0.012,
  })
  const [frames, update] = useState(() => automatic?.frames ?? equalFrames(params.count)),
    [index, select] = useState(0),
    [template, choose] = useState('')
  const [dragging, drag] = useState<Edge>()
  const ref = useRef<SVGSVGElement>(null)
  const vertical = axis === 'vertical',
    active = frames[index],
    r = active.crop
  const custom = templates.some((item) => item.id === template && !item.isBuiltIn)
  function layout(change: Partial<typeof params>, v = vertical) {
    const next = { ...params, ...change }
    next.gap = Math.min(
      next.gap,
      Math.max(0, (1 - next.leading - next.trailing - 0.02 * next.count) / (next.count - 1)),
    )
    set(next)
    select(Math.min(index, next.count - 1))
    setMode('manual')
    choose('')
    update(equalFrames(next.count, v, next.leading, next.trailing, next.cross, next.gap))
  }
  function move(edge: Edge, p: NormalizedPoint) {
    setMode('manual')
    choose('')
    update(moveEdge(frames, index, edge, edge === 'left' || edge === 'right' ? p.x : p.y, vertical))
  }
  function edge(key: Edge) {
    return {
      value: { left: r.x, right: r.x + r.width, top: r.y + r.height, bottom: r.y }[key],
      range: [0, 1, 0.001] as const,
      change: (v: number) => move(key, { x: v, y: v }),
    }
  }
  function create() {
    void command({ type: 'split', ids, axis, frames })
    sheet()
  }
  const submit = () =>
    replacing && !state.state.enabledCommands ? studioPrompt(t('split.replace'), create, t('replaceCount', replacing)) : create()
  return (
    <Sheet
      width={1080}
      title={t('inspector.frame.split')}
      close={() => sheet()}
      onEnter={submit}
      footer={
        <>
          {replacing > 0 && (
            <span data-feature="split.replace" className="warn">
              {t('replaceCount', replacing)}
            </span>
          )}
          {ids.length > 1 && (
            <span data-feature="split.batch">
              {t('split.batch')} × {ids.length}
            </span>
          )}
          <span className="grow" />
          <B data-feature="split.create" primary onClick={submit}>
            {t('split.create')} · {frames.length * ids.length}
          </B>
          <B label={t('cancel')} onClick={() => sheet()} />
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
              {frames.map(({ crop: c }, i) => (
                <rect
                  key={i}
                  x={c.x}
                  y={1 - c.y - c.height}
                  width={c.width}
                  height={c.height}
                  vectorEffect="non-scaling-stroke"
                  stroke={i === index ? 'var(--accent)' : 'white'}
                  strokeWidth={i === index ? 2.5 : 1}
                  fill={i === index ? 'transparent' : '#10151544'}
                  onPointerDown={() => select(i)}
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
            {frames.map(({ crop: c }, i) => (
              <span
                key={i}
                data-active={index === i}
                style={{
                  position: 'absolute',
                  top: (1 - c.y - c.height) * 100 + '%',
                  left: c.x * 100 + '%',
                  pointerEvents: 'none',
                }}
              >
                <Badge>{i + 1}</Badge>
              </span>
            ))}
          </div>
          <p>{t('splitHint')}</p>
        </div>
        <div className="stack">
          <Pick
            data-feature="split.mode"
            options={auto ? ['automatic', 'manual'] : ['manual']}
            value={mode}
            change={(v) => {
              if (v === 'automatic' && automatic) {
                layout({
                  count: automatic.frames.length,
                  leading: 0.012,
                  trailing: 0.012,
                  gap: 0.012,
                  cross: 0.08,
                })
                update(automatic.frames)
                setAxis(automatic.axis)
                select(0)
              }
              setMode(v)
            }}
          />
          <Pick
            data-feature="split.templates"
            value={template}
            options={['', ...templates.map((item) => item.id)]}
            format={(id) => {
              const item = templates.find((item) => item.id === id)
              return item?.isBuiltIn ? studioText(item.name) : item?.name ?? t('choose')
            }}
            change={(id) => {
              const temp = templates.find((item) => item.id === id)
              choose(id)
              if (temp) {
                setMode('manual')
                update(temp.frames)
                select(0)
                setAxis(temp.axis)
                set({ ...params, count: temp.frames.length })
              }
            }}
          />
          <div className="row">
            <B
              data-feature="split.save"
              onClick={() =>
                studioPrompt(
                  t('split.save'),
                  (name) => command({ type: 'template', action: 'save', name, layout: { axis, frames } }),
                  undefined,
                  '',
                )
              }
            />
            <B
              data-feature="split.delete"
              disabled={!custom}
              onClick={() =>
                studioPrompt(t('split.delete'), () => {
                  void command({ type: 'template', action: 'delete', id: template })
                  choose('')
                })
              }
            />
          </div>
          <hr />
          <Pick
            data-feature="split.axis"
            value={axis}
            options={['horizontal', 'vertical'] as const}
            change={(v) => {
              setAxis(v)
              layout({}, v === 'vertical')
            }}
          />
          <Pick
            data-feature="split.count"
            value={String(params.count)}
            options={Array.from({ length: 23 }, (_, i) => String(i + 2))}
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
            value={String(index + 1)}
            options={frames.map((f) => String(f.index))}
            format={String}
            change={(v) => select(+v - 1)}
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
