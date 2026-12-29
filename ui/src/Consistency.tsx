import { useRef, useState, type KeyboardEvent } from 'react'
import {
  CheckmarkCircle20Filled,
  DataBarVertical20Regular,
  Dismiss20Regular,
  Copy20Regular,
  Table20Regular,
  Warning12Filled,
  Warning20Filled,
  WeatherSunny20Regular,
} from '@fluentui/react-icons'
import { can, canFindRetakes } from './commands'
import { B, Check } from './design/Controls'
import { ScrollViewer } from './design/ScrollViewer'
import { consistencyIssues } from './bridge/generated/spec'
import type { LightGroupsState, RollConsistencyFrame, RollConsistencyIssue } from './bridge/generated/studio'
import { studioText, t } from './i18n'
import { Action } from './Action'
import { useSize } from './Library'
import { command, get, textScale, useUI } from './store'
import s from './Consistency.module.css'

type Measure = 'baseDensity' | 'exposure' | 'warmth' | 'tint'
const units: Record<Measure, [label: string, digits: number, unit: string]> = {
  baseDensity: ['consistency.base', 2, ' D'],
  exposure: ['consistency.exposure', 1, ' EV'],
  warmth: ['consistency.warmth', 0, ' mired'],
  tint: ['consistency.tint', 0, ' CC'],
}
const issuesOf: Record<Measure, RollConsistencyIssue[]> = {
  baseDensity: ['dimBase', 'brightBase'],
  exposure: ['underexposed', 'overexposed'],
  warmth: ['warm', 'cool'],
  tint: ['green', 'magenta'],
}
function amount(key: Measure, value: number) {
  const [, digits, unit] = units[key],
    text = Math.abs(value).toFixed(digits)
  return (+text === 0 ? '' : value < 0 ? '−' : '+') + text + unit
}
const issue = (frame: RollConsistencyFrame, key: Measure) => frame.issues.find((i) => issuesOf[key].includes(i))
const title = (i: RollConsistencyIssue) => t('consistencyIssue.' + i)
const describe = (frame: RollConsistencyFrame) =>
  [
    t('consistency.frame', frame.number),
    ...(Object.keys(units) as Measure[]).flatMap((key) =>
      frame[key] === undefined ? [] : [t(units[key][0]) + ' ' + amount(key, frame[key])],
    ),
    ...(frame.exposure === undefined ? [t('consistency.unmeasured')] : frame.issues.map(title)),
  ].join(', ')

/** At the standard text size; the lines of the legend stand beside them. */
const rows: { name: Measure; top: number; height: number }[] = [
  { name: 'baseDensity', top: 20, height: 46 },
  { name: 'exposure', top: 74, height: 52 },
  { name: 'warmth', top: 134, height: 46 },
]
const useLayout = () => {
  const text = useUI(textScale)
  return {
    plots: rows.map((x) => ({ ...x, top: x.top * text, height: x.height * text })),
    strip: { top: 184 * text, height: 8 },
    axis: 210 * text,
    height: 216 * text,
  }
}

