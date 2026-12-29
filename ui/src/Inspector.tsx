import { ScrollViewer } from './design/ScrollViewer'
import { GuideLink } from './Guide'
import { filmEdgeFormats, guidePanels } from './bridge/generated/spec'
import { useLayoutEffect, useEffect, useRef, useState, type ReactNode, type KeyboardEvent } from 'react'
import {
  Add12Regular,
  ChevronRight12Regular,
  Dismiss12Regular,
  Eye20Regular,
  EyeOff20Regular,
  Eyedropper20Regular,
  Eyedropper20Filled,
  Options20Regular,
  Options20Filled,
  Color20Regular,
  Color20Filled,
  SelectObject20Regular,
  SelectObject20Filled,
  Crop20Regular,
  Crop20Filled,
  Info20Regular,
  ArrowCircleRight20Regular,
  Info20Filled,
  ArrowCounterclockwise20Regular,
  ArrowDownload20Regular,
  ArrowUpload20Regular,
  Delete20Regular,
  Edit20Regular,
  Heart20Filled,
  Heart20Regular,
  Add20Regular,
  FlipHorizontal20Regular,
  ArrowRotateClockwise20Regular,
  ArrowRotateCounterclockwise20Regular,
  DarkTheme20Regular,
  SplitVertical20Regular,
  History20Regular,
  CheckmarkCircle20Filled,
  MoreHorizontal20Regular,
  CopyAdd20Regular,
  QrCode20Regular,
  ClipboardPaste20Regular,
  Drop16Filled,
  Drop16Regular,
  LockClosed20Regular,
} from '@fluentui/react-icons'
import { displayPath } from './design/paths'
import { locale, presetText, studioText, t } from './i18n'
import { ui, useUI, useAssets, waiting, locked, adjust, revise, command, studioPrompt, current, currentRoll, get, type Tab } from './store'
import { Action } from './Action'
import { cropChoices, cropPreset, cropTitle } from './cropFormats'
import { execute, can, convertTitle, cropTo, keyTitle, mark, pick, rollAction } from './commands'
import { B, Slider, Check, Pick, Rating, Colors, Wheel, Tabs, Badge, Menu, Sheet, below, type Position } from './design/Controls'
import { compare, comparing, reference, versions, versionTitle } from './comparison'
import { Thumbnail } from './Library'
import { PresetPicker } from './PresetPicker'
import type { Edge } from './Geometry'
import { around } from './bridge/picture'
import { photoScopes, namedStocks, defaults, ranges, mixerHues, frame, brushDefault, filters, tonings, paperGrades } from './bridge/generated/spec'
import type {
  DevelopmentSection,
  FilmAsset,
  FilmRoll,
  RollArchiveField,
  MonochromeSettings,
  ThreeWayColorGrading,
  HealProperties,
  RadialLocalAdjustment,
} from './bridge/generated/studio'
import { MaskControls, parts, editPart } from './Mask'
import { ToneCurveGroup } from './ToneCurve'
import { clippingOf, percentage } from './Clipping'
import { DensitometerPanel } from './Densitometer'
import { CopyCheckButton } from './CopyCheck'
import { NegativePanel } from './NegativeHealth'
import type { ClippingSummary, StudioState } from './bridge/generated/studio'
import { Record as FrameRecord } from './FrameLog'
import { balanceable, developed, filmKind, neutralTones, shownValue } from './film'
import { Processing } from './Processing'
import s from './Inspector.module.css'
const tabs = ['develop', 'color', 'local', 'frame', 'info']
export const histogram = new EventTarget()
let channels: number[][] = []
let sampledClipping: ClippingSummary | undefined
/** Height of the histogram columns from 0 to 1, for red, green and blue. */
export const histogramBins = () => channels.map((bins) => bins.map((n) => Math.min(1, (Math.sqrt(n) * 5) / 130)))
/** A small copy of the preview, used for the scope and the mock histogram. */
export function samplePreview(canvas: HTMLCanvasElement) {
  const mini = document.createElement('canvas')
  mini.width = 192
  mini.height = 128
  const ctx = mini.getContext('2d')!
  ctx.drawImage(canvas, 0, 0, 192, 128)
  return ctx.getImageData(0, 0, 192, 128)
}
export function analyzeHistogram(canvas: HTMLCanvasElement) {
  const sample = samplePreview(canvas)
  const pixels = sample.data
  channels = Array.from({ length: 3 }, () => Array(128).fill(0))
  for (let i = 0; i < pixels.length; i += 4) for (let c = 0; c < 3; c++) channels[c][pixels[i + c] >> 1]++
  sampledClipping = clippingOf(pixels)
  histogram.dispatchEvent(new Event('draw'))
  return sample
}
let scopeSample: ImageData | undefined
export function sampleScope(sample: ImageData) {
  scopeSample = sample
  histogram.dispatchEvent(new Event('scope'))
}
function Histogram() {
  const scope = useUI((s) => s.state.preferences.photoScope ?? 'histogram')
  const data = useUI((s) => !s.compare && s.tool === 'none' && !s.overlay ? s.state.histogram : undefined)
  const ref = useRef<HTMLCanvasElement>(null)
  const [sampled, setSampled] = useState(sampledClipping)
  const clipping = data?.clipping ?? (data ? undefined : sampled)
  useEffect(() => {
    if (scope !== 'histogram') {
      const worker = new Worker(new URL('./PhotoScope.worker.ts', import.meta.url), { type: 'module' })
      const render = () => {
        setSampled(sampledClipping)
        if (scopeSample) worker.postMessage({ sample: scopeSample, scope })
      }
      worker.onmessage = ({ data }) => ref.current?.getContext('2d')?.putImageData(data, 0, 0)
      render()
      histogram.addEventListener('scope', render)
      return () => {
        worker.terminate()
        histogram.removeEventListener('scope', render)
      }
    }
    function draw() {
      setSampled(sampledClipping)
      const ctx = ref.current!.getContext('2d')!
      ctx.clearRect(0, 0, 512, 136)
      ctx.strokeStyle = '#fff2'
      ctx.lineWidth = 1
      for (let x = 64; x < 512; x += 64) {
        ctx.beginPath()
        ctx.moveTo(x, 0)
        ctx.lineTo(x, 136)
        ctx.stroke()
      }
      ctx.globalCompositeOperation = 'screen'
      // Studio bins are normalized and square-root scaled by the renderer.
      const bins = data ? [data.red, data.green, data.blue] : channels
      bins.forEach((arr, i) => {
        ctx.beginPath()
        ctx.moveTo(0, 136)
        for (let j = 0; j < arr.length; j++) ctx.lineTo(j * 512 / arr.length, 134 - (data ? arr[j] * 130 : Math.min(130, Math.sqrt(arr[j]) * 5)))
        ctx.lineTo(512, 136)
        ctx.closePath()
        ctx.fillStyle = ['#fb475866', '#48e28b66', '#508bff66'][i]
        ctx.fill()
        ctx.strokeStyle = ['#ff6476', '#66dfa3', '#679afd'][i]
        ctx.stroke()
      })
    }
    draw()
    histogram.addEventListener('draw', draw)
    return () => histogram.removeEventListener('draw', draw)
  }, [data, scope])
  return (
    <div className={s.hist}>
      <Pick data-feature="inspector.scopes" value={scope} options={photoScopes} format={(v) => t('scope.' + v)}
        change={(photoScope) => command({ type: 'preferences', values: { photoScope } })} />
      <canvas
        key={scope}
        data-scope={scope}
        data-feature="inspector.histogram"
        role="img"
        ref={ref}
        aria-label={t('scope.' + scope)}
        width={scope === 'histogram' ? 512 : 288}
        height={scope === 'histogram' ? 136 : 96}
      />
      <div className={s.clipping} data-feature="inspector.clipping">
        <ClippingButton zone="shadows" any={clipping?.shadows} full={clipping?.blockedShadows} />
        <CastButton />
        <ClippingButton zone="highlights" any={clipping?.highlights} full={clipping?.blownHighlights} />
      </div>
    </div>
  )
}
function ClippingButton({ zone, any = 0, full = 0 }: { zone: 'shadows' | 'highlights'; any?: number; full?: number }) {
  const active = useUI((s) => !!s.state.preferences.showClipping)
  const label = t('clipping.' + zone) + ' ' + percentage(any) + ' · ' + t('clipping.full') + ' ' + percentage(full)
  return (
    <B
      className={s[zone]}
      label={label}
      title={label + '  ' + keyTitle('j')}
      active={active}
      data-clipped={any > 0}
      onClick={() => execute('preview.clipping')}
    >
      <i aria-hidden="true" />
      {any > 0 && <span>{percentage(any)}</span>}
    </B>
  )
}
function CastButton() {
  const on = useUI((s) => !!s.state.castView)
  return (
    <Action data-feature="preview.cast" className={s.cast} active={on} icon={on ? <Drop16Filled /> : <Drop16Regular />} />
  )
}
function foldSection(section: DevelopmentSection, fold: boolean) {
  const current = get().state.preferences.foldedSections ?? []
  if (current.includes(section) === fold) return
  const foldedSections = fold ? [...current, section] : current.filter((k) => k !== section)
  void command({ type: 'preferences', values: { foldedSections } })
}

