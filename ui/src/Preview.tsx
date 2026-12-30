import { useCurveTool } from './ToneCurve'
import { useLayoutEffect, useEffect, useMemo, useRef, useState, type PointerEvent } from 'react'
import {
  ChevronLeft20Regular,
  ChevronRight20Regular,
  ArrowRotateCounterclockwise20Regular,
  ArrowRotateClockwise20Regular,
  FlipHorizontal20Regular,
  Crop20Regular,
  Eraser20Regular,
  Ruler20Regular,
  ZoomIn20Regular,
  ZoomOut20Regular,
  Heart20Regular,
  ImageAdd20Regular,
  Crop20Filled,
  Eraser20Filled,
  Ruler20Filled,
  Heart20Filled,
  ImageMultiple20Regular,
  FolderProhibited20Regular,
  SplitVertical20Regular,
  Target20Filled,
  Target20Regular,
  LayoutColumnTwo20Regular,
  FullScreenMaximize20Regular,
  Info16Regular,
  Dismiss16Regular,
} from '@fluentui/react-icons'
import { get, ui, useUI, isEmpty, client, current, command, fail, notice, subscribeDraft, held } from './store'
import { mark, execute, can, cropKeys, nudgeCorner, rowLabel } from './commands'
import { GuideLink } from './Guide'
import { Action } from './Action'
import { t, toolSummary } from './i18n'
import { B, clamp, Rating, Menu, Dot, Colors, Pick, below, composing, type Position } from './design/Controls'
import { upload } from './bridge/client'
import type { FirstRollAction } from './bridge/generated/studio'
import type { CropGrip, CropGuide, CropGuideLine, FilmAsset, FilmEdgeMountState, NormalizedPoint as Point, PictureMap, RenamedFolderOffer as NearbyOffer } from './bridge/generated/studio'
import { canvasKeys, cropGuides, quality, full, spotLimit, strokeLimit } from './bridge/generated/spec'
import { at, canvasSlider, Handles, type Handle } from './Geometry'
import { around, flipY, inside, reach, through } from './bridge/picture'
import { spot } from './bridge/helpers'
import { useSize } from './Library'
import { analyzeHistogram, Ratio, samplePreview, sampleScope } from './Inspector'
import { FilmMark } from './design/FilmMark'
import { MaskTint, editPart, parts, sampleMask } from './Mask'
import { paintDust } from './DustView'
import { paintClipping } from './Clipping'
import { paintCast, type CastReading } from './CastView'
import { CastBadge } from './CastBadge'
import { DensitometerLayer, measure, useZoneTint } from './Densitometer'
import { Compare } from './Compare'
import { comparing } from './comparison'
import { PrinterKeys } from './PrinterKeys'
import { SpeedEdit } from './SpeedEdit'
import { TestStrip } from './TestStrip'
import { PresetName, PresetOverlay } from './PresetPicker'
import s from './Preview.module.css'
export function Preview({ dropping }: { dropping: boolean }) {
  const a = useUI(current),
    offline = useUI((s) => s.state.missingOriginals.includes(s.state.selectedAssetID!)),
    renamedFolder = useUI((s) => s.state.renamedFolderOffer),
    renamedRollID = useUI((s) => s.state.rolls.find((r) => r.assets.some((x) => x.id === s.state.selectedAssetID))?.id),
    protection = useUI((s) => s.state.protection),
    empty = useUI(isEmpty),
    importable = useUI(() => can('shell.import')),
    sides = useUI(comparing),
    strip = useUI((s) => s.state.testStrip)
  return (
    <main className={s.stage} data-empty={empty} aria-label={t('preview')}>
      {a && !offline ? (
        strip?.assetID === a.id ? <><TestStrip a={a} state={strip} /><Notice /></>
        : sides ? <Compare a={a}><Notice /></Compare> : <Photo key={a.id} a={a} />
      ) : (
        <div className={s.empty} data-feature={empty ? 'contact.empty' : undefined}>
          {offline ? (
            <>
              <FolderProhibited20Regular />
              <h2 data-feature="preview.offline">{t('preview.offline')}</h2>
              <RenamedFolderOffer offer={renamedFolder} rollID={renamedRollID} />
              <Action data-feature="library.relink" primary />
            </>
          ) : empty ? (
            <>
              <FilmMark />
              {protection ? (
                <>
                  <h1 data-feature="protection.readonly">{t(protection)}</h1>
                  {dropping && <p role="status">{t('shell.drop')}</p>}
                  {can('protection.recover') && <Action data-feature="protection.recover" primary />}
                </>
              ) : (
                <>
                  <h1 data-feature="preview.welcome">
                    {dropping ? <span role="status">{t('shell.drop')}</span> : t('preview.welcome')}
                  </h1>
                  <p>{t('welcome')}</p>
                  <span className="row">
                    <Action primary data-feature="shell.import" icon={<ImageAdd20Regular />} disabled={!importable}>
                      {t('shell.import')}
                    </Action>
                    <GuideLink topic="copying" />
                  </span>
                </>
              )}
            </>
          ) : (
            <>
              <ImageMultiple20Regular />
              <h2 data-feature="preview.select">{t('preview.select')}</h2>
            </>
          )}
        </div>
      )}
      {!a || offline ? <Notice /> : null}
      {a && !offline && <PrinterKeys />}
      <SpeedEdit />
      <Batch />
      <Importing />
      <Sharing />
    </main>
  )
}
/** How much wider and higher the whole film is, with the picture in its middle. */
function spread({ x, y, width, height }: FilmEdgeMountState['pictureFrame']) {
  return { x: 1 + (2 * Math.max(x, 1 - x - width)) / width, y: 1 + (2 * Math.max(y, 1 - y - height)) / height }
}
/** The film of the roll behind the picture. It takes no place in the layout. */
function FilmEdge({ mount: { canvas, pictureFrame: f, film, paper, holes } }: { mount: FilmEdgeMountState }) {
  return (
    <svg
      className={s.film}
      data-feature="frame.roll-edge"
      aria-hidden="true"
      viewBox="0 0 100 100"
      preserveAspectRatio="none"
      data-canvas={canvas.width + 'x' + canvas.height}
      style={{
        left: (-f.x / f.width) * 100 + '%',
        top: (-(1 - f.y - f.height) / f.height) * 100 + '%',
        width: 100 / f.width + '%',
        height: 100 / f.height + '%',
        background: film,
      }}
    >
      {holes && <path d={holes} fill={paper} />}
    </svg>
  )
}
function RenamedFolderOffer({ offer, rollID }: { offer?: NearbyOffer; rollID?: string }) {
  if (!offer) return null
  if (offer.offlineRollIDs.includes(rollID ?? '') || (offer.offlineVolume && !rollID)) return <p data-feature="library.renamed-folder-relink" className={s.renamedFolder}>{t('preview.offlineVolume')}</p>
  if (offer.searchIncomplete) return <p data-feature="library.renamed-folder-relink" className={s.renamedFolder}>{t('preview.renamedFolderIncomplete')}</p>
  const candidates = offer.candidates.flatMap((candidate) => {
    const match = candidate.matches.find((x) => x.rollID === rollID)
    return match ? [{ candidate, match }] : []
  }).sort((a, b) => Number(b.candidate.likelyRollIDs.includes(rollID ?? '')) - Number(a.candidate.likelyRollIDs.includes(rollID ?? '')))
  const full = candidates.filter(({ match }) => match.matched === match.total)
  const visible = full.length ? full : candidates
  if (!visible.length) return null
  return (
    <div className={s.renamedFolder} data-feature="library.renamed-folder-relink">
      <p>{full.length ? t('preview.renamedFolder', full[0].candidate.folder.split(/[\\/]/).pop() ?? '') : t('preview.renamedFolderPartial')}</p>
      {visible.map(({ candidate, match }) => {
        const name = candidate.folder.split(/[\\/]/).pop() ?? candidate.folder
        const alsoFits = candidate.matches.filter((other) => other.rollID !== rollID && other.matched === other.total && other.total > 0).length
        return (
          <div key={candidate.folder} className={s.renamedCandidate}>
            <span title={candidate.folder}>{name}</span>
            {candidate.likelyRollIDs.includes(rollID ?? '') && <small>{t('preview.likely')}</small>}
            {match.matched === match.total && rollID && (
              <>
                <button type="button" className="ghost" data-feature="library.renamed-folder-relink"
                  onClick={() => void command({ type: 'roll', id: rollID, action: 'relink', value: candidate.folder })}>
                  {t('preview.relink')}
                </button>
                {alsoFits > 0 && <small>{t('preview.relinkAlso', alsoFits)}</small>}
              </>
            )}
          </div>
        )
      })}
      {offer.relinkAllRollIDs.length > 1 && full.length === 1 && rollID && (
        <button type="button" className="ghost" data-feature="library.renamed-folder-relink"
          onClick={() => void command({ type: 'roll', id: rollID, action: 'relinkAll', relinkTargets: offer.relinkAll })}>
          {t('preview.relinkAll', offer.relinkAllRollIDs.length)}
        </button>
      )}
    </div>
  )
}
function Notice() {
  const message = useUI((s) =>
    s.sheet || s.prompt || s.error || s.importing || s.state.batch || (s.state.protection && s.toast === t('studio.readonly')) ? undefined : s.toast,
  )
  const action = useUI((s) => s.toastAction),
    undo = useUI((s) => s.toastAction === 'undo' ? rowLabel({ command: 'undo' }) : undefined),
    count = useUI((s) => s.toastCount),
    seen = !!message
  useEffect(() => {
    if (!seen || !action) return
    const timer = window.setTimeout(() => ui({ toast: undefined, toastAction: undefined }), 9000)
    return () => window.clearTimeout(timer)
  }, [seen, action, count])
  if (!message) return null
  const follow = () => {
    ui({ toast: undefined, toastAction: undefined, ...(action === 'queue' ? { sheet: 'queue' as const } : {}) })
    if (action && !['queue', 'failures'].includes(action)) void command({ type: 'queue', action: 'follow' })
    if (action === 'failures') void command({ type: 'failures', action: 'open' })
  }
  return (
    <div role="status" className={'acrylic ' + s.notice}>
      {message}
      {action === 'failures' ? (
        <button type="button" className="ghost" data-feature="failures.open" onClick={follow}>
          {t('export.notice.failures')}
        </button>
      ) : action?.startsWith('convert') ? (
        <button type="button" className="ghost" data-feature="shell.convert-import" onClick={follow}>
          {t('export.notice.' + action)}
        </button>
      ) : action && (
        <button type="button" className="ghost" data-feature="export.notice" aria-label={undo} data-tip={undo} onClick={follow}>
          {t('export.notice.' + action)}
        </button>
      )}
    </div>
  )
}
function Batch() {
  const batch = useUI((s) => s.state.batch)
  return (
    batch && (
      <div className={'floating stack ' + s.batch} data-feature="batch.progress">
        <div className="row">
          <span className="cut grow">{batch.currentFilename}</span>
          {batch.completed} / {batch.total}
          <span className={batch.failed ? 'warn' : 'dim'} data-feature="batch.failed">
            {t('batch.failed')} {batch.failed}
          </span>
          <Action data-feature="edit.cancel" />
        </div>
        <progress aria-label={t('batch.progress')} value={batch.completed} max={batch.total} />
      </div>
    )
  )
}
/** In the place of the batch, which it waits for. */
function Importing() {
  const progress = useUI((s) => (s.state.batch ? undefined : s.importing))
  if (!progress) return null
  const { completed, total, filename } = progress
  return (
    <div className={'floating stack ' + s.batch} role="group" aria-label={t(progress.activity ?? 'importing')} data-feature="shell.import-progress">
      <div className="row">
        <span className="cut grow">{total === undefined ? [t(progress.activity ?? 'import.searching'), filename].join(' ') : [progress.activity && t(progress.activity), filename].filter(Boolean).join(' · ')}</span>
        {total !== undefined && `${completed} / ${total}`}
        <Action data-feature="shell.cancel-import">{t('cancel')}</Action>
      </div>
      <progress aria-label={t(progress.activity ?? 'importing')} data-feature="shell.import-package" value={total === undefined ? undefined : completed} max={total || 1} />
      {!progress.activity?.startsWith('package.') && <small data-feature="shell.import.words-guide">{t('import.guide')}</small>}
    </div>
  )
}
/** Photos for the clipboard or another program, once that takes a moment. */
function Sharing() {
  const progress = useUI((s) => (s.state.batch || s.importing ? undefined : s.state.sharing))
  if (!progress) return null
  const { stitching, threeLight, exposureBracket } = progress,
    label = exposureBracket ? t('bracket.progress', exposureBracket) : threeLight ? t('rgb.progress', threeLight) : stitching ? t('stitch.progress', stitching) : t('share.progress')
  return (
    <div className={'floating stack ' + s.batch} role="group" aria-label={label} data-feature="share.progress">
      <div className="row">
        {stitching ? (
          <span className="cut grow" data-feature="stitch.progress">
            {label}
          </span>
        ) : (
          <span className="cut grow">{threeLight || exposureBracket ? label : t('share.preparing')}</span>
        )}
        {stitching || threeLight || exposureBracket ? progress.completed + '%' : progress.completed + ' / ' + progress.total}
        <Action data-feature="share.cancel">{t('cancel')}</Action>
      </div>
      <progress aria-label={label} value={progress.completed} max={progress.total || 1} />
    </div>
  )
}
/** Its own row, so the photo is never covered. */
export function MaskHint() {
  const mask = useUI((u) => u.state.maskHint),
    hint = useUI((u) => u.state.firstRollHint),
    editing = useUI((u) => !!u.state.testStrip || comparing(u) || u.tool !== 'none' || (!!u.state.firstRollHint && u.photoOnly))
  if (editing || (!mask && !hint)) return null
  const follow = (action: FirstRollAction) => {
    if (hint) void command({ type: 'firstRoll', hint, action })
  }
  return (
    <div data-feature="preview.first-roll">
      {mask && (
        <p className={s.hint} role="note" data-feature="preview.mask-hint">
          <Info16Regular />
          {t('preview.mask-hint')}
        </p>
      )}
      {hint && (
        <div className={s.firstRoll} role="group" aria-label={t('preview.first-roll')}>
          <B data-first-roll="photo" label={t('firstRoll.photo')} onClick={() => follow('photo')} />
          {hint.total > 1 && (
            <B data-first-roll="roll" onClick={() => follow('roll')}
              label={hint.remaining ? t('firstRoll.develop', hint.remaining, hint.total) : t('firstRoll.roll', hint.total)} />
          )}
          <B icon={<Dismiss16Regular />} label={t('firstRoll.dismiss')} onClick={() => follow('dismiss')} />
        </div>
      )}
    </div>
  )
}
/** `actual` keeps one photo pixel per screen pixel, whatever the window does. */
type View = { z: number; x: number; y: number; actual?: boolean }
const fit: View = { z: 1, x: 0, y: 0 }
// Browsing keeps the zoom and the place, so sharpness can be compared from
// frame to frame.
let kept = fit
// Edges and corners must not lie under the floating bars, where no hand
// reaches them; other tools let the bars float over the photo.
const hasEdges = (mode: string) => ['aperture', 'crop', 'colorChecker'].includes(mode)
// Dust is hunted and grey is picked zoomed in.
const keepsZoom = (mode: string) => ['none', 'healSpots', 'neutralWhiteBalance', 'greyPair', 'fade'].includes(mode)
const initialCorners = [
  { x: 0.19, y: 0.29 },
  { x: 0.79, y: 0.29 },
  { x: 0.79, y: 0.73 },
  { x: 0.19, y: 0.73 },
]
// A fine net to find the horizon while the photo is turned.
const net: CropGuideLine[] = Array.from({ length: 8 }, (_, i) => (i + 1) / 9).flatMap((v) => [
  { x1: v, y1: 0, x2: v, y2: 1 },
  { x1: 0, y1: v, x2: 1, y2: v },
])
const signed = (degrees: number) => (degrees < 0 ? '−' : '+') + Math.abs(degrees).toFixed(1) + '°'
function Photo({ a }: { a: FilmAsset }) {
  const [ref, size] = useSize<HTMLDivElement>(),
    [head, headSize] = useSize<HTMLDivElement>(),
    [bar, barSize] = useSize<HTMLDivElement>(),
    canvas = useRef<HTMLCanvasElement>(null),
    mini = useRef<HTMLCanvasElement>(null),
    detail = useRef<HTMLCanvasElement>(null),
    warning = useRef<HTMLCanvasElement>(null),
    detailWarning = useRef<HTMLCanvasElement>(null),
    sample = useRef<ImageData>(undefined)
  const mode = useUI((s) => s.tool),
    overlay = useUI((s) => s.overlay),
    d = a.adjustments,
    compare = useUI((s) => s.compare)
  // These pick on the film itself and need all of it, as it was scanned.
  const sampling = mode === 'densityFilmBase' || mode === 'densityMaximum' || mode === 'colorChecker',
    original = compare || sampling
  // A tool needs the photo as it is.
  const looksAtPresets = mode === 'none' && !original
  const q = useUI((s) => s.state.preferences.previewQuality),
    m = useUI((s) => s.state.metadata[a.id]),
    renderRevision = useUI((s) => s.state.renderRevisions[a.id]),
    mount = useUI((s) => (original || (s.tool !== 'none' && s.tool !== 'straightenLine') ? undefined : s.state.filmEdgeMount))
  const degraded = useUI((s) => s.state.degraded[a.id])
  const perspective = useUI((s) => s.perspective)
  useEffect(() => {
    if (mode !== 'crop' && get().perspective) ui({ perspective: undefined })
  }, [mode])
  const maskOverlay = useUI((s) => s.maskOverlay)
  const clipping = useUI((s) => !!s.state.preferences.showClipping)
  const dust = useUI((s) => s.tool === 'healSpots' && s.dustView ? s.sensitivity : undefined)
  useEffect(() => {
    if (mode !== 'healSpots' && get().dustView) ui({ dustView: false })
  }, [mode])
  const cast = useUI((s) => !!s.state.castView) && !original,
    [castReading, readCast] = useState<CastReading>()
  const warn = useRef({ clipping, dust, cast })
  // Painted together with the pixels it describes, so a draft frame during a
  // drag never shows the warning of the previous one.
  function paintWarning(source: HTMLCanvasElement, target: HTMLCanvasElement) {
    if (!source.width || !source.height) return
    if (warn.current.dust !== undefined) paintDust(source, target, warn.current.dust)
    else if (warn.current.cast) {
      const reading = paintCast(source, target, warn.current.clipping)
      if (source === canvas.current) readCast(reading)
    } else if (warn.current.clipping) paintClipping(source, target)
  }
  const [loading, load] = useState(true),
    [failed, setFailed] = useState(false),
    [attempt, retry] = useState(0),
    [raw, setView] = useState(kept),
    [popup, open] = useState<Position>(),
    [photoMenu, openMenu] = useState<Position>(),
    [corners, setCorners] = useState(initialCorners)
  const zoom = useUI((s) => s.zoomRequest),
    real = useUI((s) => !!s.state.enabledCommands),
    editing = mode !== 'none' && mode !== 'straightenLine' ? mode : undefined,
    cropFrame = editing === 'crop',
    cropWidth = useUI((s) => s.state.cropWidth),
    cropHeight = useUI((s) => s.state.cropHeight),
    // Studio turns and cuts the picture. Here it only has to know where a
    // point of the scan ends up on it.
    picture = useUI((s) => s.state.picture),
    wholePicture = useUI((s) => s.state.wholePicture),
    map = compare ? undefined : sampling || mode === 'aperture' ? wholePicture : picture,
    turned = !!((d.rotationQuarterTurns ?? 0) % 2),
    // Compared is the scan as it lies on the disk.
    lying = compare && turned,
    w = (cropFrame ? cropWidth : map?.width) || (lying ? m.orientedPixelHeight : m.orientedPixelWidth) || m.pixelWidth,
    h = (cropFrame ? cropHeight : map?.height) || (lying ? m.orientedPixelWidth : m.orientedPixelHeight) || m.pixelHeight,
    turn = compare ? 0 : (d.rotationQuarterTurns ?? 0)
  const margin = hasEdges(mode) ? Math.max(56, barSize.height + 28, headSize.height + 26) : 56
  const film = mount ? spread(mount.pictureFrame) : { x: 1, y: 1 }
  const scale = Math.max(
    0.001,
    Math.min((size.width - 32) / (w * film.x), (size.height - 2 * margin) / (h * film.y)),
  )
  const actual = 1 / (scale * devicePixelRatio),
    max = Math.max(6, actual)
  const px = w * scale,
    py = h * scale
  const pan = useRef<{ x: number; y: number } | undefined>(undefined)
  // The photo always covers the place it has unzoomed, so it cannot be lost.
  const bounded = (v: View): View => {
    if (!size.width) return v
    const z = v.actual ? Math.max(1, actual) : clamp(v.z, 1, max),
      x = (px * (z - 1)) / 2,
      y = (py * (z - 1)) / 2
    return { z, x: clamp(v.x, -x, x), y: clamp(v.y, -y, y), actual: v.actual }
  }
  const view = useMemo(() => bounded(raw), [raw, size, actual, max, px, py])
  // Wheel events can outrun rendering; each one builds on the last.
  const live = useRef(view)
  live.current = view
  const go = (next: View) => setView((kept = live.current = bounded(next)))
  // Points are measured from the middle of the stage.
  const zoomTo = (z: number, x = 0, y = 0, toActual = false) => {
    const v = live.current
    z = clamp(z, 1, max)
    go(z <= 1 && !toActual ? fit
      : { z, x: x - ((x - v.x) * z) / v.z, y: y - ((y - v.y) * z) / v.z, actual: toActual || undefined })
  }
  const toggleZoom = (x = 0, y = 0) => {
    if (view.z !== 1) go(fit)
    // A photo already shown pixel for pixel doubles instead.
    else if (actual > 1.05) zoomTo(actual, x, y, true)
    else zoomTo(2, x, y)
  }
  const fromMiddle = (e: { clientX: number; clientY: number }) => {
    const b = ref.current!.getBoundingClientRect()
    return [e.clientX - b.x - b.width / 2, e.clientY - b.y - b.height / 2] as const
  }
  const wheel = useRef<(e: WheelEvent) => void>(undefined)
  wheel.current = (e) => {
    e.preventDefault()
    const v = live.current
    if (!e.ctrlKey && v.z > 1 && (e.deltaX !== 0 || Math.abs(e.deltaY) < 25))
      go({ ...v, x: v.x - e.deltaX, y: v.y - e.deltaY })
    else zoomTo(v.z * Math.exp(-e.deltaY * 0.0025), ...fromMiddle(e))
  }
  useEffect(() => {
    const el = ref.current!
    const listen = (e: WheelEvent) => wheel.current!(e)
    el.addEventListener('wheel', listen, { passive: false })
    return () => el.removeEventListener('wheel', listen)
  }, [])
  useEffect(() => {
    if (!zoom) return
    if (zoom.type === 'actual') zoomTo(actual, 0, 0, true)
    else if (zoom.type === 'fit') go(fit)
    else toggleZoom()
    ui({ zoomRequest: undefined })
  }, [zoom])
  const opened = useRef({ mode, turn })
  useLayoutEffect(() => {
    const before = opened.current
    opened.current = { mode, turn }
    if ((before.mode !== mode && !keepsZoom(mode)) || before.turn !== turn) go(fit)
  }, [mode, turn])
  const hand = useUI((s) => s.hand)
  // Crop drags go to Studio as they are made on screen; it owns the geometry.
  const cropping = useRef<{ move: (e: { clientX: number; clientY: number; shiftKey: boolean; altKey: boolean }) => void; end: () => void } | undefined>(undefined)
  const [grabbed, grab] = useState<CropGrip>(),
    turning = grabbed === 'straighten',
    // While something is dragged its number is where the eyes are.
    readout = useRef<HTMLDivElement>(null)
  const readAt = (e: { clientX: number; clientY: number }) => {
    const b = ref.current!.getBoundingClientRect(),
      y = e.clientY - b.y
    if (readout.current)
      readout.current.style.translate =
        clamp(e.clientX - b.x, 60, b.width - 60) + 'px ' + (y > 64 ? y - 34 : y + 34) + 'px'
  }
  function startCrop(grip: CropGrip, e: PointerEvent) {
    e.stopPropagation()
    e.preventDefault()
    const b = ref.current!.querySelector('svg')!.getBoundingClientRect()
    const point = (p: { clientX: number; clientY: number }) => ({ x: p.clientX - b.x, y: p.clientY - b.y })
    const group = crypto.randomUUID(),
      start = point(e)
    let last = { clientX: e.clientX, clientY: e.clientY, shiftKey: e.shiftKey, altKey: e.altKey },
      frame = 0
    const send = () => {
      frame = 0
      void command({
        type: 'cropDrag', id: a.id, group, grip, start, point: point(last),
        width: b.width, height: b.height, keepsShape: last.shiftKey, fromCenter: last.altKey,
      })
    }
    const move = (p: typeof last) => {
      last = { clientX: p.clientX, clientY: p.clientY, shiftKey: p.shiftKey, altKey: p.altKey }
      frame ||= requestAnimationFrame(send)
    }
    // The shape follows Shift and Alt without waiting for the next movement.
    const key = (k: KeyboardEvent) => {
      if (k.key !== 'Shift' && k.key !== 'Alt') return
      k.preventDefault()
      move({ ...last, shiftKey: k.shiftKey, altKey: k.altKey })
    }
    document.addEventListener('keydown', key)
    document.addEventListener('keyup', key)
    cropping.current = {
      move,
      end() {
        document.removeEventListener('keydown', key)
        document.removeEventListener('keyup', key)
        cropping.current = undefined
        grab(undefined)
        if (!frame) return
        cancelAnimationFrame(frame)
        send()
      },
    }
    grab(grip)
    readAt(e)
    ref.current!.setPointerCapture(e.pointerId)
  }
  useEffect(() => () => cropping.current?.end(), [])
  // The size of the brush where it will paint.
  const brush = useUI((s) => s.brush),
    ring = useRef<HTMLDivElement>(null)
  const lastDrag = useRef(0)
  const [settled, settle] = useState(0)
  useLayoutEffect(() => {
    if (!real || original) return
    let cancel: (() => void) | undefined
    let timer = 0
    // The quiet period covers continuous gestures. A released pointer is
    // already settled, so start the full render on the next paint.
    const finish = () => {
      if (!timer) return
      clearTimeout(timer)
      timer = 0
      settle(lastDrag.current)
    }
    document.addEventListener('pointerup', finish)
    document.addEventListener('pointercancel', finish)
    const unsubscribe = subscribeDraft(() => {
      lastDrag.current = performance.now()
      detail.current!.hidden = detailWarning.current!.hidden = true
      cancel = client.preview(
        { assetID: a.id, renderRevision: get().state.renderRevisions[a.id], original, purpose: 'preview', editing, draft: true, maxDimension: 320 },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          paintNavigator()
          paintWarning(canvas.current!, warning.current!)
          paintTint()
        },
      )
      clearTimeout(timer)
      timer = window.setTimeout(finish, 55)
    })
    return () => {
      clearTimeout(timer)
      document.removeEventListener('pointerup', finish)
      document.removeEventListener('pointercancel', finish)
      unsubscribe()
      cancel?.()
      lastDrag.current = 0
    }
  }, [a.id, real, original, editing])
  useEffect(() => {
    let cancel: (() => void) | undefined
    const handle = requestAnimationFrame(() => {
      if (lastDrag.current && lastDrag.current !== settled) return
      cancel = client.preview(
        { assetID: a.id, renderRevision, original, purpose: 'preview', editing, maxDimension: quality[q] },
        (header, buffer) => {
          upload(canvas.current!, header, buffer)
          canvas.current!.dataset.sharp = 'true'
          if (get().presetPreview?.applied) ui({ presetPreview: undefined })
          paintNavigator()
          paintWarning(canvas.current!, warning.current!)
          paintTint()
          // The real backend sends its own histogram.
          sample.current = real && !original && !cropFrame && mode !== 'aperture' ? samplePreview(canvas.current!) : analyzeHistogram(canvas.current!)
          sampleScope(sample.current)
          setFailed(false)
          load(false)
        },
        (e) => {
          setFailed(true)
          load(false)
          fail(e)
        },
      )
    })
    return () => {
      cancelAnimationFrame(handle)
      cancel?.()
    }
  }, [a.id, renderRevision, original, q, editing, settled, attempt])
  // A photo that was not rendered ahead starts with its own thumbnail. Studio
  // tells the shape of the picture before the picture itself is there.
  const shaped = !!picture || !real
  useEffect(() => {
    if (!loading || original || editing || !shaped) return
    let cancel: (() => void) | undefined
    const timer = setTimeout(() => {
      cancel = client.preview(
        { assetID: a.id, renderRevision: get().state.renderRevisions[a.id], original: false, reference: 'current', purpose: 'previewAhead', draft: true, maxDimension: 320 },
        (header, buffer) => {
          if (canvas.current!.dataset.sharp) return
          upload(canvas.current!, header, buffer)
          paintWarning(canvas.current!, warning.current!)
        },
        () => {},
      )
    }, 60)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [a.id, loading, original, editing, shaped])
  useLayoutEffect(() => {
    const el = detail.current!,
      warned = detailWarning.current!
    el.hidden = warned.hidden = true
    if (loading || failed || view.z <= 1 || Math.max(px, py) * view.z * devicePixelRatio <= quality[q]) return
    let cancel: (() => void) | undefined
    const timer = setTimeout(() => {
      // The part of the picture in view, measured from its bottom left.
      const b = ref.current!.getBoundingClientRect(),
        svg = ref.current!.querySelector('svg')!
      const points = [b.left, b.right].flatMap((x) => [b.top, b.bottom].map((y) => at(svg, x, y)))
      const xs = points.map((p) => p.x),
        ys = points.map((p) => p.y)
      const x = Math.min(...xs),
        y = Math.min(...ys),
        region = { x, y, width: Math.max(...xs) - x, height: Math.max(...ys) - y }
      if (!region.width || !region.height) return
      cancel = client.preview(
        {
          assetID: a.id,
          renderRevision,
          original,
          region,
          editing,
          purpose: 'detail',
          maxDimension: Math.min(
            Math.max(m.pixelWidth, m.pixelHeight),
            Math.ceil(Math.max(px, py) * view.z * devicePixelRatio),
          ),
        },
        (header, buffer) => {
          upload(el, header, buffer)
          paintWarning(el, warned)
          for (const layer of [el, warned])
            Object.assign(layer.style, {
              left: x * 100 + '%',
              top: (1 - y - region.height) * 100 + '%',
              width: region.width * 100 + '%',
              height: region.height * 100 + '%',
            })
          el.hidden = warned.hidden = false
        },
      )
    }, 180)
    return () => {
      clearTimeout(timer)
      cancel?.()
    }
  }, [loading, failed, view, a.id, renderRevision, original, px, py, q, editing, settled])
  useLayoutEffect(() => {
    warn.current = { clipping, dust, cast }
    if (loading) return
    paintWarning(canvas.current!, warning.current!)
    if (!detail.current!.hidden) paintWarning(detail.current!, detailWarning.current!)
  }, [clipping, dust, cast])
  // The densitometer reads the finished picture, not what a tool shows.
  const bend = useCurveTool(a.id, size.height)
  const bending = !!bend.channel && mode === 'none' && !overlay && !original && !compare
  const local = (e: PointerEvent) => {
    const box = ref.current!.getBoundingClientRect()
    return { x: e.clientX - box.x, y: e.clientY - box.y }
  }
  const metered = useUI((s) => s.state.densitometer),
    metering = !bending && !!metered && mode === 'none' && !overlay && !original && !loading && !failed
  const { tint, tinted, paintTint } = useZoneTint(canvas, metering)
  const pointer = useRef<{ clientX: number; clientY: number }>(undefined),
    pressed = useRef<{ x: number; y: number }>(undefined)
  const onStage = {
    x: size.width / 2 + view.x - (px * view.z) / 2,
    y: size.height / 2 + view.y - (py * view.z) / 2,
    width: px * view.z,
    height: py * view.z,
  }
  const miniScale = Math.min(156 / w, size.width * 0.32 / w, 112 / h, Math.max(1, size.height - headSize.height - barSize.height - 64) / h)
  function paintNavigator() {
    const el = mini.current
    if (el && canvas.current) el.getContext('2d')!.drawImage(canvas.current, 0, 0, el.width, el.height)
  }
  const navigating = view.z > 1 && !loading && !failed
  useLayoutEffect(paintNavigator, [navigating, w, h, miniScale])
  const navigate = (e: PointerEvent<HTMLCanvasElement>) => {
    const b = e.currentTarget.getBoundingClientRect()
    go({ ...view, x: (0.5 - (e.clientX - b.left) / b.width) * onStage.width,
      y: (0.5 - (e.clientY - b.top) / b.height) * onStage.height })
  }
  const spotAt = (e: { clientX: number; clientY: number }) => {
    const b = ref.current!.getBoundingClientRect()
    return { x: (e.clientX - b.x - onStage.x) / onStage.width, y: (e.clientY - b.y - onStage.y) / onStage.height }
  }
  // The reading follows the pointer, and the picture when that changes.
  useEffect(() => {
    if (!metering || !metered.isReady) measure(undefined)
    else if (pointer.current) measure(spotAt(pointer.current))
  }, [metering, metered, view])
  useEffect(() => () => measure(undefined), [])
  // Reblurring the command bar across a moving canvas is expensive on
  // software compositors. It is opaque during motion.
  const previousView = useRef(view)
  useLayoutEffect(() => {
    const el = ref.current!
    if (view !== previousView.current) el.dataset.moving = 'true'
    previousView.current = view
    const idle = setTimeout(() => {
      delete el.dataset.moving
    }, 140)
    return () => clearTimeout(idle)
  }, [
    view,
    size,
    loading,
    mode,
    a.adjustments,
    original,
    px,
    py,
  ])
  const active = mode !== 'none',
    guide = useUI((s) => s.state.cropGuide),
    grey = useUI((s) => s.state.greyPair),
    fade = useUI((s) => s.state.fade)
  const cropRect = d.crop?.rect ?? full,
    dimensions = Math.round(w * cropRect.width) + ' × ' + Math.round(h * cropRect.height),
    zoomLabel = view.z === 1 ? t('fit') : Math.round((view.z / actual) * 100) + '%'
  function calibrate() {
    if (map) void command({ type: 'sample', mode: 'colorChecker', points: corners.map((p) => through(map.inverse, p)) })
    ui({ tool: 'none' })
  }
  // Beside a tilted scan there is no photo.
  const outline = map === wholePicture ? map?.scan : undefined
  const ringSize = map && brushSize(map, brush, { width: px, height: py }) * view.z
  return (
    <>
      <div
        className={s.viewport}
        ref={ref}
        data-feature="preview.pan"
        hidden={failed}
        aria-busy={loading}
        data-hand={hand || undefined}
        data-tool={mode}
        data-metering={metering || undefined}
        style={{ cursor: bending ? 'crosshair' : active || metering ? undefined : view.z === 1 ? 'zoom-in' : 'grab' }}
        onContextMenu={(e) => {
          e.preventDefault()
          // The tools have the photo to themselves.
          if (!active && !metering && !bending) openMenu({ x: e.clientX, y: e.clientY })
        }}
        onDoubleClick={(e) => (mode === 'crop' ? execute('edit.finish') : !bending && !active && !metering && toggleZoom(...fromMiddle(e)))}
        onClick={(e) => {
          const from = pressed.current
          pressed.current = undefined
          // A drag moved the photo; only a click leaves a spot.
          if (!metering || hand || !from || Math.hypot(e.clientX - from.x, e.clientY - from.y) > 4) return
          const at = spotAt(e)
          if (at.x >= 0 && at.x <= 1 && at.y >= 0 && at.y <= 1) void command({ type: 'densitometer', action: 'add', ...at })
        }}
        onPointerDownCapture={(e) => {
          // React also reports the menu of a spot here, which is not on the photo.
          if (!e.currentTarget.contains(e.target as Node)) return
          // The hint has been read, and it may lie on the edge to be grabbed.
          if (hasEdges(mode) && get().toast) ui({ toast: undefined, toastAction: undefined })
          if (bending && !hand && e.button === 0) {
            e.stopPropagation()
            e.currentTarget.setPointerCapture(e.pointerId)
            bend.start(spotAt(e), local(e))
            return
          }
          if (e.button === 0) pressed.current = { x: e.clientX, y: e.clientY }
          // Space or the wheel button moves the photo under any tool.
          const onSpot = (e.target as Element).closest('[data-feature="preview.densitometer.spot"]')
          if (hand || (!active && e.button === 0 && !onSpot) || e.button === 1) {
            if (hand || e.button === 1) e.stopPropagation()
            if (view.z <= 1) return
            pan.current = { x: e.clientX - view.x, y: e.clientY - view.y }
            e.currentTarget.setPointerCapture(e.pointerId)
          }
        }}
        onPointerDown={(e) => {
          if (mode === 'crop' && !perspective && e.button === 0) startCrop('straighten', e)
        }}
        onPointerMove={(e) => {
          if (bending) bend.move(local(e))
          cropping.current?.move(e)
          if (cropping.current) readAt(e)
          pointer.current = { clientX: e.clientX, clientY: e.clientY }
          if (metering) measure(pan.current || hand ? undefined : spotAt(e))
          if (pan.current) go({ ...live.current, x: e.clientX - pan.current.x, y: e.clientY - pan.current.y })
          if (ring.current) {
            const [x, y] = fromMiddle(e)
            ring.current.style.translate = `${x}px ${y}px`
            ring.current.hidden = hand
          }
        }}
        onPointerLeave={() => {
          pointer.current = undefined
          if (metering) measure(undefined)
          if (ring.current) ring.current.hidden = true
        }}
        onLostPointerCapture={() => {
          bend.end()
          pan.current = undefined
          cropping.current?.end()
        }}
      >
        <div
          className={s.layer}
          style={{
            width: px,
            height: py,
            transform: `translate(${view.x}px,${view.y}px) scale(${view.z}) translate(-50%,-50%)`,
          }}
        >
          {mount && <FilmEdge mount={mount} />}
          {/* The handles of a tool reach over the edge of the picture. */}
          <div className={s.picture} style={{ clipPath: outline && `polygon(${outline.map((p) => p.x * 100 + '% ' + p.y * 100 + '%').join(',')})` }}>
          <canvas ref={canvas} data-feature="preview.ahead" />
          <div className={s.warning} data-feature="preview.clipping" data-cast={(cast && dust === undefined) || undefined} hidden={!clipping && !cast && dust === undefined}>
            <canvas ref={warning} />
          </div>
          <canvas ref={detail} hidden />
          <div className={s.warning} data-cast={(cast && dust === undefined) || undefined} hidden={!clipping && !cast && dust === undefined}>
            <canvas ref={detailWarning} hidden />
          </div>
          {maskOverlay && mode === 'radialMask' && !original && <MaskTint a={a} />}
          <div className={s.warning} hidden={!tinted}>
            <canvas ref={tint} />
          </div>
          {looksAtPresets && <PresetOverlay a={a} />}
          </div>
          <Overlay
            a={a}
            map={map}
            corners={corners}
            setCorners={setCorners}
            calibrate={calibrate}
            size={{ width: px * view.z, height: py * view.z }}
            startCrop={startCrop}
            turning={turning}
          />
        </div>
        {bending && bend.label && (
          <output className={s.curveReadout}
            style={{ left: Math.min(size.width - 96, bend.label.x + 14), top: Math.max(0, bend.label.y - 32) }}>
            {bend.label.text}
          </output>
        )}
        {metering && <DensitometerLayer stage={size} photo={onStage} spot={spotAt} />}
        {grabbed && grabbed !== 'move' && (
          <div ref={readout} className={s.readout + ' ' + s.held}>
            {turning ? signed(d.straightenDegrees ?? 0) : dimensions}
          </div>
        )}
        {mode === 'healSpots' && (
          <div
            ref={ring}
            hidden
            className={s.ring}
            data-feature="heal.ring"
            style={{ width: ringSize, height: ringSize }}
          />
        )}
      </div>
      {navigating && (
        <div data-feature="preview.navigator" className={s.navigator + ' floating'} style={{ top: headSize.height + 24 }}>
          <canvas ref={mini} title={t('preview.navigator')}
            width={Math.ceil(w * miniScale * devicePixelRatio)} height={Math.ceil(h * miniScale * devicePixelRatio)}
            style={{ width: w * miniScale, height: h * miniScale }}
            onPointerDown={(e) => {
              e.currentTarget.setPointerCapture(e.pointerId)
              navigate(e)
            }}
            onPointerMove={(e) => { if (e.currentTarget.hasPointerCapture(e.pointerId)) navigate(e) }}
          />
          <span style={{
            left: 5 + Math.max(0, -onStage.x) / view.z / scale * miniScale,
            top: 5 + Math.max(0, -onStage.y) / view.z / scale * miniScale,
            right: 5 + Math.max(0, onStage.x + onStage.width - size.width) / view.z / scale * miniScale,
            bottom: 5 + Math.max(0, onStage.y + onStage.height - size.height) / view.z / scale * miniScale,
          }} />
        </div>
      )}
      {failed && (
        <div className={'acrylic stack ' + s.retry}>
          <strong>{t('unavailable')}</strong>
          <B label={t('tryAgain')} onClick={() => {
            setFailed(false)
            load(true)
            retry(attempt + 1)
          }} />
        </div>
      )}
      {loading && (
        <div className={'floating ' + s.decoding} role="status">
          <progress aria-label={t('preview.loading')} />
        </div>
      )}
      <div ref={head} className={s.top} data-edges={hasEdges(mode) || undefined}>
        <span className="floating" data-feature="preview.status">
          {loading ? (
            <span data-feature="preview.loading">{t('preview.loading')}</span>
          ) : (
            failed ? t('unavailable') : t(original ? 'originalScan' : a.retouchedFrom ? 'retouched' : a.isSlide ? 'slide' : a.isConverted ? 'positive' : 'contact.negative')
          )}{' '}
          · {a.filename}
        </span>
        {cast && !loading && !failed && <CastBadge reading={castReading} />}
        {looksAtPresets && <PresetName />}
        {degraded && (
          <span className="floating warn" data-feature="preview.degraded">
            {t('preview.degraded')} · {degraded}
          </span>
        )}
        {active && (
          <div className="floating wrap">
            {mode === 'crop' ? (
              <>
                <B data-feature="canvas.perspective" active={!!perspective} onClick={() => {
                  const { x, y, width: w, height: h } = cropRect
                  ui({ perspective: perspective ? undefined : [
                    { x: x + 0.12 * w, y: y + 0.12 * h }, { x: x + 0.88 * w, y: y + 0.12 * h },
                    { x: x + 0.88 * w, y: y + 0.88 * h }, { x: x + 0.12 * w, y: y + 0.88 * h },
                  ] })
                }} />
                {perspective ? <span>{t('crop.corners')}</span> : (
                  <>
                    <span data-feature="canvas.dimensions">
                      {turning ? signed(d.straightenDegrees ?? 0) : dimensions}
                    </span>
                    <Ratio a={a} />
                    <Action data-feature="inspector.frame.orientation" />
                    <Pick
                      data-feature="canvas.guide"
                      compact
                      title={t('canvas.guide')}
                      options={cropGuides as readonly CropGuide[]}
                      value={guide}
                      format={(value) => t('crop.guide.' + value)}
                      change={(cropGuide) => command({ type: 'preferences', values: { cropGuide } })}
                    />
                    <Action data-feature="inspector.frame.clear" />
                  </>
                )}
              </>
            ) : (
              mode === 'fade' ? <span data-feature="canvas.fade-summary" role="status">{toolSummary(fade)}</span>
                : mode === 'greyPair'
                ? <span data-feature="canvas.grey-summary" role="status">{toolSummary(grey)}</span>
                : <span>{t('tool.' + mode)}</span>
            )}
            {mode === 'colorChecker' && (
              <>
                <B
                  data-feature="inspector.develop.rotate"
                  icon={<ArrowRotateClockwise20Regular />}
                  onClick={() => setCorners([...corners.slice(1), corners[0]])}
                />
                <B
                  data-feature="inspector.develop.calibrate"
                  primary
                  onClick={calibrate}
                />
              </>
            )}
            {mode === 'fade' && fade && (
              <>
                {fade.phase === 'ready' && !fade.isBusy && (
                  <label data-feature="canvas.fade-strength" className={s.strength}>
                    <input
                      type="range" min="0" max="1" step=".01" value={fade.strength}
                      aria-label={t('canvas.fade-strength')}
                      aria-valuetext={Math.round(fade.strength * 100) + '%'}
                      style={{ '--fill': fade.strength * 100 + '%' } as React.CSSProperties}
                      onChange={(e) => command({ type: 'fade', action: 'strength', value: +e.target.value })}
                    />
                    <output>{Math.round(fade.strength * 100)}%</output>
                  </label>
                )}
                {!!fade.group && !fade.targets && (
                  <Action data-feature="canvas.fade-group" data-tip={t('fade.group.help')}>
                    {t(fade.isSelection ? 'fade.group.selection' : 'canvas.fade-group')}
                  </Action>
                )}
                {!!fade.targets && <Action data-feature="canvas.fade-apply">{t('fade.apply', fade.targets)}</Action>}
              </>
            )}
            {mode === 'greyPair' && !!grey?.targets && <Action data-feature="canvas.grey-apply" />}
            <div className={s.finish}>
              {mode === 'fade' && fade && <Action data-feature="canvas.fade-discard">{t('cancel')}</Action>}
              {mode === 'greyPair' && <Action data-feature="canvas.grey-discard">{t('cancel')}</Action>}
              {mode === 'crop' && <Action data-feature="canvas.cancel">{t('cancel')}</Action>}
              <B
                primary={mode === 'crop' || mode === 'greyPair' || mode === 'fade'}
                onClick={() => mode === 'crop' ? execute('edit.finish') : ui({ tool: 'none' })}
                label={t(
                  [
                    'colorChecker',
                    'densityFilmBase',
                    'densityMaximum',
                    'neutralWhiteBalance',
                    'straightenLine',
                  ].includes(mode)
                    ? 'cancel'
                    : 'done',
                )}
              />
            </div>
          </div>
        )}
      </div>
      <div ref={bar} className={s.hud} data-edges={hasEdges(mode) || undefined}>
        <Notice />
        <div className={'floating commandbar ' + s.commands}>
          <div className={s.browse}>
            <Action data-feature="preview.hud.previous" icon={<ChevronLeft20Regular />} />
            <Action data-feature="preview.hud.next" icon={<ChevronRight20Regular />} />
          </div>
          <div className={s.tools}>
            <Action data-feature="preview.hud.rotate-left" icon={<ArrowRotateCounterclockwise20Regular />} />
            <Action data-feature="preview.hud.rotate-right" icon={<ArrowRotateClockwise20Regular />} />
            <Action data-feature="preview.hud.flip" icon={<FlipHorizontal20Regular />} />
            <Action
              data-feature="inspector.frame.line"
              icon={mode === 'straightenLine' ? <Ruler20Filled /> : <Ruler20Regular />}
              active={mode === 'straightenLine'}
            />
            <Action
              data-feature="inspector.frame.crop"
              icon={mode === 'crop' ? <Crop20Filled /> : <Crop20Regular />}
              active={mode === 'crop'}
            />
            <Action
              data-feature="heal.brush"
              icon={mode === 'healSpots' ? <Eraser20Filled /> : <Eraser20Regular />}
              active={mode === 'healSpots'}
            />
            <Action
              data-feature="preview.densitometer"
              icon={metered ? <Target20Filled /> : <Target20Regular />}
              active={!!metered}
            />
            <Action data-feature="compare.wipe" icon={<SplitVertical20Regular />} />
            <Action data-feature="compare.side" icon={<LayoutColumnTwo20Regular />} />
            <Action data-feature="lightbox.open" icon={<FullScreenMaximize20Regular />} />
          </div>
          <div>
            <B
              data-feature="preview.hud.minus"
              icon={<ZoomOut20Regular />}
              onClick={() => zoomTo(view.z / 1.3)}
            />
            <input
              data-feature="preview.hud.zoom"
              type="range"
              aria-label={t('preview.hud.zoom')}
              aria-valuetext={zoomLabel}
              min="1"
              max={max}
              step=".01"
              value={view.z}
              style={{ '--fill': ((view.z - 1) * 100) / (max - 1) + '%' } as React.CSSProperties}
              onChange={(e) => zoomTo(+e.target.value)}
            />
            <B
              data-feature="preview.hud.plus"
              icon={<ZoomIn20Regular />}
              onClick={() => zoomTo(view.z * 1.3)}
            />
            <Action data-feature="preview.zoom" className="ghost">
              {zoomLabel}
            </Action>
            <Action data-feature="preview.detail" className="ghost">
              {t('actual')}
            </Action>
          </div>
          <fieldset disabled={!can('contact.favorite')}>
            <Rating data-feature="preview.hud.rating" value={a.rating} change={(rating) => mark({ rating })} />
            <B data-feature="preview.hud.label" className="ghost" onClick={(e) => open(popup ? undefined : below(e.currentTarget))}>
              <Dot n={a.colorLabel} />
            </B>
            <B
              data-feature="preview.hud.favorite"
              onClick={() => execute('contact.favorite')}
              className={'icon ghost ' + (a.isFavorite ? 'danger' : '')}
              icon={a.isFavorite ? <Heart20Filled /> : <Heart20Regular />}
            />
          </fieldset>
        </div>
      </div>
      {popup && (
        <Menu point={popup} close={() => open(undefined)}>
          <Colors value={a.colorLabel} change={(colorLabel) => mark({ colorLabel })} />
        </Menu>
      )}
      {photoMenu && (
        <Menu point={photoMenu} close={() => openMenu(undefined)}>
          <div className="stack" data-feature="preview.menu">
            <Action menu data-feature="edit.copy-photos" />
            <Action menu data-feature="edit.copy" />
            <Action menu data-feature="edit.paste" />
            <hr />
            <Action menu data-feature="export.setup" />
            <Action menu data-feature="contact.reveal" />
          </div>
        </Menu>
      )}
    </>
  )
}
type Size = { width: number; height: number }
/** The width of the brush on a picture of this size. Its radius is a share of
 *  the scan's shorter side. */