/** Compares the frames of a roll with each other, below the photo. */
export function Consistency() {
  const canBorrow = useUI(() => can('consistency.white-source'))
  const session = useUI((s) => s.state.consistency),
    roll = useUI((s) => s.state.rolls.find((r) => r.id === s.state.consistency?.rollID)?.name)
  const canCheck = useUI((s) => canFindRetakes(s.state.rolls.find((r) => r.id === s.state.consistency?.rollID)))
  const [table, showTable] = useState(false)
  if (!session) return null
  const { report, pending, current, lights } = session,
    outliers = report.frames.filter((f) => f.issues.length),
    kinds = consistencyIssues.map((kind) => [kind, outliers.filter((f) => f.issues.includes(kind)).length] as const)
  const [summary, ...notes] = session.notes
  return (
    <section className={s.panel} data-feature="consistency.show" aria-label={t('consistency.show')}>
      <header className={s.header}>
        <h2>{t('consistency.show')}</h2>
        <span className="cut dim grow">{roll}</span>
        <B label={t('command.retakes')} icon={<Copy20Regular />} disabled={!canCheck}
          title={canCheck ? t('command.retakes') : t('retake.need')}
          onClick={() => command({ type: 'retakes', action: 'open', rollID: session.rollID })} />
        <B
          data-feature="consistency.groups"
          icon={<WeatherSunny20Regular />}
          active={!!lights}
          onClick={() => command({ type: 'consistency', action: 'groups' })}
        />
        <B
          data-feature="consistency.table"
          icon={table && !lights ? <DataBarVertical20Regular /> : <Table20Regular />}
          active={table && !lights}
          onClick={() => {
            showTable(!table || !!lights)
            if (lights) command({ type: 'consistency', action: 'groups' })
          }}
        />
        <B
          data-feature="consistency.close"
          icon={<Dismiss20Regular />}
          onClick={() => command({ type: 'consistency', action: 'close' })}
        />
      </header>
      <div className={s.summary} role="status">
        {pending > 0 ? (
          <span className="row" data-feature="consistency.measuring">
            <progress aria-label={t('consistency.measuring', pending)} max={report.frames.length} value={report.frames.length - pending} />
            {t('consistency.measuring', pending)}
          </span>
        ) : (
          <span className="row" role="status" aria-label={t('consistency.summary')} data-feature="consistency.summary">
            {lights ? <WeatherSunny20Regular /> : outliers.length ? <Warning20Filled className="warn" /> : <CheckmarkCircle20Filled className="good" />}
            {studioText(lights ? lights.note : summary)}
          </span>
        )}
        {!lights && kinds.map(
          ([kind, count]) =>
            count > 0 && (
              <B
                key={kind}
                className={s.kind}
                data-feature="consistency.issue"
                label={t('consistency.issue', title(kind))}
                onClick={() => command({ type: 'consistency', action: 'outliers', issue: kind })}
              >
                {title(kind)}
                <b>{count}</b>
              </B>
            ),
        )}
        {!lights && outliers.length > 0 && (
          <B
            className={'ghost ' + s.all}
            data-feature="consistency.outliers"
            onClick={() => command({ type: 'consistency', action: 'outliers' })}
          />
        )}
        {!lights && outliers.length > 0 && (
          <B
            className={'ghost ' + s.all}
            data-feature="consistency.match"
            disabled={!!session.matchRefusal}
            data-tip={session.matchRefusal ? studioText(session.matchRefusal) : t('consistency.match.hint')}
            onClick={() => command({ type: 'match', action: 'outliers' })}
          />
        )}
      </div>
      {!lights && notes.map((note, i) => note[0]?.key === 'consistency.exposureHint' ? (
        <p key={i} className={s.note} data-feature="consistency.exposure-hint">
          {studioText(note)}
        </p>
      ) : note[0]?.key.startsWith('consistency.base') ? (
        <p key={i} className={s.note} data-feature="consistency.base-exposure">
          {studioText(note)}
        </p>
      ) : (
        <p key={i} className={s.note}>
          {studioText(note)}
        </p>
      ))}
      {!lights && session.withoutWhite > 0 && (
        <p className={s.note + ' row'}>
          <span>{t('consistency.withoutWhite', session.withoutWhite)}</span>
          <B
            data-feature="consistency.whites"
            data-tip={t('consistency.whites.hint')}
            onClick={() => command({ type: 'consistency', action: 'whites', rollID: session.rollID })}
          >
            {t('consistency.whites')}
          </B>
        </p>
      )}
      {!lights && (
        <div className={s.note + ' row ' + s.range}>
          <Check
            data-feature="consistency.range"
            value={session.range.isOn}
            disabled={!!session.range.refusal}
            title={session.range.refusal ? studioText(session.range.refusal) : t('consistency.range.hint')}
            change={() => command({ type: 'consistency', action: 'range', rollID: session.rollID })}
          />
          {session.range.isOn && <span>{t('consistency.range.count', session.range.shared, session.range.alone)}</span>}
          <span className="grow" />
          {session.whiteSource && <span className="cut">{t('consistency.white', session.whiteSource)}</span>}
          <Action data-feature="consistency.white-source" className="ghost" data-tip={canBorrow ? t('whiteSource.help') : t('studio.whiteSourceNone')}>
            {t('consistency.white-source')}
          </Action>
        </div>
      )}
      {lights ? (
        <Lights frames={report.frames} lights={lights} />
      ) : table ? (
        <Table frames={report.frames} current={current} />
      ) : (
        <Chart key={session.rollID} frames={report.frames} limits={report.limits} current={current} />
      )}
    </section>
  )
}