function SectionEye({ section }: { section: DevelopmentSection }) {
  const paused = useUI((s) => current(s)?.adjustments.pausedSections?.includes(section) ?? false)
  return (
    <B
      data-feature="inspector.pause"
      data-section={section}
      icon={paused ? <EyeOff20Regular /> : <Eye20Regular />}
      label={t(paused ? 'inspector.resume' : 'inspector.pause')}
      active={paused}
      onClick={() => revise('pausedSections', (v = []) => v.includes(section) ? v.filter((k) => k !== section) : [...v, section])}
    />
  )
}
export function Group({ title, extra, children, section, panel = section }: {
  title: ReactNode; extra?: ReactNode; children: ReactNode; section?: DevelopmentSection
  /** What the manual calls it, see GuidePanel in Swift. */
  panel?: string
}) {
  const topic = panel && guidePanels[panel].topic
  const folded = useUI((s) => !!section && !!s.state.preferences.foldedSections?.includes(section))
  return (
    <section className={s.group} data-panel={panel} data-folded={section && folded}>
      <div className="row">
        {section && <SectionEye section={section} />}
        <h2 className="grow">
          {section ? (
            <button type="button" className={s.fold} data-feature="inspector.fold" data-section={section}
              aria-expanded={!folded} data-tip={t('inspector.fold')} onClick={() => foldSection(section, !folded)}>
              {t(title as string)}
              <ChevronRight12Regular aria-hidden />
            </button>
          ) : typeof title === 'string' ? t(title) : title}
        </h2>
        {topic && <GuideLink topic={topic} />}
        {extra}
      </div>
      {section ? <div className={s.body} inert={folded}>{children}</div> : children}
    </section>
  )
}
export function Inspector() {
  const a = useUI(current),
    tab = useUI((s) => s.tab),
    show = useUI((s) => s.state.preferences.showHistogram),
    tool = useUI((s) => s.tool),
    trash = useUI((s) => s.state.selectedSection === 'trash'),
    multi = useUI((s) => s.state.selectedAssetIDs.length > 1),
    linked = useUI((s) => !!s.state.linkDevelopment),
    missing = useUI((s) => s.state.missingOriginals.includes(s.state.selectedAssetID!)),
    busy = useUI((s) => waiting(s)),
    own = useUI((s) => locked(s)),
    /** Another version is locked, and with it what all of them share. */
    shared = useUI((s) => !own && locked(s, undefined, true))
  const ref = useRef<HTMLDivElement>(null)
  const curveTool = useUI((s) => s.curveTool), mask = useUI((s) => s.mask)
  useEffect(() => {
    if (tool === 'healSpots') foldSection('dust', false)
    else if (tool === 'radialMask' || tool === 'neutralWhiteBalance') foldSection('local', false)
    else if (curveTool) foldSection('curve', false)
  }, [tool, curveTool, mask])
  useLayoutEffect(() => {
    if (ref.current) ref.current.scrollTop = 0
  }, [tab, a?.id])
  useEffect(() => {
    if (tool === 'healSpots' || tool === 'crop')
      ref.current
        ?.querySelector<HTMLElement>('[data-section="' + tool + '"]')
        ?.scrollIntoView({ block: 'nearest' })
  }, [tool])
  const strip = useUI((s) => !!s.state.testStrip)
  return (
    <div className={'pane ' + s.inspector}>
      {a && show && !missing && <Histogram />}
      {a && !missing && <DensitometerPanel />}
      {a && !missing && <NegativePanel />}
      <Tabs
        label="shell.inspector"
        icons={[
          tab === 'develop' ? <Options20Filled /> : <Options20Regular />,
          tab === 'color' ? <Color20Filled /> : <Color20Regular />,
          tab === 'local' ? <SelectObject20Filled /> : <SelectObject20Regular />,
          tab === 'frame' ? <Crop20Filled /> : <Crop20Regular />,
          tab === 'info' ? <Info20Filled /> : <Info20Regular />,
        ]}
        options={tabs.map((t) => 'inspector.' + t)}
        value={'inspector.' + tab}
        change={(key) => ui({ tab: key.split('.')[1] as Tab, tool: 'none' })}
      />
      {multi && a && !trash && (
        <div className={s.linked} data-linked={linked}>
          <Check data-feature="inspector.link-development" value={linked} disabled={busy || missing}
            change={(linkDevelopment) => command({ type: 'adjust', id: a.id, values: { linkDevelopment } })} />
        </div>
      )}
      {/* With every control off, the keyboard still has to reach the rest. */}
      <ScrollViewer className={s.scroll} viewport={ref} tabIndex={strip ? 0 : undefined} onScroll={({ currentTarget: view }) => {
        // Keep the current viewport when folding near the end of the panel.
        const content = view.firstElementChild as HTMLElement
        content.style.minHeight = view.scrollTop && tab !== 'info' && tab !== 'frame' ? view.scrollTop + view.clientHeight + 'px' : ''
      }}>
        {!a ? (
          <p>{t('preview.select')}</p>
        ) : (
          <>
            {multi && !linked && <p data-feature="inspector.multi">{t('inspector.multi')}</p>}
            {trash && <p data-feature="inspector.trash">{t('inspector.trash')}</p>}
            {missing && <Action data-feature="library.relink" />}
            {busy && <p role="status" data-feature="inspector.waiting">{t('inspector.waiting')}</p>}
            {!busy && !trash && !missing && (own || (shared && (tab === 'frame' || tab === 'local'))) && (
              <div className={s.locked} role="status" data-feature="inspector.locked">
                <LockClosed20Regular />
                <span className="grow">{t(own ? 'inspector.locked' : 'inspector.versionLocked')}</span>
                {own && <B label={t('command.unlock')} onClick={() => command({ type: 'lock', unlock: a.id })}>{t('export.notice.unlock')}</B>}
              </div>
            )}
            <fieldset key={tab} disabled={(busy || missing || trash || strip || (own && tab !== 'develop') || (shared && tab === 'frame')) && tab !== 'info'}>
              {tab === 'develop' ? (
                <Develop a={a} />
              ) : tab === 'color' ? (
                <Color a={a} />
              ) : tab === 'local' ? (
                <Local a={a} />
              ) : tab === 'frame' ? (
                <Frame a={a} />
              ) : (
                <Info a={a} />
              )}
            </fieldset>
          </>
        )}
        {/* Library edits are still reachable with an empty or read-only photo selection. */}
        {a && !trash && tab === 'frame' && <CopyCheckButton />}
        {tab === 'develop' && <EditHistory />}
      </ScrollViewer>
    </div>
  )
}
type Photo = { a: FilmAsset }
/** Opens the sheet for a film that is not in the list. */
const otherFilm = '\n'
function Develop({ a }: Photo) {
  const amount = useUI((s) => s.state.presetAmount)
  const d = a.adjustments,
    cal = d.densityCalibration,
    roll = useUI(currentRoll)!,
    tool = useUI((s) => s.tool),
    batch = useUI((s) => !!s.state.batch),
    convert = useUI((s) => (s.state.selectedAssetIDs.length > 1 || !a.isConverted ? convertTitle(s) : undefined)),
    films = useUI((s) => s.state.filmStocks),
    film = films.find((film) => film.name.toLowerCase() === roll.filmStock.toLowerCase())
  const preset = useUI((s) =>
    s.state.developmentPresets.find((p) => p.id === s.state.activeDevelopmentPresetID),
  )
  const missing = useUI((s) => !!d.colorLookID && !s.state.colorLooks.some((l) => l.id === d.colorLookID))
  function tone(k: keyof typeof ranges & keyof typeof d) {
    return {
      value: shownValue(k, d[k] ?? 0),
      reset: shownValue(k, (a.isSlide ? { ...defaults, ...neutralTones } : defaults)[k] ?? 0),
      range: ranges[k],
      change: (v: number, g?: string) => adjust({ [k]: shownValue(k, v) }, g),
    }
  }
  const legacy = d.negativeConversionMethod !== 'densityV1'
  const status = useUI((s) => s.state.density[a.id])
  const revision = roll.flatFieldProfile?.isEnabled ? roll.flatFieldProfile.renderRevision : undefined
  const stale =
    status?.staleReferences ||
    [cal?.filmBase, cal?.maximumDensity, d.neutralWhiteBalance].some(
      (ref) => ref && ref.sourceFlatFieldRevision !== revision,
    )
  const sharing = status?.sharedRange,
    lender = useUI((s) => s.state.rolls.find((r) => r.assets.some((x) => x.id === a.id))?.borrowedWhite?.name)
  const base = sharing === 'shared' ? 'shared' : cal?.filmBase && !stale ? 'manual' : status?.filmBaseOrigin
  const max = sharing === 'shared' ? 'shared' : cal?.maximumDensity && !stale ? (cal.maximumDensity.isRollWhite ? 'roll' : 'manual') : status?.maximumSource
  return (
    <div data-feature="inspector.develop">
      <fieldset className={s.part} disabled={!!a.isLocked}>
      {a.isSlide ? (
        <Group panel="conversion" title="conversion" extra={<Badge>{t(a.retouchedFrom ? 'retouched' : 'slide')}</Badge>}>
          <p>{t(a.retouchedFrom ? 'retouched.hint' : 'slide.hint')}</p>
          {!a.retouchedFrom && <Action data-feature="edit.negative" />}
        </Group>
      ) : (
      <Group panel="conversion" title="conversion" extra={<Badge>{t(a.isConverted ? 'positive' : 'contact.negative')}</Badge>}>
        <div className={s.two}>
          <Action
            primary={!a.isConverted}
            data-feature="edit.convert"
            label={convert ?? t('reconvert')}
          />
          <Pick
            compact
            data-feature="inspector.develop.method"
            value={d.negativeConversionMethod ?? 'adaptiveLegacy'}
            options={['densityV1', 'adaptiveLegacy'] as const}
            change={(negativeConversionMethod) => adjust({ negativeConversionMethod })}
          />
        </div>
        {!a.isConverted && (
          <>
            {a.isBlackAndWhite ? <Action data-feature="edit.negative" /> : <Action data-feature="edit.black-and-white" />}
            <Action data-feature="edit.slide" />
          </>
        )}
        {a.isConverted && !legacy && (
          <>
            <div className={s.two}>
              <Action
                data-feature="inspector.develop.dmin"
                active={tool === 'densityFilmBase'}
                icon={tool === 'densityFilmBase' ? <Eyedropper20Filled /> : <Eyedropper20Regular />}
              >
                {t('inspector.develop.dmin')}
              </Action>
              <Action
                data-feature="inspector.develop.dmax"
                active={tool === 'densityMaximum'}
                icon={tool === 'densityMaximum' ? <Eyedropper20Filled /> : <Eyedropper20Regular />}
              >
                {t('inspector.develop.dmax')}
              </Action>
            </div>
            {status && (
              <>
                <div className="row">
                  <small
                    data-feature="inspector.develop.origin"
                    className={base === 'frameHighlight' ? 'warn' : 'good'}
                  >
                    {t('base.' + base)}
                  </small>
                  <small
                    className="end"
                    data-feature="inspector.develop.range"
                    title={
                      'ΔD ' +
                      Object.values(status.densityRange)
                        .map((n) => n.toFixed(2))
                        .join(' / ')
                    }
                  >
                    {max === 'roll' && lender ? t('maximum.borrowed', lender) : t('maximum.' + max)} · ΔD{' '}
                    {cal?.maximumDensity && !stale
                      ? Math.log10(
                          (cal.filmBase?.linearRGB.red ?? 0.78) / cal.maximumDensity.linearRGB.red,
                        ).toFixed(2)
                      : status.densityRange.red.toFixed(2)}
                  </small>
                </div>
                {base === 'frameHighlight' && (
                  <small data-feature="inspector.develop.estimate" className="warn">
                    {t('inspector.develop.estimate')}
                  </small>
                )}
                {status.legacyFallback && (
                  <small data-feature="inspector.develop.fallback" className="warn">
                    {t('inspector.develop.fallback')}
                  </small>
                )}
                {stale && (
                  <small data-feature="inspector.develop.stale" className="warn">
                    {t('inspector.develop.stale')}
                  </small>
                )}
              </>
            )}
            {sharing && (
              <div className="row">
                <small className="grow">{t('ownRange.' + sharing)}</small>
                {sharing !== 'different' && (
                  <Action data-feature="inspector.develop.own-range">
                    {t(sharing === 'shared' ? 'inspector.develop.own-range' : 'ownRange.join')}
                  </Action>
                )}
              </div>
            )}
            {((cal?.filmBase && !cal.filmBase.isRollWhite) || (cal?.maximumDensity && !cal.maximumDensity.isRollWhite)) && (
              <div className={s.two}>
                <B data-feature="inspector.develop.sync" onClick={() => command({ type: 'syncDensity' })} />
                <B
                  data-feature="inspector.develop.auto"
                  onClick={() =>
                    revise('densityCalibration', (v) => ({ ...v, filmBase: undefined, maximumDensity: undefined }))
                  }
                />
              </div>
            )}
            {balanceable(a) && (
              <div className={s.beside} title={t('inspector.develop.headroom.hint')}>
                <Slider
                  data-feature="inspector.develop.headroom"
                  control="whiteHeadroom"
                  value={cal?.whiteHeadroom ?? 1}
                  range={ranges.headroom}
                  reset={1}
                  change={(v, g) =>
                    revise('densityCalibration', (c) => ({ ...c, whiteHeadroom: v > 1 ? v : undefined, isHeadroomAutomatic: undefined }), g)
                  }
                />
                <Action data-feature="inspector.develop.roll-headroom" />
              </div>
            )}
            <Action data-feature="inspector.develop.chart" active={tool === 'colorChecker'} />
            {cal?.colorChart && (
              <>
                <small data-feature="inspector.develop.delta">
                  ΔE {cal.colorChart.uncalibratedMeanDeltaE} → {cal.colorChart.meanDeltaE} · {t('maxDelta')}{' '}
                  {cal.colorChart.maxDeltaE}
                </small>
                <Slider
                  data-feature="inspector.develop.strength"
                  control="chartStrength"
                  value={(cal.crosstalkStrength ?? 1) * 100}
                  range={[0, 100, 1]}
                  reset={100}
                  change={(v, g) => revise('densityCalibration', (c) => ({ ...c, crosstalkStrength: v / 100 }), g)}
                />
                <div className="wrap">
                  <B data-feature="inspector.develop.apply" onClick={() => command({ type: 'syncChart' })} />
                  <B
                    data-feature="inspector.develop.clear"
                    onClick={() =>
                      revise('densityCalibration', (v) => ({ filmBase: v?.filmBase, maximumDensity: v?.maximumDensity }))
                    }
                  />
                </div>
              </>
            )}
            <div data-feature="inspector.paper-response">
              <small>{t('paperResponse.title')}</small>
              <Pick
                compact
                data-feature="inspector.paper-response"
                value={d.paperResponse ?? 'neutral'}
                options={['neutral', 'soft', 'contrasty'] as const}
                format={(value) => t('paperResponse.' + value)}
                change={(paperResponse) => adjust({ paperResponse })}
              />
              <small className="dim">{t('paperResponse.hint')}</small>
            </div>
          </>
        )}
      </Group>
      )}
      <Group panel="stock" title="inspector.develop.stock">
        <Pick
          compact
          disabled={batch}
          data-feature="inspector.develop.stock"
          options={['', ...films.map((film) => film.name), otherFilm]}
          format={(v) => (!v ? t('unknown') : v === otherFilm ? t('film.other') : v)}
          value={roll.filmStock}
          change={(value) =>
            value === otherFilm
              ? command({ type: 'filmStock', action: 'open', rollID: roll.id })
              : command({ type: 'roll', id: roll.id, action: 'stock', value })
          }
        />
        {film?.family && (!film.isBuiltIn || namedStocks.includes(film.name)) && (
          <small>{t(film.family === 'colorNegative' ? 'film.genericColor' : 'film.genericBW')}</small>
        )}
        <B
          data-feature="inspector.develop.recommend"
          disabled={!film?.family}
          onClick={() => command({ type: 'recommend' })}
        />
      </Group>
      <Group panel="preset" title="preset.choose">
        <PresetPicker />
        {amount !== undefined && (
          <Slider data-feature="inspector.preset-amount" value={amount} range={ranges.presetAmount} reset={100}
            label={t('inspector.preset-amount') + ' (%)'}
            change={(presetAmount, group) => command({ type: 'adjust', id: a.id, values: { presetAmount }, group })} />
        )}
        {missing ? (
          <small data-feature="preset.missing" className="warn">
            {t('preset.missing')}
          </small>
        ) : (
          <small className={s.summary}>
            {preset?.summary ? presetText(preset, true) : t('customSettings')}
          </small>
        )}
        <div className="wrap">
          <Action data-feature="preset.save" icon={<Add20Regular />}>
            {t('preset.save')}
          </Action>
          <Action data-feature="preset.import" icon={<ArrowDownload20Regular />} />
          <Action data-feature="preset.export" icon={<ArrowUpload20Regular />} />
          {preset && !preset.isBuiltIn && (
            <>
              <Action data-feature="preset.rename" icon={<Edit20Regular />} />
              <Action data-feature="preset.update" />
              <Action data-feature="preset.delete" icon={<Delete20Regular />} />
            </>
          )}
        </div>
        <div className="wrap">
          <Action data-feature="recipe.share" icon={<QrCode20Regular />}>
            {t('recipe.share')}
          </Action>
          <Action data-feature="recipe.open" icon={<ClipboardPaste20Regular />}>
            {t('recipe.open')}
          </Action>
        </div>
      </Group>
      </fieldset>
      <Versions a={a} />
      <Snapshots a={a} />
      <fieldset className={s.part} disabled={!!a.isLocked}>
      <Group section="tone" title="tone" extra={<Action className="ghost" data-feature="edit.reset" />}>
        <Slider data-feature="inspector.develop.exposure" {...tone('exposure')} />
        <Slider data-feature="inspector.develop.contrast" {...tone('contrast')} />
        <Slider data-feature="inspector.develop.highlights" {...tone('highlights')} />
        <Slider data-feature="inspector.develop.shadows" {...tone('shadows')} />
        <Slider data-feature="inspector.develop.whites" {...tone('whites')} />
        <Slider data-feature="inspector.develop.blacks" {...tone('blacks')} />
        <fieldset className={s.part} disabled={!!d.monochrome?.isEnabled}>
          <Slider data-feature="inspector.develop.saturation" {...tone('saturation')} />
        </fieldset>
        <Slider data-feature="inspector.highlight-roll-off" {...tone('highlightRollOff')} />
        <Slider data-feature="inspector.shadow-roll-off" {...tone('shadowRollOff')} />
      </Group>
      <ToneCurveGroup a={a} />
      <Group section="whiteBalance" title="white" extra={<Action className="ghost" data-feature="edit.test-strip" />}>
        <Slider
          data-feature="inspector.develop.temperature"
          track="linear-gradient(90deg,#60aaff,#ffc171)"
          {...tone('temperature')}
        />
        <Slider
          data-feature="inspector.develop.tint"
          track="linear-gradient(90deg,#6bd5a9,#e97bcc)"
          {...tone('tint')}
        />
        {d.neutralWhiteBalance?.isAutomatic ? (
          <>
            <div className="row">
              <small className="good">{t('inspector.develop.balanced')}</small>
              <B
                className="ghost end"
                data-feature="inspector.develop.remove-balance"
                onClick={() => adjust({ neutralWhiteBalance: undefined })}
              />
            </div>
            <Slider
              data-feature="inspector.develop.balance-strength"
              value={d.neutralWhiteBalance.strength}
              reset={1}
              change={(strength, g) => revise('neutralWhiteBalance', (v) => v && { ...v, strength }, g)}
            />
          </>
        ) : (
          !d.neutralWhiteBalance && filmKind(a) === 'negative' && <Action data-feature="inspector.develop.auto-balance" />
        )}
      </Group>
      </fieldset>
    </div>
  )
}
function EditHistory() {
  const steps = useUI((s) => s.state.editHistory),
    position = useUI((s) => s.state.editPosition ?? 0),
    busy = useUI((s) => !!s.state.batch),
    selected = useUI((s) => !!s.state.selectedAssetID)
  if (!selected && !steps?.length) return null
  return (
    <div data-feature="inspector.history">
      <Group title="inspector.history">
        <div className={s.history}>
          {busy && !!steps?.length && <small role="status">{t('studio.waitForBatch')}</small>}
          {steps?.slice().reverse().map((step) => {
            const name = studioText(step.nameParts)
            const time = new Date((step.date + 978307200) * 1000).toLocaleTimeString(locale)
            const future = step.position > position
            return (
              <button key={step.id} className="ghost" aria-current={step.position === position}
                aria-label={[name, time, future && t('history.future')].filter(Boolean).join(' · ')}
                data-tip={busy ? t('studio.waitForBatch') : name} disabled={busy}
                data-future={future} onClick={() => command({ type: 'jumpToStep', id: step.id })}>
                {step.position === position && <CheckmarkCircle20Filled aria-hidden />}
                <span className="grow">{name}</span>
                <time>{time}</time>
              </button>
            )
          })}
        </div>
      </Group>
    </div>
  )
}