function brushSize(map: PictureMap, radius: number, size: Size) {
  const r = reach(map.matrix, through(map.inverse, { x: 0.5, y: 0.5 }), size)
  return 2 * radius * Math.min(r.x, r.y)
}
/** What a tool draws over the picture. Studio keeps points as they lie on the
 *  scan; `map` leads from there to the picture and back. */
function Overlay({
  a,
  map,
  corners,
  setCorners,
  calibrate,
  size,
  startCrop,
  turning,
}: {
  a: FilmAsset
  map?: PictureMap
  corners: Point[]
  setCorners: (p: Point[]) => void
  calibrate: () => void
  size: Size
  startCrop: (grip: CropGrip, e: PointerEvent) => void
  turning: boolean
}) {
  const ref = useRef<SVGSVGElement>(null),
    drag = useRef<((p: Point, done: boolean) => void) | undefined>(undefined)
  const mode = useUI((s) => s.tool),
    grey = useUI((s) => s.state.greyPair),
    overlay = useUI((s) => s.overlay),
    compare = useUI((s) => s.compare),
    mask = useUI((s) => s.mask),
    maskPart = useUI((s) => s.maskPart ?? 0),
    selected = useUI((s) => s.spot),
    perspective = useUI((s) => s.perspective),
    guides = useUI((s) => s.state.cropGuideLines)
  const [path, draw] = useState<Point[]>([]),
    d = a.adjustments,
    whole = useUI((s) => s.state.wholePicture)
  const handles = mode === 'crop' ? (perspective ? 'perspective' : 'crop') :
    mode === 'colorChecker' && map ? 'chart' : undefined
  const origin = useRef<{ control: HTMLElement; feature: string }>(undefined)
  useLayoutEffect(() => {
    const active = document.activeElement
    if (handles || mode === 'radialMask') {
      // A command that also changes the active inspector tab must let the
      // tablist move focus to its new selection.
      if (active?.closest('dialog,select,[role=tab],input:not([type=range])')) return
      if (!origin.current) origin.current = {
        control: active instanceof HTMLElement ? active : document.body,
        feature: mode === 'radialMask' ? 'inspector.local.add' :
          handles === 'chart' ? 'inspector.develop.chart' : 'inspector.frame.crop',
      }
      // Mask edits can also start on the inspector's own sliders.
      if (handles) ref.current?.querySelector<SVGElement>('[role=slider]')?.focus({ preventScroll: true })
    } else if (origin.current) {
      const { control, feature } = origin.current
      if (active === document.body) {
        control.focus({ preventScroll: true })
        if (document.activeElement === document.body)
          document.querySelector<HTMLButtonElement>('button[data-feature="' + feature + '"]:enabled')?.focus()
      }
      origin.current = undefined
    }
  }, [handles, mode])
  // Repeats describe one continuous drag from its original position. The
  // host still enforces the aspect ratio, limits, locks and undo grouping.
  const heldGrip = useRef<{ grip: CropGrip; group: string; x: number; y: number }>(undefined)
  function steps(e: React.KeyboardEvent<SVGElement>, confirm?: () => void) {
    if (composing(e.nativeEvent) || e.ctrlKey || e.altKey || e.metaKey || e.defaultPrevented) return
    if (confirm && e.key === 'Enter') {
      e.preventDefault()
      if (!e.repeat && !drag.current) confirm()
      return
    }
    const nudge = cropKeys[(e.shiftKey ? 'Shift+' : '') + e.key]
    if (!nudge?.startsWith('nudgeCrop.')) return
    e.preventDefault()
    e.stopPropagation()
    if (drag.current || held(get(), a.id, mode === 'crop') || get().state.selectedSection === 'trash') return
    const [, dx, dy] = nudge.split('.').map(Number)
    return { dx, dy }
  }
  const maskGroup = useRef('')
  function moveMask(apply: (dx: number, dy: number, group: string) => void) {
    return (e: React.KeyboardEvent<SVGElement>) => {
      const step = steps(e, () => execute('edit.finish'))
      if (!step) return
      if (!e.repeat || !maskGroup.current) maskGroup.current = crypto.randomUUID()
      apply(step.dx / canvasKeys.steps, step.dy / canvasKeys.steps, maskGroup.current)
    }
  }
  function key(e: React.KeyboardEvent<SVGSVGElement>) {
    const target = e.target
    if (!handles || !(target instanceof SVGElement) || !target.matches('[role=slider]')) return
    const step = steps(e, handles === 'chart' ? () => can('inspector.develop.chart') && calibrate() : undefined)
    if (!step || !can(handles === 'chart' ? 'inspector.develop.chart' : 'inspector.frame.crop')) return
    const { dx, dy } = step
    if (handles === 'crop') {
      const grip = (target.dataset.edge ?? 'move') as CropGrip
      if (!e.repeat || heldGrip.current?.grip !== grip)
        heldGrip.current = { grip, group: crypto.randomUUID(), x: 0, y: 0 }
      const held = heldGrip.current
      held.x += dx
      held.y += dy
      void command({
        type: 'cropDrag', id: a.id, grip, group: held.group, start: { x: 0, y: 0 }, point: { x: held.x, y: held.y },
        width: canvasKeys.steps, height: canvasKeys.steps, keepsShape: false, fromCenter: false,
      })
    } else {
      const index = Number(target.dataset.corner)
      const points = nudgeCorner(perspective ?? corners, index, dx, dy)
      if (handles === 'perspective') ui({ perspective: points })
      else setCorners(points)
    }
  }
  // Measured from the top left of the picture, like everything drawn here.
  const point = (e: PointerEvent) => {
    const p = at(ref.current!, e.clientX, e.clientY)
    return { x: p.x, y: 1 - p.y }
  }
  const capture = (e: PointerEvent, fn: (p: Point, done: boolean) => void) => {
    e.stopPropagation()
    e.preventDefault()
    ref.current!.setPointerCapture(e.pointerId)
    drag.current = fn
  }
  const onScan = (p: Point) => {
    const at = through(map!.inverse, p)
    return { x: clamp(at.x), y: clamp(at.y) }
  }
  // In pixels of the screen, so that circles are round.
  const onScreen = (p: Point) => {
    const at = through(map!.matrix, p)
    return { x: at.x * size.width, y: at.y * size.height }
  }
  const line = (points: Point[]) => points.map((p) => p.x + ',' + p.y).join(' ')
  const pixels = `scale(${1 / Math.max(1, size.width)} ${1 / Math.max(1, size.height)})`
  const frame = map && around(map.frame)
  function handle(key: Handle, e: PointerEvent) {
    if (mode === 'crop') {
      if (e.button === 0) startCrop(key, e)
    } else if (mode === 'aperture' && frame && key !== 'move') {
      const from = point(e),
        start = frame,
        group = crypto.randomUUID()
      capture(e, (v) => void command({ type: 'aperture', handle: key, start, dx: v.x - from.x, dy: v.y - from.y, group }))
    }
  }
  function start(e: PointerEvent) {
    if (mode === 'none' || e.button !== 0 || !map) return
    const p = point(e)
    if (mode === 'radialMask') {
      const entry = d.localAdjustments?.find((item) => item.id === mask) ?? d.localAdjustments?.[0]
      if (!entry || !inside(map.frame, p)) return
      const all = parts(entry), index = Math.min(maskPart, all.length - 1)
      if (all[index].kind === 'luminance' || all[index].kind === 'color') sampleMask(a, entry.id, index, p)
      return
    }
    if (mode === 'densityFilmBase' || mode === 'densityMaximum' || mode === 'neutralWhiteBalance') {
      if (mode === 'neutralWhiteBalance' && !inside(map.frame, p)) return notice(t('inside'))
      void command({ type: 'sample', mode, points: [onScan(p)] })
      ui({ tool: 'none' })
      return
    }
    if (mode === 'greyPair') return void command({ type: 'greyPair', action: 'place', point: onScan(p) })
    if (mode === 'straightenLine') {
      capture(e, (v, done) => {
        draw(done ? [] : [p, v])
        if (done) {
          const bounds = ref.current!.getBoundingClientRect()
          const dx = (v.x - p.x) * bounds.width, dy = (v.y - p.y) * bounds.height
          if (Math.hypot(dx, dy) < 12) return notice(t('shortLine'))
          void command({ type: 'level', assetID: a.id, dx, dy })
          ui({ tool: 'none' })
        }
      })
    }
    if (mode === 'healSpots') {
      const points = [onScan(p)]
      capture(e, (to, done) => {
        const v = onScan(to),
          last = points.at(-1)!,
          distance = Math.hypot(v.x - last.x, v.y - last.y)
        const steps = Math.min(strokeLimit - points.length, Math.ceil(distance / Math.max(0.001, get().brush * 0.5)))
        if (distance > 0.0005)
          for (let i = 1; i <= steps; i++)
            points.push({
              x: last.x + ((v.x - last.x) * i) / steps,
              y: last.y + ((v.y - last.y) * i) / steps,
            })
        if (!done) return draw([...points])
        if ((d.healSpots?.length ?? 0) >= spotLimit) {
          draw([])
          notice(t('spotLimit'))
          return
        }
        const h = spot(points, get().brush, get().mode)
        void command({ type: 'heal', assetID: a.id, action: 'add', spot: h })
        ui({ spot: h.id })
        draw([])
      })
    }
  }
  const samples = {
    densityFilmBase: d.densityCalibration?.filmBase?.point,
    densityMaximum: d.densityCalibration?.maximumDensity?.point,
    neutralWhiteBalance: d.neutralWhiteBalance?.isAutomatic ? undefined : d.neutralWhiteBalance?.point,
  }[mode as string]
  return (
    <svg
      className={s.overlay}
      onKeyDown={key}
      viewBox="0 0 1 1"
      preserveAspectRatio="none"
      ref={ref}
      onPointerDown={start}
      onPointerMove={(e) => drag.current?.(point(e), false)}
      onPointerUp={(e) => {
        drag.current?.(point(e), true)
        drag.current = undefined
      }}
      onPointerCancel={() => {
        drag.current = undefined
        draw([])
      }}
    >
      {mode === 'crop' && perspective && (
        <g data-perspective="">
          <path fillRule="evenodd" fill="#06070b90" d={'M0 0h1v1h-1ZM' + perspective.map((p) => p.x + ' ' + p.y).join('L') + 'Z'} />
          <polygon points={line(perspective)} fill="none" stroke="white" strokeWidth="1.5" vectorEffect="non-scaling-stroke" />
          <g transform={pixels}>
            {perspective.map((p, i) => (
              <circle key={i} cx={p.x * size.width} cy={p.y * size.height} r="8"
                {...canvasSlider(t('canvas.perspective') + ' · ' + t('canvas.' + canvasKeys.corners[i]), p)}
                data-corner={i}
                fill="white" stroke="var(--accent)" strokeWidth="2" style={{ cursor: 'move' }}
                onPointerDown={(e) => {
                  if (e.button !== 0) return
                  const from = point(e)
                  capture(e, (v) => ui({ perspective: perspective.map((corner, j) => i === j
                    ? { x: clamp(p.x + v.x - from.x), y: clamp(p.y + v.y - from.y) } : corner) }))
                }}
              />
            ))}
          </g>
        </g>
      )}
      {mode === 'crop' && !perspective && (
        <>
          <path fillRule="evenodd" d={'M0 0h1v1h-1Z' + outlined(d.crop?.rect ?? full)} fill="#06070ba8" />
          <g data-feature="canvas.crop">
            <Handles rect={flipY(d.crop?.rect ?? full)} crop start={handle} size={size} lines={turning ? net : guides} />
          </g>
        </>
      )}
      {mode === 'aperture' && frame && (
        <g data-feature="canvas.aperture" color="#68dcfd">
          <path
            fillRule="evenodd"
            d={'M' + (map === whole && map.scan ? map.scan.map((p) => p.x + ' ' + p.y).join('L') : '0 0H1V1H0') + 'Z' + outlined(frame)}
            fill="#00000080"
            pointerEvents="none"
          />
          <Handles rect={flipY(frame)} start={handle} size={size} />
          <g transform={pixels} pointerEvents="none">
            <foreignObject x={(frame.x + frame.width / 2) * size.width - 70} y={(frame.y + frame.height) * size.height - 34} width="140" height="22">
              <div className={s.readout} data-feature="canvas.frame-size">
                {Math.round(frame.width * map.width) + ' × ' + Math.round(frame.height * map.height)}
              </div>
            </foreignObject>
          </g>
        </g>
      )}
      {overlay && !compare && mode === 'none' && map && (
        <polygon
          data-bounds
          points={line(map.frame)}
          fill="none"
          stroke="#68dcfd"
          strokeWidth="1.5"
          strokeDasharray="7 5"
          vectorEffect="non-scaling-stroke"
          pointerEvents="none"
        />
      )}
      {map && (
        <g transform={pixels}>
          {samples && (
            <circle
              data-feature="canvas.sample"
              cx={onScreen(samples).x}
              cy={onScreen(samples).y}
              r="6"
              stroke="white"
              fill="#005f85"
              strokeWidth="1.5"
              pointerEvents="none"
            />
          )}
          {mode === 'greyPair' && grey?.points.map((p, i) => {
            const at = onScreen(p), dark = grey.dark === undefined ? undefined : grey.dark === i
            return (
              <g
                key={i}
                data-feature="canvas.grey-pair"
                role="img"
                aria-label={t(dark === undefined ? 'grey.mark' : dark ? 'grey.markDark' : 'grey.markLight')}
                transform={`translate(${at.x} ${at.y})`}
                style={{ cursor: 'move' }}
                onPointerDown={(e) => {
                  if (e.button !== 0) return
                  capture(e, (v) => void command({ type: 'greyPair', action: 'move', index: i, point: onScan({ x: clamp(v.x), y: clamp(v.y) }) }))
                }}
              >
                <circle r="18" fill="transparent" />
                <circle r="9" fill={dark ? '#000a' : dark === false ? '#fffa' : '#fff3'} stroke={grey.isRefused ? '#ffa94d' : 'white'} strokeWidth="2" />
                <circle r="1.5" fill={dark === false ? 'black' : 'white'} />
              </g>
            )
          })}
          {mode === 'colorChecker' && (
            <g data-feature="canvas.chart">
              <polygon
                points={line(corners.map((p) => ({ x: p.x * size.width, y: p.y * size.height })))}
                fill="none"
                stroke="white"
                strokeDasharray="8 5"
                strokeWidth="1.5"
              />
              {corners.map((p, i) => (
                <g
                  key={i}
                  {...canvasSlider(t('canvas.chart') + ' · ' + canvasKeys.patches[i], p)}
                  data-corner={i}
                  onPointerDown={(e) => {
                    const from = point(e)
                    capture(e, (v) => setCorners(corners.map((c, n) => (i === n ? { x: clamp(p.x + v.x - from.x), y: clamp(p.y + v.y - from.y) } : c))))
                  }}
                  transform={`translate(${p.x * size.width} ${p.y * size.height})`}
                  style={{ cursor: 'move' }}
                >
                  <ellipse rx="15" ry="15" fill="#162e39" stroke="white" strokeWidth="1.2" />
                  <text y="4.5" textAnchor="middle" fill="white" fontSize="13">
                    {canvasKeys.patches[i]}
                  </text>
                </g>
              ))}
            </g>
          )}
          {mode === 'radialMask' &&
            d.localAdjustments?.map((item, i) => {
              if (mask && d.localAdjustments?.some((m) => m.id === mask) ? item.id !== mask : i !== 0) return null
              const all = parts(item), index = Math.min(maskPart, all.length - 1), part = all[index]
              if (part.kind === 'linear') {
                const a = onScreen(part.shape.center), b = onScreen(part.end)
                const angle = Math.atan2(b.y - a.y, b.x - a.x) * 180 / Math.PI
                const length = Math.hypot(size.width, size.height)
                const shift = (handle: number, dx: number, dy: number, group: string) => {
                  const moved = (p: Point) => onScan({ x: p.x / size.width + dx, y: p.y / size.height + dy })
                  editPart(item.id, index, {
                    shape: { ...part.shape, center: handle === 2 ? part.shape.center : moved(a) },
                    end: handle === 0 ? part.end : moved(b),
                  }, group)
                }
                const gradient = (e: PointerEvent, handle: number) => {
                  const group = crypto.randomUUID(), from = point(e)
                  capture(e, (v) => shift(handle, v.x - from.x, v.y - from.y, group))
                }
                return (
                  <g key={item.id} data-feature="canvas.gradient" stroke="white" style={{ filter: 'drop-shadow(0 1px 1px #000)' }}>
                    {[0, 1, 2].map((j) => (
                      <g key={j} transform={`translate(${a.x + (b.x - a.x) * j / 2} ${a.y + (b.y - a.y) * j / 2}) rotate(${angle})`}>
                        <line y1={-length} y2={length} opacity={j === 1 ? 0.5 : 0.9} pointerEvents="none" />
                        <circle r="7" fill={['white', 'var(--accent)', 'black'][j]} style={{ cursor: 'move' }}
                          {...canvasSlider(t(['canvas.gradientStart', 'canvas.gradientMiddle', 'canvas.gradientEnd'][j]), {
                            x: (a.x + (b.x - a.x) * j / 2) / size.width, y: (a.y + (b.y - a.y) * j / 2) / size.height,
                          })}
                          onKeyDown={moveMask((x, y, group) => shift(j, x, y, group))}
                          onPointerDown={(e) => gradient(e, j)} />
                      </g>
                    ))}
                  </g>
                )
              }
              if (part.kind !== 'radial') return null
              const m = part.shape,
                odd = !!((d.rotationQuarterTurns ?? 0) % 2),
                // Photos of older versions turned their masks with the picture.
                angle = d.geometryOrder ? 0 : (d.straightenDegrees ?? 0),
                scale = reach(map.matrix, m.center, size),
                c = onScreen(m.center),
                along = m.radiusX * scale.x,
                up = m.radiusY * scale.y,
                [rx, ry] = odd ? [up, along] : [along, up]
              const spin = (x: number, y: number, by: number) => {
                const r = (by * Math.PI) / 180
                return { x: x * Math.cos(r) - y * Math.sin(r), y: x * Math.sin(r) + y * Math.cos(r) }
              }
              function move(e: PointerEvent, radius = false) {
                const group = crypto.randomUUID()
                ui({ mask: item.id })
                // What is grabbed stays under the pointer where it was grabbed.
                const from = point(e)
                capture(e, (v) => {
                  const by = { x: (v.x - from.x) * size.width, y: (v.y - from.y) * size.height }
                  let changed: Partial<typeof m>
                  if (radius) {
                    const out = spin(by.x, by.y, -angle),
                      across = Math.abs(rx + out.x),
                      down = Math.abs(ry + out.y)
                    changed = {
                      radiusX: clamp((odd ? down : across) / scale.x, 0.015),
                      radiusY: clamp((odd ? across : down) / scale.y, 0.015),
                    }
                  } else changed = { center: onScan({ x: (c.x + by.x) / size.width, y: (c.y + by.y) / size.height }) }
                  editPart(item.id, index, { shape: { ...m, ...changed } }, group)
                })
              }
              return (
                <g
                  key={item.id}
                  transform={`translate(${c.x} ${c.y}) rotate(${angle})`}
                  stroke={(mask ? mask === item.id : i === 0) ? '#fff' : '#8ce7ff'}
                  strokeWidth="1.5"
                  fill="#0a182444"
                  style={{ cursor: 'move' }}
                >
                  <ellipse rx={rx} ry={ry} fill="#ffffff09" onPointerDown={(e) => move(e)} />
                  <ellipse
                    rx={rx * (1 - m.feather)}
                    ry={ry * (1 - m.feather)}
                    fill="none"
                    strokeDasharray="7 5"
                    pointerEvents="none"
                  />
                  <circle data-feature="canvas.mask" r="9" onPointerDown={(e) => move(e)}
                    {...canvasSlider(t('canvas.mask'), { x: c.x / size.width, y: c.y / size.height })}
                    onKeyDown={moveMask((dx, dy, group) => editPart(item.id, index, {
                      shape: { ...m, center: onScan({ x: c.x / size.width + dx, y: c.y / size.height + dy }) },
                    }, group))}
                  />
                  <rect
                    data-feature="canvas.radius"
                    {...canvasSlider(t('canvas.radius'), { x: rx / size.width, y: ry / size.height })}
                    onKeyDown={moveMask((dx, dy, group) => editPart(item.id, index, {
                      shape: {
                        ...m,
                        radiusX: clamp(m.radiusX + (odd ? dy * size.height : dx * size.width) / scale.x, 0.015),
                        radiusY: clamp(m.radiusY + (odd ? dx * size.width : dy * size.height) / scale.y, 0.015),
                      },
                    }, group))}
                    style={{ cursor: 'nwse-resize' }}
                    x={rx - 8}
                    y={ry - 8}
                    width="16"
                    height="16"
                    rx="4"
                    onPointerDown={(e) => move(e, true)}
                  />
                </g>
              )
            })}
          {mode === 'healSpots' && (
            <g data-feature="canvas.heal">
              {d.healSpots?.map((h) => {
                const c = onScreen(h.points[0]),
                  source = onScreen(h.source),
                  scale = reach(map.matrix, h.points[0], size),
                  r = h.radius * Math.min(scale.x, scale.y)
                function move(e: PointerEvent, ofSource = false) {
                  const from = point(e),
                    group = crypto.randomUUID()
                  ui({ spot: h.id })
                  capture(e, (v) => {
                    if (v.x === from.x && v.y === from.y) return
                    const held = through(map!.matrix, ofSource ? h.source : h.points[0])
                    void command({
                      type: 'heal', action: ofSource ? 'source' : 'move', assetID: a.id,
                      id: h.id, point: onScan({ x: held.x + v.x - from.x, y: held.y + v.y - from.y }), group,
                    })
                  })
                }
                return (
                  <g
                    key={h.id}
                    stroke={h.isPendingReview ? '#ffba57' : selected === h.id ? '#fff' : '#66e5fd'}
                    strokeDasharray={h.isEnabled ? undefined : '5 3.5'}
                    strokeWidth="1.5"
                    style={{ cursor: 'move' }}
                    fill="#022a4633"
                  >
                    {/* A speck is smaller than a hand is steady: 7 px around it count. */}
                    <circle cx={c.x} cy={c.y} r={Math.max(r, 7)} fill="transparent" stroke="none" onPointerDown={(e) => move(e)} />
                    <polyline
                      points={line(h.points.map(onScreen))}
                      fill="none"
                      strokeWidth={r * 2}
                      opacity=".38"
                      strokeLinecap="round"
                      strokeLinejoin="round"
                      onPointerDown={(e) => move(e)}
                    />
                    <circle data-feature="canvas.spot" cx={c.x} cy={c.y} r={r} onPointerDown={(e) => move(e)} />
                    {selected === h.id && (
                      <>
                        <polyline points={line([c, source])} strokeWidth="1" />
                        <circle cx={source.x} cy={source.y} r={Math.max(r, 9)} fill="transparent" stroke="none" onPointerDown={(e) => move(e, true)} />
                        <circle
                          data-feature="canvas.source"
                          cx={source.x}
                          cy={source.y}
                          r={r}
                          strokeDasharray="4 2.5"
                          onPointerDown={(e) => move(e, true)}
                        />
                      </>
                    )}
                  </g>
                )
              })}
            </g>
          )}
          {path.length > 0 && (
            <polyline
              data-feature="canvas.line"
              fill="none"
              points={line(mode === 'healSpots' ? path.map(onScreen) : path.map((p) => ({ x: p.x * size.width, y: p.y * size.height })))}
              stroke="white"
              strokeWidth={mode === 'straightenLine' ? 2.5 : brushSize(map, get().brush, size)}
              strokeOpacity={mode === 'straightenLine' ? 1 : 0.7}
              strokeLinecap="round"
              strokeLinejoin="round"
            />
          )}
        </g>
      )}
    </svg>
  )
}
const outlined = (r: { x: number; y: number; width: number; height: number }) =>
  `M${r.x} ${r.y}h${r.width}v${r.height}h${-r.width}Z`