const letter = (i: number) => (i < 26 ? String.fromCharCode(65 + i) : String(i + 1))
const tone = (c: { red: number; green: number; blue: number }) => `rgb(${[c.red, c.green, c.blue].map((v) => Math.round(v * 255))})`
/** Frames sorted by their light: where they lie on the roll, and a list to select them. */
function Lights({ frames, lights }: { frames: RollConsistencyFrame[]; lights: LightGroupsState }) {
  const { groups, ungrouped, selected, matchRefusal } = lights
  const pick = (index: number) => command({ type: 'consistency', action: 'group', index })
  if (!groups.length) return null
  const of = new Map(groups.flatMap((group, i) => group.ids.map((id) => [id, i] as const)))
  const runs: { group?: number; from: number; to: number }[] = []
  for (const frame of frames) {
    const group = of.get(frame.id),
      last = runs.at(-1)
    if (last && last.group === group) last.to = frame.number
    else runs.push({ group, from: frame.number, to: frame.number })
  }
  return (
    <div className={s.lights}>
      <div className={s.bands} aria-hidden="true">
        {runs.map(({ group, from, to }) => (
          <div
            key={from}
            data-active={group !== undefined && group === selected}
            style={{ flexGrow: to - from + 1 }}
            onClick={() => group !== undefined && pick(group)}
          >
            <span style={group === undefined ? undefined : { background: tone(groups[group].cast) }}>
              {group !== undefined && letter(group)}
            </span>
            <small>{from}</small>
          </div>
        ))}
      </div>
      <ScrollViewer className={s.groups}>
        <ul aria-label={t('consistency.groups')}>
          {groups.map((group, i) => (
            <li key={group.ids[0]}>
              <button
                type="button"
                data-feature="consistency.groups.select"
                aria-pressed={i === selected}
                onClick={() => pick(i)}
              >
                <b aria-hidden="true" style={{ background: tone(group.cast) }}>{letter(i)}</b>
                <span className="cut grow" data-tip={t('consistency.groups.frames', group.spans.join(t('consistency.groups.separator')))}>
                  {t('consistency.groups.frames', group.spans.join(t('consistency.groups.separator')))}
                </span>
                <span className="dim">{group.tendencies.map(title).join(' · ')}</span>
                <span className={s.count}>{t('consistency.groups.count', group.ids.length)}</span>
              </button>
            </li>
          ))}
        </ul>
      </ScrollViewer>
      <div className={s.summary}>
        <B
          data-feature="consistency.groups.match"
          disabled={!!matchRefusal}
          data-tip={matchRefusal ? studioText(matchRefusal) : t('consistency.groups.match.hint')}
          onClick={() => command({ type: 'consistency', action: 'matchGroup' })}
        >
          {t('consistency.groups.match')}
        </B>
        <Action data-feature="inspector.develop.auto-balance" />
        <Action data-feature="lightbox.survey" />
        {ungrouped > 0 && <span className="dim">{t('consistency.groups.ungrouped', ungrouped)}</span>}
      </div>
      <p className={s.note}>{t('consistency.groups.hint')}</p>
    </div>
  )
}

const select = (id: string) => command({ type: 'consistency', action: 'select', id })