function Versions({ a }: Photo) {
  const items = versions(a, useUI(currentRoll)),
    visible = useUI((s) => s.state.filteredAssets),
    shown = useUI((s) => (comparing(s) ? reference(s) : undefined))
  return (
    <Group title="version.title" extra={<Action data-feature="version.create" icon={<CopyAdd20Regular />} />}>
      <div data-feature="version.list" className={s.snapshots}>
        {items.length < 2 && <small className="dim">{t('version.empty')}</small>}
        {items.length > 1 && items.map((item) => (
          <div key={item.id} className="row" data-active={item.id === a.id}>
            <B
              data-feature="version.select"
              className="ghost"
              label={versionTitle(item)}
              aria-pressed={item.id === a.id}
              disabled={!visible.includes(item.id)}
              onClick={() => void command({ type: 'select', id: item.id, mode: 'single' })}
            >
              <span className={s.version}><Thumbnail a={item} slot="thumbVersion" width={96} /></span>
              <span className="cut">
                {versionTitle(item)}
                <small className="dim">{t(item.isSlide ? 'slide' : item.isConverted ? 'converted' : 'contact.negative')}</small>
              </span>
            </B>
            {item.id !== a.id && (
              <B
                data-feature="version.compare"
                label={t('snapshot.compareNamed', versionTitle(item))}
                icon={<SplitVertical20Regular />}
                active={shown === 'photo:' + item.id}
                onClick={() => compare('wipe', 'photo:' + item.id)}
              />
            )}
          </div>
        ))}
      </div>
    </Group>
  )
}
type Snapshot = NonNullable<FilmAsset['snapshots']>[number]
// Swift encodes keys in no particular order.
const stable = (value: unknown) =>
  JSON.stringify(value, (_, x) => (x && typeof x === 'object' && !Array.isArray(x) ? Object.fromEntries(Object.entries(x).sort()) : x))
const same = (a: unknown, b: unknown) => stable(a) === stable(b)
const matches = (x: Snapshot, a: FilmAsset) =>
  x.isConverted === a.isConverted && filmKind(x) === filmKind(a) && same(x.manualAperture, a.filmAnalysis?.manualAperture) &&
  same(x.adjustments, { ...a.adjustments, healSpots: settled(a) })
const settled = (a: FilmAsset) => {
  const kept = a.adjustments.healSpots?.filter((h) => !h.isPendingReview)
  return kept?.length ? kept : undefined
}
/** The snapshot the photo looks like now. */
export const activeSnapshot = (a: FilmAsset) => a.snapshots?.findLast((x) => matches(x, a))?.id
function Snapshots({ a }: Photo) {
  const items = a.snapshots ?? [],
    active = activeSnapshot(a),
    shown = useUI((s) => (comparing(s) ? reference(s) : undefined))
  const [menu, open] = useState<{ item: Snapshot; point: Position }>()
  const run = (action: 'apply' | 'update' | 'delete', item: Snapshot) =>
    void command({ type: 'snapshot', action, id: item.id })
  return (
    <Group panel="snapshots" title="snapshot.title" extra={<Action data-feature="snapshot.save" icon={<Add20Regular />} />}>
      <div data-feature="snapshot.list" className={s.snapshots}>
        {!items.length && <small className="dim">{t('snapshot.empty')}</small>}
        {items.map((item) => (
          <div key={item.id} className="row" data-active={item.id === active}>
            <B
              data-feature="snapshot.apply"
              className="ghost"
              label={t('snapshot.applyNamed', item.name)}
              onClick={() => run('apply', item)}
            >
              {item.id === active ? <CheckmarkCircle20Filled className="accent" /> : <History20Regular />}
              <span className="cut">
                {item.name}
                <small className="dim">{new Date((item.updatedAt ?? item.createdAt) * 1000 + 978307200000).toLocaleString(locale, { dateStyle: 'medium', timeStyle: 'short' })}</small>
              </span>
            </B>
            <B
              data-feature="snapshot.compare"
              label={t('snapshot.compareNamed', item.name)}
              icon={<SplitVertical20Regular />}
              active={shown === 'snapshot:' + item.id}
              onClick={() => compare('wipe', 'snapshot:' + item.id)}
            />
            <B
              label={t('snapshot.more', item.name)}
              icon={<MoreHorizontal20Regular />}
              onClick={(e) => open(menu ? undefined : { item, point: below(e.currentTarget) })}
            />
          </div>
        ))}
      </div>
      {menu && (
        <Menu point={menu.point} close={() => open(undefined)}>
          <B data-feature="snapshot.update" disabled={menu.item.id === active} onClick={() => run('update', menu.item)} />
          <B
            data-feature="snapshot.rename"
            onClick={() =>
              studioPrompt(
                t('snapshot.rename'),
                (name) => command({ type: 'snapshot', action: 'rename', id: menu.item.id, name }),
                undefined,
                menu.item.name,
              )
            }
          />
          <B data-feature="snapshot.delete" className="danger" onClick={() => run('delete', menu.item)} />
        </Menu>
      )}
    </Group>
  )
}
const swatches = ['#ef5252', '#f88a35', '#f5d145', '#52c76e', '#36cecb', '#5496ff', '#9f78ee', '#ec62ad']
function Mixer({ a }: Photo) {
  const [selected, select] = useState(0)
  const zero = { hue: 0, saturation: 0, luminance: 0 }
  const bands = a.adjustments.colorMixer
  return (
    <div data-feature="inspector.mixer">
      <Group section="mixer" title="inspector.mixer" extra={
        <B icon={<ArrowCounterclockwise20Regular />} label={t('mixer.reset')}
          disabled={!bands?.length} onClick={() => adjust({ colorMixer: [] })} />
      }>
        <div className={s.swatches}>
          {mixerHues.map((hue, i) => (
            <B key={hue} label={t('mixer.' + hue)} active={selected === i} onClick={() => select(i)}>
              <i style={{ background: swatches[i] }} />
            </B>
          ))}
        </div>
        {(['hue', 'saturation', 'luminance'] as const).map((key) => (
          <Slider key={key} label={t('mixer.' + key)} range={ranges.mixer} value={bands?.[selected]?.[key] ?? 0}
            change={(v, group) => revise('colorMixer', (current) => mixerHues.map((_, i) => {
              const band = current?.[i] ?? zero
              return i === selected ? { ...band, [key]: v } : band
            }), group)} />
        ))}
      </Group>
    </div>
  )
}

function Color({ a }: Photo) {
  const d = a.adjustments,
    looks = useUI((s) => s.state.colorLooks),
    [range, setRange] = useState<keyof ThreeWayColorGrading>('shadows')
  const zero = { amount: 0, hueDegrees: 0 },
    neutral = { shadows: zero, midtones: zero, highlights: zero },
    grading = d.colorGrading ?? neutral
  function wheel(name: keyof ThreeWayColorGrading) {
    return {
      value: grading[name],
      active: range === name,
      select: () => setRange(name),
      change: (v: typeof zero, g?: string) => revise('colorGrading', (all) => ({ ...(all ?? neutral), [name]: v }), g),
    }
  }
  const look = looks.find((l) => l.id === d.colorLookID)
  return (
    <div data-feature="inspector.color">
      <Mixer a={a} />
      <Group
        section="grading" title="grade"
        extra={
          <B
            data-feature="inspector.color.reset"
            icon={<ArrowCounterclockwise20Regular />}
            onClick={() => adjust({ colorGrading: undefined })}
          />
        }
      >
        <div className="row" style={{ gap: 16, padding: '8px 0' }}>
          <Wheel data-feature="inspector.color.shadows" {...wheel('shadows')} />
          <Wheel data-feature="inspector.color.midtones" {...wheel('midtones')} />
          <Wheel data-feature="inspector.color.highlights" {...wheel('highlights')} />
        </div>
        <Pick
          data-feature="inspector.color.range"
          value={range}
          options={['shadows', 'midtones', 'highlights'] as const}
          format={(v) => t('inspector.color.' + v)}
          change={setRange}
        />
        <Slider
          data-feature="inspector.color.hue"
          control="gradeHue"
          value={grading[range].hueDegrees}
          range={ranges.hue}
          track="linear-gradient(90deg,#f66,#fe8,#8d8,#8df,#88f,#f8f,#f66)"
          change={(v, g) => wheel(range).change({ ...grading[range], hueDegrees: v }, g)}
        />
        <Slider
          data-feature="inspector.color.amount"
          value={grading[range].amount}
          change={(v, g) => wheel(range).change({ ...grading[range], amount: v }, g)}
        />
      </Group>
      <Group section="lut" title="inspector.color.lut" extra={look && <Badge>{look.cube.size}³</Badge>}>
        <Pick
          compact
          data-feature="inspector.color.lut"
          value={look?.id ?? ''}
          options={['', ...looks.map((l) => l.id)]}
          format={(v) => looks.find((l) => l.id === v)?.name ?? t('noLut')}
          change={(id) => command({ type: 'look', action: 'apply', id: id || undefined })}
        />
        {d.colorLookID && !look && (
          <B data-feature="inspector.color.unlink" onClick={() => adjust({ colorLookID: undefined })} />
        )}
        <div className="row">
          <B
            data-feature="inspector.color.import"
            icon={<ArrowDownload20Regular />}
            onClick={() => pick('cube', (_, paths) => command({ type: 'look', action: 'import', paths }))}
          >
            {t('inspector.color.import')}
          </B>
          <B
            data-feature="inspector.color.delete"
            disabled={!look}
            onClick={() =>
              studioPrompt(
                t('inspector.color.delete'),
                () => command({ type: 'look', action: 'delete', id: look?.id }),
                t('deleteLut'),
              )
            }
          />
        </div>
      </Group>
      <Monochrome a={a} />
      <Group panel="skin" title="inspector.color.skin">
        <Slider
          data-feature="inspector.color.skin"
          value={d.skinProtection ?? 0}
          change={(skinProtection, g) => adjust({ skinProtection }, g)}
        />
        <p>{t('skinHint')}</p>
      </Group>
    </div>
  )
}
const colour: MonochromeSettings = {
  isEnabled: false,
  filter: 'none',
  filterStrength: 1,
  toning: 'none',
  toningStrength: 0.5,
  paperWarmth: 0,
}
const gradeLabels = paperGrades.map((g) => g.label),
  normalGrade = paperGrades.findIndex((g) => g.grade === 2)