function Chart({
  frames,
  limits,
  current,
}: {
  frames: RollConsistencyFrame[]
  limits: Record<Measure, number>
  current?: string
}) {
  const { plots, strip, axis, height } = useLayout()
  const [ref, size] = useSize<HTMLDivElement>(),
    viewport = useRef<HTMLDivElement>(null)
  const [pointed, point] = useState<string>()
  const active = frames.find((f) => f.id === pointed) ?? frames.find((f) => f.id === current),
    tab = active ?? frames[0]
  const band = Math.min(40, Math.max(16, size.width / Math.max(1, frames.length))),
    width = band * frames.length,
    bar = Math.min(24, Math.round(band * 0.6)),
    step = [1, 2, 5, 10].find((n) => n * band >= 24) ?? 10
  const move = (e: KeyboardEvent, i: number) => {
    const next = { ArrowLeft: i - 1, ArrowRight: i + 1, Home: 0, End: frames.length - 1 }[e.key]
    if (next === undefined) return
    e.preventDefault()
    e.stopPropagation()
    ;(e.currentTarget.parentElement!.children[next] as HTMLElement | undefined)?.focus()
  }
  return (
    <div className={s.chart} data-feature="consistency.chart" role="group" aria-label={t('consistency.chart')}>
      <div className={s.legend} style={{ height }} data-tip={t('consistency.limit')}>
        <strong>{active && t('consistency.frame', active.number)}</strong>
        {plots.map(({ name, top, height }) => (
          <div key={name} style={{ top, height }}>
            <small>
              {t(units[name][0])} <span>±{amount(name, limits[name]).slice(1)}</span>
            </small>
            <Value frame={active} name={name} />
            {name === 'warmth' && <Value frame={active} name="tint" />}
          </div>
        ))}
      </div>
      <div className={s.plot} ref={ref}>
        <ScrollViewer horizontal viewport={viewport}>
          <div className={s.canvas} style={{ width, height }} onPointerLeave={() => point(undefined)}>
            <div className={s.frames}>
              {frames.map((frame, i) => (
                <button
                  type="button"
                  key={frame.id}
                  data-feature="consistency.frame"
                  aria-label={describe(frame)}
                  aria-pressed={frame.id === current}
                  data-tip={get().assets.get(frame.id)?.filename}
                  data-active={frame === active}
                  tabIndex={frame === tab ? 0 : -1}
                  style={{ width: band }}
                  onPointerEnter={() => point(frame.id)}
                  onFocus={() => point(frame.id)}
                  onBlur={() => point(undefined)}
                  onKeyDown={(e) => move(e, i)}
                  onClick={() => select(frame.id)}
                >
                  {frame.issues.length > 0 && <Warning12Filled className="warn" />}
                </button>
              ))}
            </div>
            <svg width={width} height={height} aria-hidden="true">
              {plots.map((plot) => (
                <Plot
                  key={plot.name}
                  {...plot}
                  {...{ frames, band, bar, width }}
                  limit={limits[plot.name]}
                />
              ))}
              {frames.map(
                (frame, i) =>
                  frame.cast && (
                    <rect
                      key={frame.id}
                      x={i * band + 1}
                      y={strip.top}
                      width={band - 2}
                      height={strip.height}
                      rx={2}
                      fill={`rgb(${[frame.cast.red, frame.cast.green, frame.cast.blue].map((c) => Math.round(c * 255))})`}
                    />
                  ),
              )}
              {frames.map(
                (frame, i) =>
                  (frame === active || (frame.number % step === 0 || (step >= 5 && i === 0)) &&
                    !(active && Math.abs(active.number - frame.number) * band < 20)) && (
                    <text key={frame.id} className={s.number} x={(i + 0.5) * band} y={axis} data-active={frame === active}>
                      {frame.number}
                    </text>
                  ),
              )}
            </svg>
          </div>
        </ScrollViewer>
      </div>
    </div>
  )
}