function PaperGrade({ mono, set }: { mono: MonochromeSettings; set: (values: Partial<MonochromeSettings>, g?: string) => void }) {
  const advice = useUI((s) => s.state.paperAdvice),
    split = mono.highlightGrade !== undefined,
    index = (grade = 2) => paperGrades.findIndex((g) => g.grade === grade)
  // Grade 2 is stored as nothing.
  const paper = (i: number) => ({ paperGrade: i === normalGrade ? undefined : paperGrades[i].grade }),
    slider = { range: [0, paperGrades.length - 1, 1] as const, reset: normalGrade, labels: gradeLabels }
  return (
    <>
      {split ? (
        <>
          <Slider {...slider} data-feature="inspector.color.highlight-grade" value={index(mono.highlightGrade)}
            change={(i, g) => set({ highlightGrade: paperGrades[Math.round(i)].grade }, g)} />
          <Slider {...slider} data-feature="inspector.color.shadow-grade" value={index(mono.paperGrade)}
            change={(i, g) => set(paper(Math.round(i)), g)} />
        </>
      ) : (
        <Slider {...slider} data-feature="inspector.color.grade" value={index(mono.paperGrade)}
          change={(i, g) => set(paper(Math.round(i)), g)} />
      )}
      <Check data-feature="inspector.color.split-grade" value={split}
        change={(on) => set({ highlightGrade: on ? (mono.paperGrade ?? 2) : undefined })} />
      {advice && <p data-feature="inspector.color.grade-advice">{studioText(advice)}</p>}
      <p>{t('mono.gradeHint')}</p>
    </>
  )
}
function Monochrome({ a }: Photo) {
  const mono = a.adjustments.monochrome ?? colour
  const set = (values: Partial<MonochromeSettings>, g?: string) =>
    revise('monochrome', (v) => ({ ...(v ?? colour), ...values }), g)
  return (
    <Group section="monochrome" title="monochrome">
      <Check
        data-feature="inspector.color.mono"
        value={mono.isEnabled}
        change={(isEnabled) => set({ isEnabled })}
      />
      {mono.isEnabled && (
        <>
          <Pick
            data-feature="inspector.color.filter"
            value={mono.filter}
            options={filters}
            format={(v) => t('mono.filter.' + v)}
            change={(filter) => set({ filter })}
          />
          <p>{t('mono.filterHint.' + mono.filter)}</p>
          {mono.filter !== 'none' && (
            <Slider
              data-feature="inspector.color.filter-strength"
              value={mono.filterStrength}
              reset={colour.filterStrength}
              change={(filterStrength, g) => set({ filterStrength }, g)}
            />
          )}
          <PaperGrade mono={mono} set={set} />
          <Pick
            data-feature="inspector.color.toning"
            value={mono.toning}
            options={tonings}
            format={(v) => t('mono.toning.' + v)}
            change={(toning) => set({ toning })}
          />
          <p>{t('mono.toningHint.' + mono.toning)}</p>
          {mono.toning !== 'none' && (
            <Slider
              data-feature="inspector.color.toning-strength"
              value={mono.toningStrength}
              reset={colour.toningStrength}
              change={(toningStrength, g) => set({ toningStrength }, g)}
            />
          )}
          <Slider
            data-feature="inspector.color.paper"
            value={mono.paperWarmth}
            range={ranges.paper}
            track="linear-gradient(90deg,#b8d6f5,#e8e8e8,#f2d199)"
            change={(paperWarmth, g) => set({ paperWarmth }, g)}
          />
          <p>{t('monoHint')}</p>
        </>
      )}
    </Group>
  )
}
function Local({ a }: Photo) {
  const d = a.adjustments,
    w = d.neutralWhiteBalance?.isAutomatic ? undefined : d.neutralWhiteBalance,
    masks = d.localAdjustments ?? [],
    maskID = useUI((s) => s.mask),
    m = masks.find((m) => m.id === maskID) ?? masks[0],
    partIndex = useUI((s) => Math.min(s.maskPart ?? 0, m ? parts(m).length - 1 : 0)),
    part = m && parts(m)[partIndex],
    mode = useUI((s) => s.tool)
  function update(change: (item: RadialLocalAdjustment) => Partial<RadialLocalAdjustment>, g?: string) {
    revise('localAdjustments', (all) => all?.map((item) => (item.id === m.id ? { ...item, ...change(item) } : item)), g)
  }
  function geometry(key: 'x' | 'y' | 'radiusX' | 'radiusY' | 'feather') {
    const center = key === 'x' || key === 'y',
      radius = key.startsWith('radius')
    return {
      value: center ? part.shape.center[key] : part.shape[key],
      reset: center ? 0.5 : key === 'radiusX' ? 0.24 : key === 'radiusY' ? 0.32 : 0.55,
      range: radius ? ranges.localRadius : ranges.amount,
      change: (v: number, g?: string) =>
        editPart(m.id, partIndex, { shape: { ...part.shape, ...(center ? { center: { ...part.shape.center, [key]: v } } : { [key]: v }) } }, g),
    }
  }
  function tone(key: 'exposure' | 'contrast' | 'saturation' | 'temperature' | 'tint') {
    const linear = key === 'exposure' && m.tone.exposureModel === 'linearV1'
    return {
      value: m.tone[key],
      range: linear ? ranges.localEV : ranges.highlights,
      control: linear ? 'localExposure' : undefined,
      change: (v: number, g?: string) => update(({ tone }) => ({ tone: { ...tone, [key]: v } }), g),
    }
  }
  return (
    <div data-feature="inspector.local">
      <Group section="local" title="local" extra={mode !== 'none' && <Action data-feature="edit.finish" />}>
        <div className={s.two}>
          <Action data-feature="inspector.local.sample" active={mode === 'neutralWhiteBalance'} />
          <Action data-feature="inspector.local.grey-pair" active={mode === 'greyPair'} />
        </div>
        <Action data-feature="inspector.local.add" />
        <div className={s.two}>
          <Action data-feature="inspector.local.edges" />
          <Action data-feature="inspector.local.print-map" />
        </div>
        {!developed(a) && <small>{t('convertFirst')}</small>}
        {mode === 'neutralWhiteBalance' && (
          <B
            data-feature="inspector.local.center"
            onClick={() => {
              void command({ type: 'sample', mode, points: [{ x: 0.5, y: 0.5 }] })
              ui({ tool: 'none' })
            }}
          />
        )}
        {w && (
          <>
            <small data-feature="inspector.local.gains">
              X {w.point.x.toFixed(2)} · Y {w.point.y.toFixed(2)} · RGB{' '}
              {Object.values(w.gains)
                .map((v) => v.toFixed(2))
                .join(' / ')}
            </small>
            <Slider
              data-feature="inspector.local.wb"
              value={w.strength}
              reset={1}
              change={(strength, g) => revise('neutralWhiteBalance', (v) => ({ ...(v ?? w), strength }), g)}
            />
            <B
              data-feature="inspector.local.clear"
              onClick={() => adjust({ neutralWhiteBalance: undefined })}
            />
          </>
        )}
        {m && (
          <>
            <div className="wrap" data-feature="inspector.local.select">
              {masks.map((item, index) => (
                <B
                  key={item.id}
                  active={m === item}
                  onClick={() => ui({ mask: item.id, maskPart: 0, tool: 'radialMask' })}
                >
                  {t('studio.maskName', index + 1)}
                </B>
              ))}
            </div>
            <div className="row">
              <Check
                data-feature="inspector.local.enable"
                value={m.isEnabled}
                change={(isEnabled) => update(() => ({ isEnabled }))}
              />
              <B
                data-feature="inspector.local.delete"
                icon={<Delete20Regular />}
                onClick={() => {
                  revise('localAdjustments', (all) => all?.filter((item) => item.id !== m.id))
                  ui({ mask: undefined, maskPart: 0, tool: masks.length > 1 ? 'radialMask' : 'none' })
                }}
              />
            </div>
            <MaskControls entry={m} />
            {part.kind === 'radial' && (
              <>
                <Slider data-feature="inspector.local.x" {...geometry('x')} />
                <Slider data-feature="inspector.local.y" {...geometry('y')} />
                <Slider data-feature="inspector.local.rx" {...geometry('radiusX')} />
                <Slider data-feature="inspector.local.ry" {...geometry('radiusY')} />
                <Slider data-feature="inspector.local.feather" {...geometry('feather')} />
              </>
            )}
            <hr />
            <div className="row">
              <h3 className="grow">{t('maskTone')}</h3>
              <B
                data-feature="inspector.local.reset"
                icon={<ArrowCounterclockwise20Regular />}
                onClick={() =>
                  update(() => ({
                    tone: {
                      exposure: 0,
                      contrast: 0,
                      temperature: 0,
                      tint: 0,
                      saturation: 0,
                      exposureModel: 'linearV1',
                    },
                  }))
                }
              />
            </div>
            <Slider data-feature="inspector.local.exposure" {...tone('exposure')} />
            <Slider data-feature="inspector.local.contrast" {...tone('contrast')} />
            <Slider data-feature="inspector.local.saturation" {...tone('saturation')} />
            <Slider data-feature="inspector.local.temperature" {...tone('temperature')} />
            <Slider data-feature="inspector.local.tint" {...tone('tint')} />
          </>
        )}
      </Group>
      <Dust a={a} />
    </div>
  )
}
function Dust({ a }: Photo) {
  const d = a.adjustments,
    spots = d.healSpots ?? [],
    id = useUI((s) => s.spot),
    h = spots.find((p) => p.id === id),
    brush = useUI((s) => s.brush),
    mode = useUI((s) => s.mode),
    dustView = useUI((s) => !!s.dustView),
    sensitivity = useUI((s) => s.sensitivity),
    ir = useUI((s) => s.state.metadata[a.id].mayHaveInfraredChannel),
    shortSide = useUI((s) => Math.min(s.state.metadata[a.id].pixelWidth, s.state.metadata[a.id].pixelHeight)),
    editing = useUI((s) => s.tool === 'healSpots')
  const update = (values: HealProperties, group?: string) =>
    command({ type: 'heal', assetID: a.id, action: 'properties', id, values, group })
  const shared = useUI((s) => locked(s, a.id, true))
  return (
    <fieldset data-section="healSpots" disabled={shared}>
      <Group section="dust" title="dust" extra={<Badge>{spots.length}</Badge>}>
        <div className={s.two}>
          <Action
            data-feature="heal.brush"
            active={editing}
            label={t(editing ? 'edit.finish' : 'heal.brush')}
          />
          {ir ? <Action data-feature="heal.infrared" /> : <Action data-feature="heal.detect" />}
        </div>
        <Slider
          data-feature="heal.size"
          control="brushRadius"
          shortSide={shortSide}
          value={brush}
          logarithmic
          range={ranges.brush}
          reset={brushDefault}
          change={(brush) => command({type: 'preferences', values: {brush}})}
        />
        <Pick
          data-feature="heal.mode"
          options={['heal', 'clone'] as const}
          value={mode}
          change={(mode) => ui({ mode })}
        />
        <Slider
          data-feature="heal.sensitivity"
          value={sensitivity}
          reset={0.5}
          change={(sensitivity) => command({type: 'preferences', values: {sensitivity}})}
        />
        <Slider
          data-feature="heal.chroma-noise"
          value={d.chromaNoiseReduction ?? 0}
          reset={0}
          change={(chromaNoiseReduction, group) => adjust({ chromaNoiseReduction }, group)}
        />
        {editing && <Check data-feature="heal.contrast" value={dustView} change={(dustView) => ui({ dustView })} />}
        {spots.some((h) => h.isPendingReview) && (
          <>
            {spots.some((h) => h.isPendingReview && h.points.length > 1) && (
              <small data-feature="heal.strokes">{t('heal.strokes')}</small>
            )}
            {editing ? (
              <small className="warn">{t('review')}</small>
            ) : (
              <Action data-feature="heal.brush" label={t('showDust')} />
            )}
            <div className={s.two}>
              <B
                data-feature="heal.accept"
                onClick={() => command({ type: 'heal', assetID: a.id, action: 'accept' })}
              />
              <B
                data-feature="heal.discard"
                onClick={() => command({ type: 'heal', assetID: a.id, action: 'discard' })}
              />
            </div>
          </>
        )}
        {h && (
          <>
            <hr />
            <div className="row">
              <Check
                data-feature="heal.enable"
                value={h.isEnabled}
                change={(isEnabled) => update({ isEnabled })}
              />
              <Action data-feature="heal.delete" icon={<Delete20Regular />} />
            </div>
            <Pick
              data-feature="heal.method"
              options={['heal', 'clone'] as const}
              value={h.mode}
              change={(mode) => update({ mode })}
            />
            <Slider
              data-feature="heal.radius"
              control="spotRadius"
              shortSide={shortSide}
              logarithmic
              range={ranges.radius}
              reset={brushDefault}
              value={h.radius}
              change={(radius, g) => update({ radius }, g)}
            />
            <Slider
              data-feature="heal.feather"
              value={h.feather}
              reset={0.35}
              change={(feather, g) => update({ feather }, g)}
            />
            <Slider
              data-feature="heal.opacity"
              value={h.opacity}
              reset={1}
              change={(opacity, g) => update({ opacity }, g)}
            />
            <B
              data-feature="heal.source"
              onClick={() => command({ type: 'heal', assetID: a.id, action: 'repick', id: h.id })}
            />
          </>
        )}
        {spots.length > 0 && (
          <div className={s.two}>
            <B
              data-feature="heal.automatic"
              onClick={() => command({ type: 'heal', assetID: a.id, action: 'removeDetected' })}
            />
            <B data-feature="heal.all" onClick={() => command({ type: 'heal', assetID: a.id, action: 'clear' })} />
          </div>
        )}
        <p>{t('healHint')}</p>
      </Group>
    </fieldset>
  )
}
export function Ratio({ a }: Photo) {
  const near = useUI((s) => s.state.nearCropFormat)
  const choices = cropChoices(near)
  const value = cropPreset(a.adjustments.crop) ?? 'original'
  return (
    <span data-feature="inspector.frame.formats" style={{ maxWidth: 152 }} title={cropTitle(value, near)}>
      <Pick
        data-feature="inspector.frame.ratio"
        compact
        options={choices.map((o) => o.id)}
        groups={[
          { label: t('crop.film') + (near ? ' · ' + t(near) + ' ' + t('crop.near') : ''), options: choices.filter((o) => o.size).map((o) => o.id) },
          { label: t('crop.paper'), options: choices.filter((o) => !o.size).map((o) => o.id) },
        ]}
        optionTitle={(id) => cropTitle(id, near)}
        value={value}
        change={cropTo}
      />
    </span>
  )
}
/** The frame whose film edge the photos of this roll are shown in. */
function RollEdge({ roll }: { roll: FilmRoll }) {
  const edge = useUI((s) => s.state.filmEdge)
  const missing = useUI((s) => s.state.missingOriginals)
  const [format, setFormat] = useState<(typeof filmEdgeFormats)[number]>(edge?.sourceFormat ?? filmEdgeFormats[0])
  const [picking, setPicking] = useState(false)
  useEffect(() => {
    setFormat(edge?.sourceFormat ?? filmEdgeFormats[0])
    setPicking(false)
  }, [roll.id, edge?.sourceFormat, edge?.sourceAssetID])
  if (!edge) return null
  const { measurement, sourceAssetID, sourceAvailable, candidates } = edge
  const plain = format === 'unperforated120'
  const source = roll.assets.find((asset) => asset.id === sourceAssetID)
  const frames = candidates.flatMap((id) => roll.assets.find((asset) => asset.id === id) ?? [])
  const note =
    edge.blocked
      ? t('filmEdge.reason.' + edge.blocked)
      : measurement.phase === 'refused'
      ? measurement.reason
        ? t('filmEdge.reason.' + measurement.reason)
        : measurement.warning
      : sourceAssetID && !sourceAvailable
        ? t('filmEdge.sourceMissing')
        : undefined
  return (
    <div className="stack" data-feature="frame.roll-edge" data-phase={measurement.phase}>
      <Pick data-feature="frame.roll-edge-format" value={format}
        options={filmEdgeFormats} change={setFormat} format={(kind) => t('filmEdge.format.' + kind)}
        disabled={!!edge.blocked || measurement.phase === 'measuring'} />
      {measurement.phase === 'measuring' ? (
        <div className="row" role="status">
          <progress aria-label={t('filmEdge.measuring')} value={measurement.progress || undefined} max={1} />
          <span className="grow">{t('filmEdge.measuring')}</span>
          <B onClick={() => void command({ type: 'filmEdge', action: 'cancelMeasurement' })}>{t('filmEdge.cancel')}</B>
        </div>
      ) : sourceAssetID ? (
        <div className="row">
          <span className={s.edgeSource}>{source && <Thumbnail a={source} width={72} slot="filmEdgeSource" />}</span>
          <span className="cut grow">{edge.sourceFormat && t('filmEdge.format.' + edge.sourceFormat)} {source?.filename}</span>
          <B disabled={!!edge.blocked} onClick={() => setPicking(true)}>{t('filmEdge.change')}</B>
          <B disabled={!!edge.blocked} onClick={() => void command({ type: 'filmEdge', action: 'clearSource' })}>{t('filmEdge.remove')}</B>
        </div>
      ) : (
        <B disabled={!!edge.blocked} onClick={() => setPicking(true)}>{t(plain ? 'filmEdge.pick120' : 'filmEdge.pick')}</B>
      )}
      {note && <small className="warn" role="status">{note}</small>}
      {picking && (
        <Sheet title={t('filmEdge.picker.title')} close={() => setPicking(false)} width={560}>
          <p>{t(plain ? 'filmEdge.picker.hint120' : 'filmEdge.picker.hint')}</p>
          {!frames.length && <p role="status">{t('filmEdge.reason.noCandidate')}</p>}
          <div className={s.edgeFrames}>
            {frames.map((asset) => (
              <button
                type="button"
                key={asset.id}
                disabled={missing.includes(asset.id)}
                onClick={() => {
                  void command({ type: 'filmEdge', action: 'chooseSource', sourceID: asset.id, format })
                  setPicking(false)
                }}
              >
                <Thumbnail a={asset} width={150} slot="filmEdgePicker" />
                <span className="cut">{asset.filename}</span>
                {missing.includes(asset.id) && <small>{t('filmEdge.reason.offline')}</small>}
              </button>
            ))}
          </div>
        </Sheet>
      )}
    </div>
  )
}
function Frame({ a }: Photo) {
  const batch = useUI((s) => !!s.state.batch)
  const stateEdgeBlock = useUI((s) => s.state.filmEdge?.blocked)
  const r = useUI(currentRoll)!,
    p = r.flatFieldProfile
  const d = a.adjustments,
    edge = d.filmEdgeChoice ?? (d.preserveSprockets ? 'own' : 'none'),
    analysis = a.filmAnalysis,
    whole = useUI((s) => s.state.wholePicture),
    tool = useUI((s) => s.tool),
    overlay = useUI((s) => s.overlay)
  /** Named after the sides one sees, on the upright scan. */
  function inset(edge: Edge) {
    const { x, y, width, height } = whole ? around(whole.frame) : frame,
      values = { left: x, right: 1 - x - width, top: y, bottom: 1 - y - height },
      opposite = { left: 'right', right: 'left', top: 'bottom', bottom: 'top' } as const
    return {
      value: Math.round(values[edge] * 1000) / 1000,
      control: 'inset' + edge[0].toUpperCase() + edge.slice(1),
      range: [0, 1 - values[opposite[edge]] - 0.06, 0.001] as const,
      reset: edge === 'left' || edge === 'right' ? frame.x : frame.y,
      change: (value: number, group?: string) => void command({ type: 'aperture', edge, value, group }),
    }
  }
  return (
    <div data-feature="inspector.frame">
      {a.isSlide ? (
        <Group panel="aperture" title="inspector.frame.analysis"><p>{t('slide.frame')}</p></Group>
      ) : (
      <div data-feature="inspector.frame.analysis">
        <Group
          panel="aperture" title="inspector.frame.analysis"
          extra={
            analysis && (
              <span className={analysis.confidence > 0 ? 'dim' : 'warn'} data-feature="inspector.frame.confidence">
                {Math.round(analysis.confidence * 100)}%
              </span>
            )
          }
        >
          {analysis && (
            // Always two lines: numbers of another length must not move the
            // controls below away from the pointer.
            <small className={s.measured}>
              <span className="cut">
                {t('samples', analysis.filmBaseSampleCount)} · RGB{' '}
                {Object.values(analysis.filmBase)
                  .map((v) => Math.round(v * 255))
                  .join(' / ')}
              </span>
              <span className="cut">
                {analysis.low.red.toFixed(3)} – {analysis.high.red.toFixed(3)}
              </span>
            </small>
          )}
          <Action primary data-feature="inspector.frame.fit" />
          <div className={s.two}>
            <Action data-feature="inspector.frame.manual" active={tool === 'aperture'} />
            <Action data-feature="inspector.frame.bounds" active={overlay} />
            <Action data-feature="inspector.frame.auto" />
            <Action data-feature="inspector.frame.reanalyze" />
          </div>
          {tool === 'aperture' && (
            <>
              <Slider data-feature="inspector.frame.left" {...inset('left')} />
              <Slider data-feature="inspector.frame.top" {...inset('top')} />
              <Slider data-feature="inspector.frame.right" {...inset('right')} />
              <Slider data-feature="inspector.frame.bottom" {...inset('bottom')} />
            </>
          )}
        </Group>
      </div>
      )}
      <Group
        panel="geometry" title="geometry"
        extra={
          <B
            data-feature="inspector.frame.reset"
            icon={<ArrowCounterclockwise20Regular />}
            onClick={() => execute('inspector.frame.reset')}
          />
        }
      >
        <div className="row">
          <Action data-feature="preview.hud.rotate-left" icon={<ArrowRotateCounterclockwise20Regular />} />
          <Action data-feature="preview.hud.rotate-right" icon={<ArrowRotateClockwise20Regular />} />
          <Action data-feature="preview.hud.flip" icon={<FlipHorizontal20Regular />} />
          <Action data-feature="preview.compare" icon={<DarkTheme20Regular />} />
          <Action data-feature="inspector.frame.level" />
          <Action data-feature="inspector.frame.line" active={tool === 'straightenLine'} />
        </div>
        <Slider
          data-feature="inspector.frame.straighten"
          control="straighten"
          value={Math.round((d.straightenDegrees ?? 0) * 10) / 10}
          range={ranges.straightenDegrees}
          change={(straightenDegrees, g) => adjust({ straightenDegrees }, g)}
        />
        <Slider
          data-feature="inspector.frame.vertical"
          value={d.keystoneVertical ?? 0}
          range={ranges.keystoneVertical}
          change={(keystoneVertical, g) => adjust({ keystoneVertical }, g)}
        />
        <Slider
          data-feature="inspector.frame.horizontal"
          value={d.keystoneHorizontal ?? 0}
          range={ranges.keystoneHorizontal}
          change={(keystoneHorizontal, g) => adjust({ keystoneHorizontal }, g)}
        />
        <Action data-feature="inspector.frame.split" />
      </Group>
      <div data-section="crop">
        <Group panel="crop" title="inspector.frame.crop" extra={can('inspector.frame.crop') && <Ratio a={a} />}>
          <div className="wrap">
            <Action
              data-feature="inspector.frame.crop"
              active={tool === 'crop'}
              label={t(tool === 'crop' ? 'edit.finish' : 'inspector.frame.crop')}
            />
            <Action data-feature="inspector.frame.orientation" />
            <Action data-feature="inspector.frame.clear" />
          </div>
          {!a.isSlide && (
            <div className="stack" data-panel="sprockets">
              <Pick
                data-feature="inspector.frame.sprockets"
                label={t('filmEdge.choice')}
                value={edge}
                disabled={!!stateEdgeBlock}
                options={['none', 'own', 'roll'] as const}
                format={(value) => t('filmEdge.choice.' + value)}
                change={(choice) => void command({ type: 'filmEdge', action: 'setChoice', choice })}
              />
              <p>{t('filmEdge.hint.' + edge)}</p>
              {edge === 'roll' ? <RollEdge roll={r} /> : stateEdgeBlock && <small role="status">{t('filmEdge.reason.' + stateEdgeBlock)}</small>}
              <Pick
                data-feature="inspector.frame.border"
                value={d.borderTone}
                options={['warmWhite', 'charcoal', 'transparent'] as const}
                change={(borderTone) => adjust({ borderTone })}
              />
            </div>
          )}
        </Group>
      </div>
      {/* The whole roll changes with it. */}
      <fieldset disabled={batch}>
      <Group panel="flatField" title="flat">
        {p ? (
          <>
            <small data-feature="inspector.frame.profile">
              {p.sourceFilename} · {p.sourcePixelWidth}×{p.sourcePixelHeight} · {p.gridWidth}×{p.gridHeight} ·{' '}
              {p.diagnostics.maximumCompensationEV} EV
            </small>
            <Check
              data-feature="inspector.frame.enable"
              value={p.isEnabled}
              change={(v) => command({ type: 'roll', id: r.id, action: v ? 'enable' : 'disable' })}
            />
            <div className={s.two}>
              <B
                data-feature="inspector.frame.replace"
                onClick={() => rollAction('inspector.frame.replace', r)}
              />
              <B
                data-feature="inspector.frame.remove"
                onClick={() => rollAction('inspector.frame.remove', r)}
              />
            </div>
          </>
        ) : (
          <B data-feature="inspector.frame.flat" onClick={() => rollAction('inspector.frame.flat', r)} />
        )}
        {p && <B label={t('light.show')} disabled={!can('rig.light')} onClick={() => execute('rig.light')} />}
        <B label={t('command.scanRigs')} onClick={() => execute('rig.setup')} />
        <p>{t('flatHint')}</p>
      </Group>
      </fieldset>
    </div>
  )
}
export const date = (seconds: number) =>
  new Date((seconds + 978307200) * 1000).toLocaleString(locale, {
    dateStyle: 'medium',
    timeStyle: 'short',
    timeZone: 'UTC',
  })
function ArchiveInput({ roll, field }: { roll: FilmRoll; field: RollArchiveField }) {
  const [draft, setDraft] = useState<string>()
  const saved = String(roll[field] ?? '')
  const key = 'archive.' + field
  function commit() {
    setDraft(undefined)
    if (draft === undefined || draft === saved) return
    const target = { type: 'rollArchive', rollID: roll.id, field } as const
    if (field === 'ratedISO') {
      const digits = draft.trim()
      const iso = Number(digits)
      const ratedISO = /^[+-]?\d+$/.test(digits) && Number.isSafeInteger(iso) ? iso : undefined
      void command({ ...target, ratedISO })
    } else {
      void command({ ...target, [field]: draft })
    }
  }
  const props = {
    name: field,
    placeholder: t(key + '.example'),
    value: draft ?? saved,
    onChange: (e: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => setDraft(e.target.value),
    onBlur: commit,
    onKeyDown: (e: KeyboardEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
        e.preventDefault()
        e.currentTarget.blur()
      }
    },
  }
  return (
    <label>
      {t(key)}
      {field === 'rollNotes' ? (
        <textarea rows={2} {...props} />
      ) : (
        <input type="text" inputMode={field === 'ratedISO' ? 'numeric' : undefined} {...props} />
      )}
    </label>
  )
}