function Value({ frame, name }: { frame?: RollConsistencyFrame; name: Measure }) {
  if (!frame) return null
  const value = frame[name],
    kind = issue(frame, name)
  return (
    <span className={s.value}>
      {value === undefined ? '—' : amount(name, value)}
      {kind && (
        <span className="warn">
          <Warning12Filled />
          {title(kind)}
        </span>
      )}
    </span>
  )
}

function Plot({
  name,
  top,
  height,
  frames,
  limit,
  band,
  bar,
  width,
}: {
  name: Measure
  top: number
  height: number
  frames: RollConsistencyFrame[]
  limit: number
  band: number
  bar: number
  width: number
}) {
  const values = frames.map((f) => f[name]),
    middle = top + height / 2,
    range = Math.max(limit * 1.4, ...values.map((v) => Math.abs(v ?? 0))),
    y = (value: number) => middle - (value / range) * (height / 2 - 4)
  if (values.every((v) => v === undefined))
    return (
      <text className={s.empty} x={8} y={middle + 4}>
        {t(name === 'baseDensity' ? 'consistency.noBase' : 'consistency.unmeasured')}
      </text>
    )
  // A line for what should be constant, columns for what a photographer sets.
  const line = values.reduce((path, value, i) => {
    if (value === undefined) return path
    return path + (values[i - 1] === undefined ? 'M' : 'L') + ((i + 0.5) * band).toFixed(1) + ' ' + y(value).toFixed(1)
  }, '')
  return (
    <g>
      <line className={s.zero} x2={width} y1={middle} y2={middle} />
      {[limit, -limit].map((v) => (
        <line key={v} className={s.limit} x2={width} y1={y(v)} y2={y(v)} />
      ))}
      {name === 'baseDensity' && <path className={s.line} d={line} />}
      {frames.map((frame, i) => {
        const value = values[i],
          x = (i + 0.5) * band
        if (value === undefined) return null
        const out = !!issue(frame, name)
        if (name === 'baseDensity') return <circle key={frame.id} className={s.dot} data-out={out} cx={x} cy={y(value)} r={4} />
        const tip = y(value),
          sign = value < 0 ? 1 : -1,
          length = Math.max(1, Math.abs(tip - middle)),
          r = Math.min(4, length, bar / 2),
          end = middle + sign * length
        return (
          <path
            key={frame.id}
            className={s.bar}
            data-out={out}
            d={`M${x - bar / 2} ${middle}V${end - sign * r}Q${x - bar / 2} ${end} ${x - bar / 2 + r} ${end}H${x + bar / 2 - r}Q${x + bar / 2} ${end} ${x + bar / 2} ${end - sign * r}V${middle}Z`}
          />
        )
      })}
    </g>
  )
}

function Table({ frames, current }: { frames: RollConsistencyFrame[]; current?: string }) {
  const keys = Object.keys(units) as Measure[]
  return (
    <ScrollViewer className={s.table}>
      <table>
        <thead>
          <tr>
            <th scope="col">{t('consistency.number')}</th>
            {keys.map((key) => (
              <th key={key} scope="col">
                {t(units[key][0])}
              </th>
            ))}
            <th scope="col">{t('consistency.issues')}</th>
          </tr>
        </thead>
        <tbody>
          {frames.map((frame) => (
            <tr key={frame.id} aria-selected={frame.id === current} onClick={() => select(frame.id)}>
              <th scope="row">
                <button type="button" className="ghost" onClick={() => select(frame.id)}>
                  {frame.number}
                </button>
              </th>
              {keys.map((key) => (
                <td key={key} data-out={!!issue(frame, key)}>
                  {frame[key] === undefined ? '—' : amount(key, frame[key])}
                </td>
              ))}
              <td>
                {frame.issues.length > 0 && <Warning12Filled className="warn" />}{' '}
                {frame.exposure === undefined ? t('consistency.unmeasured') : frame.issues.map(title).join(' · ')}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </ScrollViewer>
  )
}