/** Nobody writes records in the trash, during a batch or in a protected library. */
const recordsHeld = ({ state }: { state: StudioState }) =>
  !!state.batch || state.selectedSection === 'trash' || ['locked', 'damaged', 'readonly'].includes(state.protection ?? '')

function RollArchive({ roll }: { roll: FilmRoll }) {
  const disabled = useUI(recordsHeld)
  const shows = useUI(() => can('photo.show-roll')),
    trash = useUI((s) => s.state.selectedSection === 'trash')
  return (
    <Group title="inspector.info.roll-archive">
      <div className="row">
        <small className="cut grow" data-tip={roll.name}>{roll.name}</small>
        <B
          data-feature="photo.show-roll"
          icon={<ArrowCircleRight20Regular />}
          label={t(shows ? 'command.goToRoll' : trash ? 'studio.restoreFirst' : 'studio.alreadyInRoll')}
          disabled={!shows}
          onClick={() => execute('photo.show-roll')}
        />
      </div>
      <fieldset
        disabled={disabled}
        className={s.archive}
        data-feature="inspector.info.roll-archive"
        aria-label={t('inspector.info.roll-archive')}
      >
        <ArchiveInput roll={roll} field="filmCamera" />
        <ArchiveInput roll={roll} field="filmLens" />
        <ArchiveInput roll={roll} field="ratedISO" />
        <ArchiveInput roll={roll} field="rollNotes" />
      </fieldset>
    </Group>
  )
}

function Info({ a }: Photo) {
  const r = useUI(currentRoll)!,
    m = useUI((s) => s.state.metadata[a.id]),
    changed = useUI((s) => s.state.changedExports.includes(a.id))
  return (
    <div data-feature="inspector.info">
      <RollArchive key={r.id} roll={r} />
      <Processing key={r.id + '.processing'} roll={r} group={Group} />
      <FrameRecord group={Group} />
      <Words a={a} group={Group} />
      <Group
        title="inspector.info.metadata"
        extra={
          <Action
            data-feature="inspector.info.favorite"
            disabled={!can('contact.favorite')}
            icon={a.isFavorite ? <Heart20Filled /> : <Heart20Regular />}
            onClick={() => execute('contact.favorite')}
          />
        }
      >
        <strong className="cut" data-tip={a.filename}>{a.filename}</strong>
        {a.sourceAssetID && (
          <small data-feature="inspector.info.virtual">
            {t('inspector.info.virtual')} {a.sourceFrameIndex} · {get().assets.get(a.sourceAssetID)?.filename}
          </small>
        )}
        <fieldset disabled={!can('contact.favorite')}>
          <Rating
            data-feature="inspector.info.rating"
            value={a.rating}
            change={(rating) => mark({ rating })}
          />
          <Colors
            data-feature="inspector.info.label"
            value={a.colorLabel}
            change={(colorLabel) => mark({ colorLabel })}
          />
        </fieldset>
        <dl data-feature="inspector.info.metadata">
          {Object.entries({
            'library.roll': r.name,
            'inspector.develop.stock': r.filmStock || t('unknown'),
            format: a.filename.split('.').pop()?.toUpperCase(),
            dimensions: m.pixelWidth + ' × ' + m.pixelHeight,
            body: m.camera || t('studio.camera'),
            lens: m.lens || t('studio.lens'),
            focal: m.focalLengthMM ? t('millimeters', m.focalLengthMM) : '—',
            aperture: m.apertureFNumber ? 'ƒ/' + m.apertureFNumber : '—',
            ISO: m.isoSpeed ?? '—',
            captured: a.capturedAt ? date(a.capturedAt) : '—',
            importDate: date(a.importedAt),
            geometry:
              (a.adjustments.rotationQuarterTurns ?? 0) * 90 +
              '°' +
              (a.adjustments.isHorizontallyFlipped ? ' · ' + t('preview.hud.flip') : ''),
          }).map(([k, v]) => (
            <div key={k}>
              <dt>{t(k)}</dt>
              <dd>{v}</dd>
            </div>
          ))}
        </dl>
        <dl data-feature="inspector.info.exported">
          <div>
            <dt>{t('inspector.info.exported')}</dt>
            <dd>{a.lastExport ? date(a.lastExport.date) : t('export.state.never')}</dd>
          </div>
        </dl>
        {changed && <small className="warn">{t('export.state.changed')}</small>}
        {a.lastExport && (
          <B
            data-feature="inspector.info.exported-file"
            data-tip={displayPath(a.lastExport.url)}
            onClick={() => command({ type: 'prepareExport', reveal: a.id })}
          />
        )}
        <p data-feature="inspector.info.path" style={{ userSelect: 'text' }}>
          {displayPath(a.url)}
        </p>
        <div className="wrap">
          <Action data-feature="contact.reveal" />
          <Action data-feature="library.relink" />
        </div>
      </Group>
    </div>
  )
}

/** What somebody typed: Chinese and Western commas, semicolons and new lines all separate. */
export const splitKeywords = (text: string) => text.split(/[,，、;；\n]/).map((x) => x.trim()).filter(Boolean)
const sameKeyword = (a: string, b: string) => a.normalize('NFKC').toLowerCase() === b.normalize('NFKC').toLowerCase()

function Words({ a, group: Group }: { a: FilmAsset; group: (props: { title: string; panel?: string; extra?: ReactNode; children: ReactNode }) => ReactNode }) {
  const selection = useUI((s) => s.state.selectedAssetIDs),
    assets = useAssets(),
    disabled = useUI(recordsHeld)
  const [menu, open] = useState<{ keyword: string; point: Position }>()
  const chosen = selection.map((id) => assets.get(id)).filter((x): x is FilmAsset => !!x)
  // The photo in view stands alone while it is not part of a selection.
  const photos = chosen.length > 1 && chosen.some((x) => x.id === a.id) ? chosen : [a],
    id = photos.length > 1 ? undefined : a.id
  const text = (field: 'title' | 'caption') => {
    const mixed = photos.some((x) => (x[field] ?? '') !== (photos[0][field] ?? ''))
    return { mixed, value: mixed ? '' : (photos[0][field] ?? '') }
  }
  const title = text('title'),
    caption = text('caption')
  // The field holds what the photos share. Each photo keeps its other keywords.
  const shared = (photos[0].keywords ?? []).filter((k) => photos.every((x) => x.keywords?.some((other) => sameKeyword(other, k)))),
    mixed = photos.some((x) => (x.keywords ?? []).join('\0') !== (photos[0].keywords ?? []).join('\0'))
  const used = [...new Set(get().state.rolls.flatMap((r) => r.assets.flatMap((x) => x.keywords ?? [])))]
    .sort((x, y) => x.localeCompare(y))
    .filter((k) => !shared.some((x) => sameKeyword(x, k)))
  const set = (values: { title?: string; caption?: string; keywords?: string[]; addKeywords?: string[]; removeKeywords?: string[] }) =>
    void command({ type: 'words', action: 'set', ...values, id })
  const saveKeywords = (typed: string) => {
    const keywords = splitKeywords(typed)
    if (id) return set({ keywords })
    const addKeywords = keywords.filter((k) => !shared.some((x) => sameKeyword(x, k))),
      removeKeywords = shared.filter((k) => !keywords.some((x) => sameKeyword(x, k)))
    if (addKeywords.length || removeKeywords.length) set({ addKeywords, removeKeywords })
  }
  const chip = (keyword: string, tip: string, mark: ReactNode, act: () => void) => (
    <B
      key={keyword}
      data-feature="inspector.info.keyword-chips"
      title={t(tip)}
      aria-label={keyword + ', ' + t(tip)}
      onClick={act}
      onContextMenu={(e) => {
        e.preventDefault()
        open({ keyword, point: { x: e.clientX, y: e.clientY } })
      }}
    >
      <span className="cut">{keyword}</span>
      {mark}
    </B>
  )
  return (
    <Group panel="words" title="words.group">
      <fieldset disabled={disabled} data-feature="inspector.info.words" className={s.words} key={photos.map((x) => x.id).join()}>
        <WordInput name="words.title" {...title} save={(title) => set({ title })} />
        <WordInput name="words.caption" {...caption} lines={2} save={(caption) => set({ caption })} />
        <WordInput name="words.keywords" value={shared.join(', ')} mixed={mixed} save={saveKeywords} />
        {(shared.length > 0 || used.length > 0) && (
          <div className="wrap" role="group" aria-label={t('words.keywords')}>
            {shared.map((k) => chip(k, 'words.removeOne', <Dismiss12Regular />, () => set({ removeKeywords: [k] })))}
            {used.slice(0, 8).map((k) => chip(k, 'words.addOne', <Add12Regular />, () => set({ addKeywords: [k] })))}
          </div>
        )}
        <small className="dim">{t('words.hint')}</small>
        <B data-feature="inspector.info.sidecar" onClick={() => void command({ type: 'words', action: 'readSidecar', id })}>{t('words.readSidecar')}</B>
      </fieldset>
      {menu && (
        <Menu point={menu.point} close={() => open(undefined)}>
          <B data-feature="inspector.info.keyword-rename-delete" label={t('words.renameEverywhere')} onClick={() => {
            open(undefined)
            void command({ type: 'words', action: 'renamePrompt', old: menu.keyword })
          }} />
          <B data-feature="inspector.info.keyword-rename-delete" label={t('words.deleteEverywhere')} onClick={() => {
            open(undefined)
            void command({ type: 'words', action: 'delete', old: menu.keyword })
          }} />
        </Menu>
      )}
    </Group>
  )
}

/** Keeps what is typed until the field is left. Without a draft it follows undo and other edits. */
function WordInput({ name, value, mixed, lines, save }: { name: string; value: string; mixed: boolean; lines?: number; save: (text: string) => void }) {
  const [draft, setDraft] = useState<string>()
  const props = {
    'aria-label': t(name),
    placeholder: mixed ? t('words.mixed') : undefined,
    value: draft ?? value,
    onChange: (e: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => setDraft(e.target.value),
    onBlur: () => {
      setDraft(undefined)
      if (draft !== undefined && draft !== value) save(draft)
    },
    onKeyDown: (e: KeyboardEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
        e.preventDefault()
        e.currentTarget.blur()
      }
    },
  }
  return (
    <label>
      {t(name)}
      {lines ? <textarea rows={lines} {...props} /> : <input type="text" {...props} />}
    </label>
  )
}
