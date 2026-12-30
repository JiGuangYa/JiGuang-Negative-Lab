import { sequenceState } from './frameSequence'
import { sequenceBounds, sequenceDefaults } from '../bridge/generated/spec'
import { albumsOf, marked, newAlbum, openAlbum, placed, withPhotos } from './photoAlbums'
import { mockCheck } from './libraryCheck'
import { changeStrip, openStrip, valuesOf } from './testStrip'
import { edges, mapLines, mapText } from './printMap'
import { isLine, line, takePoint } from '../bridge/curve'
import type {
  RigSummary,
  FrameSequenceState,
  CurvePress,
  StudioCommand,
  StudioPhrase,
  StudioState,
  FilmAsset,
  Preferences,
  FailedPhoto,
  ImportProgress,
  NoticeAction,
  FilmRoll,
  MonochromeSettings,
  ExportJob,
  TetherSettings,
  ExportRecipe,
  SameNamePolicy,
  FilmAdjustments,
  PixelRequest,
  RecipeState,
  FrameCrop,
  FrameRecord,
  UpdatePhase,
  FilmStockFamily,
  PaletteGroup,
  PalettePlace,
  PaletteQuery,
  SmartAlbum,
  SpeedEditControl,
} from '../bridge/generated/studio'
import { commands, controls, labels, editTitles, shortcutSpecs, threeLight, archiveLimits, contactGrid, contactPage, snapshotLimits, defaults, fineTuneSteps, frame, full, maskLimit, ranges, ratios, cropOptions, stocks } from '../bridge/generated/spec'
import { link, read, values, type Recipe } from './recipe'
import {
  makeLibrary,
  browse,
  analysis,
  makeRoll,
  now,
  paste,
  id,
  metadata,
  look,
  rgb,
  scene,
  strips,
  density,
  layoutKey,
} from './library'
import type { Transport, Receive } from '../bridge/client'
import { simulatedLayout } from './strip'
import { dragged, perspectiveCrop } from './crop'
import { drawnFrame, guideLines, pictureOf, place } from './geometry'
import { around } from '../bridge/picture'
import { clamp } from '../design/Controls'
import { presetText, studioText, t } from '../i18n'
import { filename, canExportMaster, includesDNG, negativeMaster, outputRecipe, component, degrees, frameNumber, prefix, spot } from '../bridge/helpers'
import { canShareRange, consistency, lightGroups, rangeRole, shareRange, withoutWhite } from './consistency'
import { densitometer, reading } from './densitometer'
import { negative } from './negative'
import { printCheck } from './print'
import { printTitle } from '../PrintSize'
import { changeGreyPair, openGreyPair, type GreyPair } from './greyPair'
import { measureNext, measureOne, openFade, restored, type Fade } from './fade'
import { changeMatch, changes, compareNext, matched, openMatch } from './match'
import { changeLevel, lookAtNext, openLevel } from './level'
import * as fixedDust from './fixedDust'
import { chooseWhite, openWhiteSource, takeWhite, withWhite, type WhiteSource } from './whiteSource'
import { changeTether, tetherRecipe } from './tether'
import { adapt, complete, draftState, grayOutput, newRule, picture, searchRules } from './albums'
import * as film from './processing'
import { yearbook } from './yearbook'
import { dayOf, rollList } from './rollList'
import { rank } from '../palette'
import { balanceable, developed, filmKind, monochrome, fixedDustPhotos, neutralTones, sharesRange, shownValue, stitchable, threeLightShots, exposureBracketShots, type FilmKind } from '../film'
import { exposures, MockTrack, parse, recordState, rows, text } from './frameLog'

/** What the batch wrote after a snapshot; undo of an edit keeps it. */
type Written = { id: string; values: Partial<FilmAsset> }
type Snapshot = { mark?: { log: Written[]; count: number } } & Pick<
  StudioState,
  | 'rolls'
  | 'developmentPresets'
  | 'colorLooks'
  | 'filmStripTemplates'
  | 'selectedAssetIDs'
  | 'selectedAssetID'
  | 'presetAmount'
  | 'activeDevelopmentPresetID'
  | 'missingOriginals'
  | 'photoAlbums'
  | 'smartAlbums'
  | 'selectedSection'
  | 'selectedRollID'
  | 'selectedAlbumID'
  | 'albumOrder'
>
const snapshot = ({
  rolls,
  developmentPresets,
  colorLooks,
  filmStripTemplates,
  selectedAssetIDs,
  selectedAssetID,
  activeDevelopmentPresetID,
  presetAmount,
  missingOriginals,
  photoAlbums,
  smartAlbums, selectedSection, selectedRollID, selectedAlbumID, albumOrder,
}: StudioState): Snapshot => ({
  rolls,
  developmentPresets,
  colorLooks,
  filmStripTemplates,
  selectedAssetIDs,
  selectedAssetID,
  activeDevelopmentPresetID,
  presetAmount,
  missingOriginals,
  photoAlbums,
  smartAlbums, selectedSection, selectedRollID, selectedAlbumID, albumOrder,
})
// What was exported stays exported, whatever is undone.
const write = (rolls: FilmRoll[], entries: Written[]) =>
  rolls.map((r) => ({ ...r, assets: r.assets.map((a) => entries.filter((x) => x.id === a.id).reduce((b, x) => ({ ...b, ...x.values }), a)) }))
function restore(s: StudioState, { mark, ...entry }: Snapshot, redoing: boolean) {
  const saved = redoing && entry.smartAlbums.find((album) => !s.smartAlbums.includes(album))
  const exports = new Map(s.rolls.flatMap((r) => r.assets).map((a) => [a.id, a.lastExport]))
  Object.assign(s, entry)
  if (saved) {
    s.selectedSection = 'smartAlbum'
    s.selectedAlbumID = saved.id
  }
  if (mark) s.rolls = write(s.rolls, mark.log.slice(mark.count))
  s.rolls = s.rolls.map((r) => ({
    ...r,
    assets: r.assets.map((a) => (exports.has(a.id) ? { ...a, lastExport: exports.get(a.id) } : a)),
  }))
}
// Virtual copies share the frame and the dust repairs, as mutateAsset does.
const family = (assets: FilmAsset[], a: FilmAsset) =>
  assets.filter((x) => (x.copyOf ?? x.id) === (a.copyOf ?? a.id))
const framing = (a: FilmAsset) => {
  const { rotationQuarterTurns, isHorizontallyFlipped, straightenDegrees, keystoneVertical, keystoneHorizontal, crop, healSpots } =
    a.adjustments
  return { rotationQuarterTurns, isHorizontallyFlipped, straightenDegrees, keystoneVertical, keystoneHorizontal, crop, healSpots }
}
/** The simulated roll leans to blue; every fifth frame is a hazy one. */
function balanced(a: FilmAsset, roll: FilmRoll, { balancesColour, keepsQuietScenes }: Preferences) {
  const d = a.adjustments,
    cal = d.densityCalibration
  if (cal?.channelSlope) return d
  const neutralWhiteBalance = !balancesColour || (d.neutralWhiteBalance && !d.neutralWhiteBalance.isAutomatic) ? d.neutralWhiteBalance : {
    point: { x: 0.5, y: 0.5 }, sampledColor: rgb(0.47, 0.49, 0.55), gains: rgb(1.05, 1, 0.88), strength: 0.75, sampleRadius: 0.012, isAutomatic: true,
    sourceFlatFieldRevision: roll.flatFieldProfile?.isEnabled ? roll.flatFieldProfile.renderRevision : undefined,
  }
  const quiet = keepsQuietScenes && roll.assets.indexOf(a) % 5 === 4 && (cal?.whiteHeadroom === undefined || cal.isHeadroomAutomatic)
  return { ...d, paperResponse: d.paperResponse ?? 'neutral', densityCalibration: cal, neutralWhiteBalance,
    ...(quiet && { densityCalibration: { ...cal, whiteHeadroom: 1.3, isHeadroomAutomatic: true } }) }
}
/** As FilmAsset.treatAsSlide: each kind of film keeps its own settings. */
function treated(a: FilmAsset, slide: boolean): FilmAsset {
  if (!!a.isSlide === slide || a.retouchedFrom) return a
  const { adjustments, isConverted, isEdited, filmAnalysis, otherDevelopment: other } = a
  const next = other ?? { adjustments: { ...defaults, ...(slide ? neutralTones : {}) }, isConverted: false, isEdited: false, filmAnalysis: undefined }
  return {
    ...a, ...next, adjustments: { ...next.adjustments, geometryOrder: 'scanFirst', ...framing(a) },
    filmAnalysis: next.filmAnalysis, isSlide: slide || undefined,
    otherDevelopment: { adjustments, isConverted, isEdited, filmAnalysis },
  }
}
const startingMonochrome: MonochromeSettings = { isEnabled: true, filter: 'none', filterStrength: 1, toning: 'none', toningStrength: 0.5, paperWarmth: 0 }
/** As FilmAsset.treat(as:): a black-and-white negative keeps its tones and gets its colour setting back. */
function treatedAs(a: FilmAsset, kind: FilmKind): FilmAsset {
  if (a.retouchedFrom && kind !== 'slide') return a
  const black = (x: FilmAsset, on: boolean): FilmAsset => {
    if (!!x.isBlackAndWhite === on) return x
    const { monochrome } = x.adjustments
    return { ...x, isBlackAndWhite: on || undefined, otherMonochrome: monochrome,
      adjustments: { ...x.adjustments, monochrome: on ? { ...startingMonochrome, ...(x.otherMonochrome ?? monochrome), isEnabled: true } : x.otherMonochrome } }
  }
  return black(treated(black(a, false), kind === 'slide'), kind === 'blackAndWhite')
}
/** As FilmAsset.takeLook. */
const keepingKind = (a: FilmAsset, d: FilmAdjustments): FilmAdjustments =>
  a.isBlackAndWhite && a.adjustments.monochrome?.isEnabled && !d.monochrome?.isEnabled ? { ...d, monochrome: a.adjustments.monochrome } : d
function shareFraming(rolls: FilmRoll[], before: FilmRoll[]) {
  return rolls.map((r) => {
    const old = before.find((x) => x.id === r.id)
    if (r === old || !r.assets.some((a) => a.copyOf)) return r
    let assets = r.assets
    for (const a of r.assets) {
      const was = old?.assets.find((x) => x.id === a.id),
        members = family(r.assets, a)
      if (!was || was === a || members.length < 2) continue
      const shared = framing(a),
        aperture = a.filmAnalysis?.manualAperture
      if (JSON.stringify([shared, aperture]) === JSON.stringify([framing(was), was.filmAnalysis?.manualAperture])) continue
      assets = assets.map((x) =>
        x.id === a.id || !members.some((m) => m.id === x.id) ? x : {
          ...x, adjustments: { ...x.adjustments, ...shared },
          filmAnalysis: x.filmAnalysis && { ...x.filmAnalysis, manualAperture: aperture },
        })
    }
    return assets === r.assets ? r : { ...r, assets }
  })
}
/** The film edge belongs to the photo, not to the recipe. */
const applied = (d: FilmAdjustments, look: FilmAdjustments): FilmAdjustments => ({
  ...paste(d, look), preserveSprockets: d.preserveSprockets, borderTone: d.borderTone,
  colorLookID: undefined, gamma: d.gamma, saturation: look.saturation,
})
/** One version of every selected photo. */
const one = (s: StudioState, selected: Set<string>) => {
  const seen = new Set<string>(),
    assets = new Map(s.rolls.flatMap((r) => r.assets.map((a) => [a.id, a])))
  return new Set([s.selectedAssetID!, ...selected].filter((id) => {
    const a = assets.get(id),
      key = a?.copyOf ?? id
    return a && selected.has(id) && !seen.has(key) && seen.add(key)
  }))
}
export function mock(q: URLSearchParams): Transport {
  let track: MockTrack | undefined
  let state: StudioState = { ...browse(makeLibrary(q)), record: recordState(undefined) },
    receive: Receive
  const release = { version: '0.29.0', lines: [t('windows.inspector.frame.fit'), t('windows.canvas.guide')] }
  if (q.has('updated')) state.releaseNotes = release
  const interrupted = ['D:/Scans/Recovered/Renamed.tif', 'D:/Scans/Recovered/Next.tif']
  const original = state.rolls[0]?.assets[0]?.url
  if (q.has('interruptedImport')) {
    state.interruptedImport = { id: id(), count: interrupted.length, first: 'Renamed.tif',
      destination: 'Recovered', canResume: q.get('interruptedImport') !== 'changed' }
  }
  const rendering = new Set<string>()
  let proofRecipe: ExportRecipe | undefined
  let negativeOpen = false, measuring: number | undefined, measureTimer = 0
  const measured = new Set<string>()
  let contactPhotos: string[] = []
  let printPhotos: string[] = []
  let previousSequence: FrameSequenceState | undefined, sequenceGroup: string | undefined
  let moving = new Set<string>()
  const kinds: Record<string, FilmStockFamily> = {}
  /** The roll that a notice offers to treat as black and white. */
  let stockRoll: string | undefined
  /** The last photo of every roll, album and section. */
  const places = new Map<string, string>()
  let recentCommands: string[] = []
  const rollShown = (s: StudioState) =>
    s.rolls.find((r) => r.assets.some((a) => a.id === s.selectedAssetID)) ??
    (s.selectedSection === 'roll' ? s.rolls.find((r) => r.id === s.selectedRollID) : undefined)
  /** What PaletteSearch finds in the library. */
  function palette(text: string): PalettePlace[] {
    const rolls = state.rolls.filter((r) => !r.removedAt)
    const roll = (r: FilmRoll, group: PaletteGroup, rank: number): PalettePlace => {
      const photos = r.assets.filter((a) => !a.trashedAt)
      return { group, target: 'roll', id: r.id, title: r.name, rank,
        detail: [r.filmStock, dayOf(r), t('frames', photos.length)].filter(Boolean).join(' · ') }
    }
    const album = (x: Pick<SmartAlbum, 'id' | 'name'>, group: PaletteGroup, rank: number): PalettePlace =>
      ({ group, target: 'album', id: x.id, title: x.name, rank, detail: t('frames', state.counts[x.id] ?? 0) })
    if (!text.trim()) {
      return [...places.keys()].reverse().filter((k) => k !== collection(state)).flatMap((key) => {
        const r = rolls.find((r) => key === 'roll' + r.id), x = [...state.smartAlbums, ...state.photoAlbums].find((x) => key === 'smartAlbum' + x.id)
        return r ? [roll(r, 'recentPlaces', 0)] : x ? [album(x, 'recentPlaces', 0)] : []
      }).slice(0, 5)
    }
    const phrase = (key: string) => [{ key: 'studio.' + key, arguments: [] }]
    const refusal = !state.selectedAssetID ? phrase('selectFirst') : state.selectedSection === 'trash' ? phrase('restoreFirst') : undefined
    const best = <T,>(list: T[], name: (x: T) => string, details: (x: T) => string[], row: (x: T, rank: number) => PalettePlace) =>
      list.flatMap((x) => { const value = rank(text, name(x), details(x)); return value === undefined ? [] : [row(x, value)] })
        .sort((a, b) => a.rank - b.rank).slice(0, 20)
    return [
      ...best(rolls, (r) => r.name, (r) => [r.filmStock, r.processing?.sleeve ?? '', dayOf(r)], (r, n) => roll(r, 'rolls', n)),
      ...best([...state.photoAlbums, ...state.smartAlbums], (x) => x.name, () => [], (x, n) => album(x, 'albums', n)),
      ...best(state.developmentPresets, (x) => presetText(x), () => [], (x, n) =>
        ({ group: 'presets', target: 'preset', id: x.id, title: presetText(x), detail: '', rank: n, refusal })),
      ...best(state.filmStocks, (x) => x.name, () => [], (x, n) => ({ group: 'stocks', target: 'stock', id: x.name, title: x.name,
        detail: rollShown(state) ? t('palette.stockFor', rollShown(state)!.name) : '', rank: n, refusal: rollShown(state) ? undefined : phrase('openRollFirst') })),
      ...best([...new Set(rolls.flatMap((r) => r.assets.flatMap((a) => a.keywords ?? [])))], (x) => x, () => [], (x, n) => ({
        group: 'keywords', target: 'keyword', id: x, title: x,
        detail: t('frames', rolls.flatMap((r) => r.assets).filter((a) => a.keywords?.includes(x)).length), rank: n,
      })),
    ]
  }
  const collection = (s: StudioState) =>
    s.selectedSection + (s.selectedSection === 'roll' ? s.selectedRollID : s.selectedSection === 'smartAlbum' ? s.selectedAlbumID : '')
  /** The owner's films, most used first, then the built-in ones. */
  function films(rolls: FilmRoll[]): StudioState['filmStocks'] {
    const uses = new Map<string, number>()
    for (const { filmStock, removedAt } of rolls) if (!removedAt && filmStock && !stocks.includes(filmStock)) uses.set(filmStock, (uses.get(filmStock) ?? 0) + 1)
    return [
      ...[...uses].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
        .map(([name]) => ({ name, family: kinds[name.toLowerCase()], isBuiltIn: false })),
      ...stocks.map((name, i) => ({
        name, isBuiltIn: true, family: [12, 13, 15].includes(i) ? 'blackAndWhiteNegative' as const : 'colorNegative' as const,
      })),
    ]
  }
  // The order of the lightbox and what was selected before it opened.
  let tour: string[] = [],
    chosen: string[] | undefined,
    slide = 0
  let printing = 0,
    shooting = 0,
    tethered: { roll?: string; photo?: string } = {},
    rememberedTether: TetherSettings | undefined
  const tetherSequence = new Map<string, number>(), tetherJobs = new Set<string>()
  const tetherSuccess = new Set<string>(), tetherFailures = new Set<string>()
  function staleTether() {
    const busy = new Set(state.exportJobs.filter((j) => tetherJobs.has(j.id) &&
      (j.status === 'queued' || j.status === 'running')).map((j) => j.asset.id))
    return state.changedExports.filter((key) => tetherSuccess.has(key) && !busy.has(key))
  }
  function queueTether(ids: string[]) {
    if (!ids.length || state.tether?.exportProblem) return
    const jobs = queueJobs(ids, tetherRecipe(state), state.exportDestinationFolder, state.exportSameName, tetherSequence)
    jobs.forEach((job) => tetherJobs.add(job.id))
    patch({ exportJobs: [...state.exportJobs, ...jobs] })
    pump()
  }
  type Rig = RigSummary & { profile?: FilmRoll['flatFieldProfile']; look?: FilmAdjustments }
  let rigs: Rig[] = [], defaultRig: Rig | undefined, targetRig: string | undefined
  function useRig(r: FilmRoll, rig: Rig, usePreset = true): FilmRoll {
    const look = usePreset && rig.look
    const free = (x: FilmAsset) => !r.assets.some((y) => y.isLocked && (y.copyOf ?? y.id) === (x.copyOf ?? x.id))
    return {
      ...r, flatFieldProfile: rig.profile ?? r.flatFieldProfile, rawOrientationPolicy: rig.policy,
      assets: r.assets.map((photo) => photo.trashedAt || photo.isSlide || photo.sourceAssetID || !free(photo) ? photo : ({
        ...photo, isConverted: !!look || photo.isConverted,
        adjustments: { ...photo.adjustments, ...(look || {}), crop: photo.adjustments.crop,
          rotationQuarterTurns: rig.turns, isHorizontallyFlipped: rig.flipped },
      })),
    }
  }
  let opened: Recipe | undefined
  let cropBaseline: Pick<FilmAdjustments, 'crop' | 'straightenDegrees'> | undefined,
    cropDrag: { group: string; crop?: FrameCrop; degrees: number } | undefined
  let anchor = state.selectedAssetID,
    group: string | undefined,
    worker: Worker | undefined
  /** Where the photos were when the letter went down, as in Studio. */
  let pressed: { group: string; control: SpeedEditControl; ids: string; starts: Map<string, number>; offset: number } | undefined
  let blend: { before: FilmRoll[]; preset: FilmAdjustments } | undefined
  /** The step that removed a roll last. */
  let removal = 0
  const undo: Snapshot[] = [],
    redo: Snapshot[] = []
  const title = (key: string, subject?: string): StudioPhrase[] => [
    { key, arguments: [] },
    ...(subject ? [{ key: 'studio.literal', arguments: [' · ' + subject] }] : []),
  ]
  /** Every edit, including one finished by a prompt, shares the same list. */
  const remember = (nameParts: StudioPhrase[], before = state) => {
    if (redo.length && removal > undo.length && nameParts[0]?.key !== editTitles.removeRoll) removal = 0
    undo.push(taken(before))
    redo.length = 0
    group = undefined
    const steps = (state.editHistory ?? []).slice(0, undo.length - 1)
    steps.push({ id: id(), date: now(), name: studioText(nameParts), nameParts, position: undo.length })
    if (undo.length <= 200) return steps
    undo.shift()
    if (removal) removal--
    return steps.slice(1).map((step, i) => ({ ...step, position: i + 1 }))
  }
  /** Studio renders the photos one after the other; `?sharing=ms` for each. */
  let sharing = 0,
    sharingStitching: number | undefined,
    dragging = false
  const share = (total: number, done: () => void, stitching?: number, threeLight?: number, exposureBracket?: number) => {
    clearInterval(sharing)
    sharingStitching = stitching
    const each = Number(q.get('sharing') ?? 0)
    if (!each) {
      sharingStitching = undefined
      return done()
    }
    let completed = 0
    patch({ sharing: { completed, total, stitching, threeLight, exposureBracket } })
    sharing = window.setInterval(() => {
      if (++completed < total) return patch({ sharing: { completed, total, stitching, threeLight, exposureBracket } })
      clearInterval(sharing)
      sharingStitching = undefined
      patch({ sharing: undefined })
      done()
    }, each)
  }
  /** Finished files for another program, right behind their photos. */
  function retouch(ids: string[], others: string[], left: string) {
    const editor = state.preferences.editor!
    share(ids.length, () => {
      if (ids.length) {
        patch({ editHistory: remember(title('undo.retouch')) })
      }
      const created: string[] = []
      let metadata = state.metadata, density = state.density
      const rolls = state.rolls.map((r) => {
        let assets = r.assets
        for (const source of r.assets.filter((x) => ids.includes(x.id))) {
          const key = id(), stem = source.filename.replace(/\.[^.]+$/, '')
          const taken = (name: string) => state.rolls.some((x) => x.assets.some((y) => y.retouchedFrom && y.filename === name))
          let filename = stem + '.tif'
          for (let n = 2; taken(filename); n++) filename = `${stem}-${n}.tif`
          const last = assets.findLastIndex((x) => x.id === source.id || x.retouchedFrom === source.id)
          assets = assets.toSpliced(last + 1, 0, {
            ...source, id: key, filename, retouchedFrom: source.id, isSlide: true, isConverted: false, isEdited: false,
            adjustments: { ...defaults, ...neutralTones }, filmAnalysis: undefined, otherDevelopment: undefined, snapshots: undefined,
            isLocked: undefined, isBlackAndWhite: undefined, otherMonochrome: undefined,
            copyOf: undefined, copyIndex: undefined,
          })
          metadata = { ...metadata, [key]: metadata[source.id] }
          density = { ...density, [key]: density[source.id] }
          created.push(key)
        }
        return assets === r.assets ? r : { ...r, assets }
      })
      if (created.length) {
        const at = state.filteredAssets.flatMap((x) => [x, ...created.filter((key) =>
          rolls.some((r) => r.assets.some((a) => a.id === key && a.retouchedFrom === x)))])
        patch({ rolls, metadata, density, filteredAssets: at, selectedAssetID: created[0], selectedAssetIDs: [...created, ...others] })
      }
      notice(t('studio.retouchOpened', editor, created.length + others.length) + left)
    })
  }
  /** The selected shots as one new original behind the first. */
  function stitch(ids: string[]) {
    const step = Math.max(1, Number(q.get('sharing') ?? 0) ? 5 : 1)
    share(100 / step, () => {
      const first = state.rolls.flatMap((r) => r.assets).find((x) => x.id === ids[0])
      if (!first) return
      const editHistory = remember(title('command.stitch'))
      const key = id(), filename = first.filename.replace(/\.[^.]+$/, '') + '-' + t('stitch.suffix') + '.tif'
      const whole: FilmAsset = {
        ...first, id: key, filename, url: first.url.replace(/[^/\\]+$/, filename), stitchedFrom: ids, stitchedInto: undefined,
        isConverted: false, isEdited: false, adjustments: { ...defaults }, filmAnalysis: undefined, otherDevelopment: undefined,
        snapshots: undefined, isLocked: undefined, copyOf: undefined, copyIndex: undefined, lastExport: undefined,
      }
      const rolls = state.rolls.map((r) => {
        if (!r.assets.some((x) => ids.includes(x.id))) return r
        const assets = r.assets.map((x) => (ids.includes(x.id) ? { ...x, stitchedInto: key } : x)),
          at = assets.findIndex((x) => x.id === ids[0])
        return { ...r, assets: at < 0 ? assets : assets.toSpliced(at + 1, 0, whole) }
      })
      patch({
        rolls, editHistory,
        metadata: { ...state.metadata, [key]: state.metadata[ids[0]] }, density: { ...state.density, [key]: state.density[ids[0]] },
        filteredAssets: state.filteredAssets.flatMap((x) => (x === ids[0] ? [x, key] : [x])),
        selectedAssetID: key, selectedAssetIDs: [key],
      })
      notice(t('studio.stitched', ids.length, filename, 11040, 7328))
    }, ids.length)
  }
  function readNegative() {
    const owner = state.rolls.find((r) => r.assets.some((x) => x.id === state.selectedAssetID)),
      seen = owner?.assets.find((x) => x.id === state.selectedAssetID),
      bw = films(state.rolls).find((f) => f.name === owner?.filmStock)?.family === 'blackAndWhiteNegative',
      shown = seen?.isConverted && !seen.isSlide && state.selectedSection !== 'trash' && !state.missingOriginals.includes(seen.id)
    state.negative = shown ? negative(owner!, seen, bw, measured, negativeOpen, measuring) : undefined
    // The density range is measured by the engine.
    state.paperAdvice = shown && bw && seen.adjustments.monochrome?.isEnabled
      ? [{ key: 'mono.paperAdvice', arguments: ['1', '1.32', '130'] }] : undefined
  }
  readNegative()
  // Keep the fixture on the roll, so switching rolls and undo restore its source too.
  type EdgeRoll = FilmRoll & { mockEdge?: StudioState['filmEdge'] }
  /** `?filmEdge`: the first photo wants the film of its roll. A value names the state of the source. */
  const edgeMode = q.get('filmEdge')
  if (edgeMode !== null) {
    const roll = state.rolls.find((r) => r.assets.some((a) => a.id === state.selectedAssetID))!
    const source = roll.assets.find((a) => a.id !== state.selectedAssetID && a.isConverted && !a.isSlide)
    state.rolls = state.rolls.map((r) => r !== roll ? r : {
      ...r,
      assets: r.assets.map((a) => a.id === state.selectedAssetID
        ? { ...a, isConverted: true, isSlide: false, adjustments: { ...a.adjustments, filmEdgeChoice: 'roll' as const, preserveSprockets: false } } : a),
    })
    const current = state.rolls.find((r) => r.id === roll.id) as EdgeRoll
    current.mockEdge = {
      measurement: edgeMode === 'measuring' ? { phase: 'measuring', progress: 0 }
        : ['', 'source', 'offline'].includes(edgeMode) ? { phase: 'idle', progress: 0 } : { phase: 'refused', progress: 0, reason: edgeMode },
      sourceAssetID: edgeMode === 'source' || edgeMode === 'offline' ? source?.id : undefined,
      sourceFormat: edgeMode === 'source' || edgeMode === 'offline' ? 'perforated35' : undefined,
      sourceAvailable: edgeMode === 'source', candidates: [],
    }
  }
  /** The roll's film, as Studio lays it out around a picture. */
  function rollEdge(s: StudioState, a: FilmAsset, picture: { width: number; height: number }): Partial<StudioState> {
    const wants = a.isConverted && !a.isSlide && a.adjustments.filmEdgeChoice === 'roll'
    const roll = s.rolls.find((r) => r.assets.includes(a)) as EdgeRoll
    const base = roll?.mockEdge ?? { measurement: { phase: 'idle' as const, progress: 0 }, sourceAvailable: false, candidates: [] }
    const blocked = s.protection && s.protection !== 'saveFailed' ? 'readOnly' : undefined
    const filmEdge = { ...base, blocked, candidates: wants ? roll.assets.filter((x) => x.isConverted && !x.isSlide && !x.trashedAt && !x.sourceCrop).map((x) => x.id) : [] }
    if (!wants || !base.sourceAssetID) return { filmEdge, filmEdgeMount: undefined }
    const plain = base.sourceFormat === 'unperforated120'
    const wide = picture.width >= picture.height, frame = plain
      ? { x: 0.035, y: 0.05, width: 0.93, height: 0.9 }
      : { x: 0.03, y: 0.16, width: 0.94, height: 0.68 }
    const box = (x: number, y: number) => {
      const [l, u, w, h] = wide ? [x, y, 5, 8] : [y, x, 8, 5]
      return `M${l} ${u}L${l + w} ${u}L${l + w} ${u + h}L${l} ${u + h}Z`
    }
    const tones = { warmWhite: ['rgb(34 31 29)', 'rgb(247 243 236)'], charcoal: ['rgb(25 25 27)', 'rgb(226 227 228)'], transparent: ['rgb(53 53 55)', 'rgb(243 243 243)'] }
    const pictureFrame = wide ? frame : { x: frame.y, y: frame.x, width: frame.height, height: frame.width }
    const [film, paper] = tones[a.adjustments.borderTone]
    return { filmEdge, filmEdgeMount: {
      canvas: { width: Math.round(picture.width / pictureFrame.width), height: Math.round(picture.height / pictureFrame.height) },
      pictureFrame, tone: a.adjustments.borderTone, film, paper,
      holes: plain ? '' : Array.from({ length: 8 }, (_, i) => box(4 + i * 12.5, 4) + box(4 + i * 12.5, 88)).join(''),
    } }
  }
  if (q.has('exposureHint') && state.rolls[0])
    state.rollExposureHints = { [state.rolls[0].id]: '翻拍曝光在这一卷里变化了约 0.6 档（快门 1/80–1/200）' }
  if (q.has('renamedFolder')) {
    const asset = state.rolls[0]?.assets[0]
    if (asset) {
      state.missingOriginals = [asset.id]
      state.renamedFolderOffer = {
        partial: false,
        offlineVolume: false,
        searchIncomplete: false,
        relinkAllRollIDs: [state.rolls[0].id],
        relinkAll: [{ rollID: state.rolls[0].id, folder: 'file:///Scans/胶卷 100_20250605-柯达GC400' }],
        offlineRollIDs: [],
        candidates: [{ folder: 'file:///Scans/胶卷 100_20250605-柯达GC400', likelyRollIDs: [state.rolls[0].id], matches: [{ rollID: state.rolls[0].id, matched: 1, total: 1 }] }],
      }
      // A folder with only some of the originals: beside the whole one, or alone.
      const part = { folder: 'file:///Scans/选片', likelyRollIDs: [], matches: [{ rollID: state.rolls[0].id, matched: 1, total: 2 }] }
      if (q.get('renamedFolder') === 'mixed') state.renamedFolderOffer.candidates.unshift(part)
      if (q.get('renamedFolder') === 'part') state.renamedFolderOffer = { ...state.renamedFolderOffer, partial: true, relinkAll: [], relinkAllRollIDs: [], candidates: [part] }
    }
  }
  /** What the button of the import notice converts, while it is shown. */
  let imported: string[] = []
  let firstRoll: { id: string; photos: string[] } | undefined
  let offered: NoticeAction | undefined
  const notice = (message: string, action?: NoticeAction) => {
    offered = action
    if (!action?.startsWith('convert')) imported = []
    receive({ v: 1, kind: 'event', event: 'studio.notice', payload: { message: [{ key: 'studio.literal', arguments: [message] }], action } })
  }
  /** How far the simulated film lies askew, clockwise. */
  const tilt = Number(q.get('tilt') ?? 0)
  /** Where the photo in view lies on its scan, as StudioBridge+Snapshot tells. */
  function shown(s: StudioState): Partial<StudioState> {
    const a = s.rolls.flatMap((r) => r.assets).find((x) => x.id === s.selectedAssetID)
    if (!a) return { picture: undefined, wholePicture: undefined, cropWidth: undefined, cropHeight: undefined, cropGuideLines: undefined, filmEdge: undefined, filmEdgeMount: undefined }
    const m = s.metadata[a.id],
      scan = { width: m.pixelWidth, height: m.pixelHeight },
      crop = pictureOf(a, scan, 'crop'),
      rect = a.adjustments.crop?.rect ?? full,
      odd = (a.adjustments.rotationQuarterTurns ?? 0) % 2
    return {
      metadata: { ...s.metadata, [a.id]: { ...m, orientedPixelWidth: odd ? m.pixelHeight : m.pixelWidth, orientedPixelHeight: odd ? m.pixelWidth : m.pixelHeight } },
      picture: pictureOf(a, scan, 'finished'),
      ...rollEdge(s, a, pictureOf(a, scan, 'finished')),
      wholePicture: pictureOf(a, scan, 'whole'),
      nearCropFormat: cropOptions.filter((o) => o.size)
        .map(({ id }) => ({ id, distance: Math.abs(Math.log(ratios[id] / Math.max(crop.width / crop.height, crop.height / crop.width))) }))
        .sort((a, b) => a.distance - b.distance).find((o) => o.distance <= Math.log(1.04))?.id,
      cropWidth: crop.width,
      cropHeight: crop.height,
      cropGuideLines: guideLines(s.cropGuide, (crop.width * rect.width) / (crop.height * rect.height)),
    }
  }
  let folded = new Set<string>()
  state = { ...state, ...shown(state), filmStocks: films(state.rolls), rollList: rollList(state, '', 'none', folded) }
  if (state.selectedAssetID) places.set(collection(state), state.selectedAssetID)
  function publish(next: StudioState, refresh = false) {
    const previous = state
    next = { ...next, editPosition: undo.length, canUndo: !!undo.length, canRedo: !!redo.length,
      undoTarget: next.editHistory?.[undo.length - 1]?.nameParts, redoTarget: next.editHistory?.[undo.length]?.nameParts }
    const renderRevisions = { ...state.renderRevisions }
    for (const r of next.rolls) {
      const prior = state.rolls.find((old) => old.id === r.id)
      if (r === prior) continue
      r.assets.forEach((asset, i) => {
        if (asset !== prior?.assets[i] || r.filmStock !== prior?.filmStock || r.flatFieldProfile !== prior.flatFieldProfile)
          renderRevisions[asset.id] = state.revision + 1
      })
    }
    state = { ...marked(refresh ? browse(next) : next), revision: state.revision + 1, renderRevisions }
    if (state.tether) {
      const { settings, session } = state.tether
      const missingPlan = settings.exportPlanID && !state.exportPlans.plans.some((p) => p.id === settings.exportPlanID)
      const stop = settings.autoExport && (missingPlan ? 'plan' : state.queuePaused ? 'space' : undefined)
      const updated = {
        ...settings, ...(missingPlan && { exportPlanID: undefined }), ...(stop && { autoExport: undefined }),
      }
      const exportProblem = !updated.converts ? 'convert' : state.queuePaused ? 'space' : undefined
      state.tether = {
        ...state.tether, settings: updated, exportProblem, autoExports: !!updated.autoExport && !exportProblem,
        destination: state.exportDestinationFolder.replaceAll('/', '\\'),
        session: session && {
          ...session, exported: tetherSuccess.size, exportFailed: tetherFailures.size, outdated: staleTether().length,
          stopped: stop || session.stopped,
        },
      }
    }
    const owner = state.rolls.find((r) => r.assets.some((a) => a.id === state.selectedAssetID))
    if (state.selectedAssetID) {
      // The newest goes to the end.
      places.delete(collection(state))
      places.set(collection(state), state.selectedAssetID)
    }
    state.filmStocks = films(state.rolls)
    state.rollList = rollList(state, state.rollList.filter, state.rollList.grouping, folded)
    state.processingSource = film.source(state.rolls, owner?.id)?.name
    state.record = owner && recordState(owner.assets.find((a) => a.id === state.selectedAssetID)!.record, owner.ratedISO)
    Object.assign(state, shown(state))
    const active = state.rolls.filter((r) => !r.removedAt), photos = state.rolls.flatMap((r) => r.assets)
    state.maskHint = (active.length === 1 && !state.batch && state.selectedSection !== 'trash' && !photos.some((x) => x.isConverted) &&
      photos.some((x) => x.id === state.selectedAssetID && !x.isSlide)) || undefined
    // Mirror Studio's short-lived offer. The last-import notice expires
    // independently, so its list cannot stand in for the first roll.
    const first = firstRoll, filter = state.libraryFilter
    const review = first && state.rolls.length === 1 && active[0]?.id === first.id &&
      !state.exportJobs.length && !state.previousExportSummary && !state.protection &&
      first.photos.length === photos.length && photos.every((a, i) =>
        a.id === first.photos[i] && !a.trashedAt && !a.lastExport && !a.stitchedInto)
    state.firstRollReviewCount = review && state.exportDraftIDs ? photos.length : undefined
    state.firstRollHint = review && state.selectedSection === 'roll' && state.selectedRollID === first.id &&
      !state.batch && !state.testStrip && !state.lightbox && !state.exportDraftIDs && !state.tether?.session &&
      !state.searchText && !filter.minimumRating && !filter.favoritesOnly && !filter.lockedOnly &&
      filter.colorLabel === undefined && !filter.exportState && filter.developmentState === 'any' &&
      state.selectedAssetIDs.length === 1 && state.selectedAssetID && !state.degraded[state.selectedAssetID] &&
      photos.some((x) => x.id === state.selectedAssetID && developed(x)) &&
      photos.every((x) => !state.missingOriginals.includes(x.id) && (!x.isLocked || developed(x)))
      ? { rollID: first.id, photoID: state.selectedAssetID, total: photos.length, remaining: photos.filter((x) => !developed(x)).length }
      : undefined
    for (const r of state.rolls) for (const x of r.assets) {
      const sharedRange = rangeRole(r, x), density = state.density[x.id]
      if (density && density.sharedRange !== sharedRange) state.density = { ...state.density, [x.id]: { ...density, sharedRange } }
    }
    if (state.consistency) {
      const roll = state.rolls.find((r) => r.assets.some((x) => x.id === state.selectedAssetID))
        ?? state.rolls.find((r) => r.id === state.consistency!.rollID)
      const lights = !!state.consistency.lights
      state.consistency = roll && consistency(roll, state.selectedAssetID, state.consistency.pending)
      if (lights && state.consistency)
        state.consistency.lights = lightGroups(state.consistency.report.frames, state.selectedAssetIDs, roll!.assets.find((x) => x.id === state.selectedAssetID))
    }
    if (state.densitometer) {
      const moved = previous.selectedAssetID !== state.selectedAssetID
      state.densitometer = densitometer(moved ? { ...state, densitometer: { ...state.densitometer, spots: [] } } : state)
    }
    const seen = photos.find((x) => x.id === state.selectedAssetID)
    if (state.exportDraftIDs) {
      state.exportProofBlock = state.protection === 'locked' || state.protection === 'readonly' || state.protection === 'damaged'
        ? 'locked' : state.batch || state.exportJobs.some((j) => j.status === 'queued' || j.status === 'running')
          ? 'busy' : state.missingOriginals.includes(state.exportDraftIDs[0]) ? 'offline' : undefined
    } else {
      state.exportProofBlock = undefined
      state.exportProof = undefined
      state.exportProofEstimate = undefined
    }
    if (state.lightbox || state.exportDraftIDs || !seen || !(seen.isConverted || seen.isSlide) || monochrome(seen)) state.castView = undefined
    readNegative()
    if (state.lightbox) {
      const selected = state.selectedAssetID,
        ids = lightboxPhotos(state),
        roll = state.rolls.find((r) => r.assets.some((x) => x.id === selected)),
        before = previous.lightbox
      state.lightbox = !selected || !ids.includes(selected) || (state.lightbox.survey && ids.length < 2) ? undefined : {
        ...state.lightbox, survey: state.lightbox.survey ? ids : undefined,
        viewID: previous.selectedAssetID === selected ? state.lightbox.viewID : id(),
        surveySizes: state.lightbox.survey && ids.map((id) => {
          const a = state.rolls.flatMap((r) => r.assets).find((x) => x.id === id)!,
            { width, height } = pictureOf(a, { width: state.metadata[id].pixelWidth, height: state.metadata[id].pixelHeight }, 'finished')
          return { width, height }
        }),
        position: ids.indexOf(selected) + 1, count: ids.length,
        showsOriginal: state.lightbox.showsOriginal && previous.selectedAssetID === selected,
        details: [roll?.name, [roll?.filmStock, roll?.ratedISO].filter(Boolean).join(' @ '), roll?.filmCamera, roll?.filmLens]
          .filter((x): x is string => !!x),
      }
      if (previous.selectedAssetID !== selected || before?.isPlaying !== state.lightbox?.isPlaying ||
          previous.lightboxSettings.interval !== state.lightboxSettings.interval) play()
    }
    followSecond()
    receive({ v: 1, kind: 'event', event: 'studio.state', payload: state })
  }
  /** As LibraryStore+SecondDisplay decides it. */
  let secondLock: string | undefined
  function followSecond() {
    const second = state.secondDisplay,
      photos = state.rolls.flatMap((r) => r.assets)
    if (!second.isOpen || !photos.some((x) => x.id === secondLock && !x.trashedAt)) secondLock = undefined
    const several = state.selectedAssetIDs.length > 1 && state.selectedAssetIDs.length < 10
      ? state.filteredAssets.filter((x) => state.selectedAssetIDs.includes(x)) : [],
      one = state.selectedAssetID ? [state.selectedAssetID] : []
    const shown = !second.isOpen ? [] : secondLock ? [secondLock]
      : second.content !== 'lightbox' ? one : state.lightbox ? state.lightbox.survey ?? one : several.length > 1 ? several : one
    const roll = state.rolls.find((r) => r.assets.some((x) => x.id === shown[0]))
    state.secondDisplay = {
      ...second, photos: shown, isLocked: !!secondLock,
      details: second.content === 'lightbox' && shown.length === 1
        ? [roll?.name, roll?.filmStock, roll?.filmCamera, roll?.filmLens].filter((x): x is string => !!x) : undefined,
    }
  }
  function lightboxPhotos(s: StudioState) {
    const assets = new Map(s.rolls.flatMap((r) => r.assets.map((x) => [x.id, x])))
    return tour.filter((id) => assets.has(id) && !!assets.get(id)!.trashedAt === (s.selectedSection === 'trash'))
  }
  function play() {
    clearTimeout(slide)
    if (!state.lightbox?.isPlaying) return
    slide = window.setTimeout(() => {
      const ids = lightboxPhotos(state),
        next = ids[ids.indexOf(state.selectedAssetID!) + 1] ?? (state.lightboxSettings.loops ? ids[0] : undefined)
      if (next) patch({ selectedAssetID: next, selectedAssetIDs: [next] })
      else patch({ lightbox: { ...state.lightbox!, isPlaying: false } })
    }, state.lightboxSettings.interval * 1000)
  }
  /** Out of the trash. The first photo brings its removed roll back. */
  function recover(s: StudioState, ids: Set<string>) {
    s.rolls = s.rolls.map((r) => r.assets.some((x) => ids.has(x.id))
      ? { ...r, removedAt: undefined, assets: r.assets.map((x) => (ids.has(x.id) ? { ...x, trashedAt: undefined } : x)) } : r)
  }
  const patch = (p: Partial<StudioState>) => publish({ ...state, ...p })
  const check = mockCheck(q, () => state, patch)
  let stoppedOnce = false, failures = Number(q.get('failures')), failedOnce = false,
    queueTimer = 0
  const exported = { completed: 0, failed: 0, skippedMasters: 0, file: '' }
  // A 45 MB installer over a slow line.
  const packageSize = 45_120_000
  let received = 0,
    broken = 0,
    updateTimer = 0
  function updateProgress(phase: UpdatePhase) {
    const found = phase !== 'checking'
    receive({
      v: 1, kind: 'event', event: 'studio.update',
      payload: {
        phase, version: found ? state.availableVersion : '', received: found ? received : 0, total: found ? packageSize : 0,
        minutesLeft: phase === 'downloading' ? Math.ceil((packageSize - received) / 115_000 / 60) : undefined,
      },
    })
  }
  function pump() {
    if (queueTimer || state.queuePaused || state.protection === 'locked') return
    const job = state.exportJobs.find((j) => j.status === 'queued')
    if (!job) return
    if (q.has('fullDisk') && !stoppedOnce) {
      stoppedOnce = true
      const queueProblem = [{ key: 'studio.fullDisk', arguments: [String(state.exportJobs.filter((j) => j.status === 'queued').length)] }]
      patch({ queuePaused: true, queueProblem })
      receive({ v: 1, kind: 'event', event: 'studio.notice', payload: { message: queueProblem, action: 'queue' } })
      return
    }
    const update = (values: Partial<ExportJob>) =>
      patch({ exportJobs: state.exportJobs.map((j) => (j.id === job.id ? { ...j, ...values } : j)) })
    update({ status: 'running', startedAt: now() })
    queueTimer = window.setTimeout(
      () => {
        queueTimer = 0
        // Another program wrote a file of this name in the meantime.
        const taken = q.has('taken') && state.exportSameName === 'skip'
        if (taken && state.exportJobs.find((j) => j.id === job.id)?.status === 'running') {
          disk.add(job.destinationURL)
          update({ status: 'completed', skipped: true, finishedAt: now() })
        } else if (state.exportJobs.find((j) => j.id === job.id)?.status === 'running') {
          const failed = failures-- > 0 || (q.has('fail') && !failedOnce) || state.missingOriginals.includes(job.asset.id)
          if (tetherJobs.has(job.id)) {
            if (failed) tetherFailures.add(job.asset.id)
            else {
              tetherFailures.delete(job.asset.id)
              tetherSuccess.add(job.asset.id)
            }
          }
          if (failed) failedOnce = true
          if (failed) exported.failed++
          else {
            exported.completed++
            exported.file = job.destinationURL
            disk.add(job.destinationURL)
          }
          update({
            status: failed ? 'failed' : 'completed',
            finishedAt: now(),
            failureMessage: failed ? t('writeFailed') : undefined,
          })
          if (!failed) {
            const lastExport = { date: now(), url: job.destinationURL, edits: picture(job.asset), grayscale: job.recipe.grayscale }
            publish({ ...state, rolls: state.rolls.map((r) => ({
              ...r, assets: r.assets.map((x) => (x.id === job.asset.id ? { ...x, lastExport } : x)),
            })) }, true)
          }
        }
        if (!state.exportJobs.some((j) => j.status === 'queued') && exported.completed + exported.failed) {
          const bad = exported.failed > 0
          offered = bad ? 'queue' : 'reveal'
          receive({
            v: 1,
            kind: 'event',
            event: 'studio.notice',
            payload: {
              message: [
                { key: bad ? 'studio.failed' : 'studio.done', arguments: [String(bad ? exported.failed : exported.completed)] },
                ...(exported.skippedMasters ? [{ key: 'studio.literal', arguments: [' · '] },
                  { key: skipKey(state.exportRecipe), arguments: [String(exported.skippedMasters)] }] : []),
              ],
              action: offered,
            },
          })
          // As if a click on the notification of the system had led back here.
          if (q.has('noticed')) receive({ v: 1, kind: 'event', event: 'studio.opened', payload: { queue: bad } })
          exported.completed = exported.failed = exported.skippedMasters = 0
        }
        pump()
      },
      q.has('slow') ? 8000 : 800,
    )
  }
  /** What the last batch could not do. */
  let left: FailedPhoto[] = []
  /** The files on the pretended disk. */
  const disk = new Set<string>()
  function skipKey(recipe: ExportRecipe) {
    return includesDNG(recipe, state.exportPlans) ? 'studio.skippedNegatives' : 'studio.skippedMasters'
  }
  function skippedMasters(ids: string[], recipe: ExportRecipe) {
    const { plans, selected } = state.exportPlans
    if (!negativeMaster(recipe) && !plans.some((p) => selected.includes(p.id) && negativeMaster(p.recipe))) return 0
    const keys = new Set(ids)
    return state.rolls.flatMap((r) => r.assets).filter((a) => keys.has(a.id) && !canExportMaster(a)).length
  }
  /** Under which name each file is written, as `ExportTargets` decides. */
  function exportTargets(ids: string[], recipe: ExportRecipe, folder: string, policy: SameNamePolicy, sequences?: Map<string, number>) {
    const { plans, selected, usesSubfolders } = state.exportPlans,
      outputs = [
        { recipe, folder },
        ...plans.filter((p) => !sequences && selected.includes(p.id)).map((p) => ({
          recipe: p.recipe, folder: folder + (usesSubfolders ? '/' + component(p.name) : ''),
        })),
      ],
      used = new Set(state.exportJobs
        .filter((j) => policy === 'rename' || j.status === 'queued' || j.status === 'running').map((j) => j.destinationURL))
    const names = new Map<string, string>(), usedNames = new Set<string>(), counts = new Map<string, number>()
    if (state.exportPlans.usesRollFolders) {
      for (const roll of state.rolls.filter((r) => !r.removedAt)) {
        const stem = component(roll.name) || 'JNL'
        let name = stem, n = 2
        while (usedNames.has(name.toLowerCase())) name = stem + ' (' + n++ + ')'
        usedNames.add(name.toLowerCase())
        names.set(roll.id, name)
      }
    }
    return ids.flatMap((key, index) => outputs.flatMap(({ recipe: draft, folder: destination }, output) => {
      const recipe = outputRecipe(draft),
        r = state.rolls.find((r) => r.assets.some((a) => a.id === key))!,
        asset = r.assets.find((a) => a.id === key)!,
        name = names.get(r.id)
      if (!output) counts.set(r.id, (counts.get(r.id) ?? 0) + 1)
      if (negativeMaster(recipe) && !canExportMaster(asset)) return []
      const base = folder + (name ? '/' + name : '') + destination.slice(folder.length) + '/' +
        filename(asset, r, sequences?.get(key) ?? (name ? counts.get(r.id)! : index + 1), recipe)
      let url = base,
        n = 2,
        outcome: 'new' | 'renamed' | 'skipped' | 'replaced' = 'new'
      for (;;) {
        if (!used.has(url)) {
          if (!disk.has(url)) break
          if (policy !== 'rename' && (url === base || asset.lastExport?.url === url)) {
            outcome = policy === 'skip' ? 'skipped' : 'replaced'
            break
          }
        }
        url = base.replace(/(\.[^.]+)$/, '-' + n++ + '$1')
        outcome = 'renamed'
      }
      used.add(url)
      const grayscale = grayOutput(asset, recipe)
      const resolved: ExportRecipe = { ...recipe, grayscale, colorSpace: grayscale ? 'sRGB' : recipe.colorSpace }
      return [{ asset, r, recipe: resolved, url, outcome, wantsGray: recipe.grayscale, output }]
    }))
  }
  function proofEstimate(recipe: ExportRecipe, folder: string, policy: SameNamePolicy, bytes: number) {
    const targets = exportTargets(state.exportDraftIDs ?? [], recipe, folder, policy)
    const written = targets.filter((f) => f.outcome !== 'skipped')
    const total = written.reduce((n, f) => n + (!f.output ? bytes : f.recipe.format === 'jpeg' ? 280000 : 3240000), 0)
    return {
      files: written.length, skipped: targets.length - written.length, sampleSkipped: targets[0]?.outcome === 'skipped',
      missing: 0, rough: written.filter((f) => f.output).length, kilobytes: Math.ceil(total / 1000),
    }
  }
  function queueJobs(ids: string[], settings: ExportRecipe, folder: string, policy: SameNamePolicy, sequences?: Map<string, number>) {
    const jobs: ExportJob[] = []
    for (const { asset, r, recipe, url, outcome } of exportTargets(ids, settings, folder, policy, sequences)) {
      if (outcome === 'skipped') continue
      jobs.push({
        id: id(),
        asset,
        recipe,
        destinationURL: url,
        metadata: {
          title: asset.filename,
          rating: asset.rating,
          colorLabel: asset.colorLabel,
          rollName: r.name,
          filmStock: r.filmStock,
          filmCamera: r.filmCamera,
          filmLens: r.filmLens,
          ratedISO: r.ratedISO,
          rollNotes: r.rollNotes,
        },
        colorLook: state.colorLooks.find((l) => l.id === asset.adjustments.colorLookID),
        flatFieldProfile: r.flatFieldProfile,
        status: 'queued',
        createdAt: now(),
        cancellationRequested: false,
      })
    }
    return jobs
  }
  /** What an export takes and what it leaves out, as `exportScope(of:)` decides. */
  let previous: { recipe: ExportRecipe; folder: string; policy: SameNamePolicy } | undefined
  let folderBeforePick: string | undefined
  function beginExport(ids: string[], offersConversion = true, quick = false) {
    const assets = new Map(state.rolls.flatMap((r) => r.assets).map((x) => [x.id, x]))
    const photos = ids.flatMap((x) => assets.get(x) ?? []).filter((x) => !x.trashedAt)
    const online = photos.filter((x) => !state.missingOriginals.includes(x.id)),
      ready = online.filter((x) => developed(x)),
      undeveloped = online.filter((x) => !developed(x)).map((x) => x.id),
      offline = photos.filter((x) => state.missingOriginals.includes(x.id)).map((x) => x.id)
    let reason = ''
    if (quick && ready.length) {
      if (!previous) reason = 'studio.firstExport'
      else {
        const { recipe, folder, policy } = previous, ids = ready.map((x) => x.id)
        if (q.has('lostFolder')) reason = 'studio.reviewFolder'
        else if (q.has('full')) reason = 'studio.reviewSpace'
        else if (exportTargets(ids, recipe, folder, policy).some((f) => f.outcome === 'replaced')) reason = 'studio.reviewReplace'
        else {
          const omitted = skippedMasters([...ids, ...undeveloped], recipe)
          if (includesDNG(recipe, state.exportPlans)) patch({ exportDraftIDs: ids })
          if (omitted) patch({ exportSkipped: { undeveloped, offline } })
          run({ type: 'export', ids, recipe, folder, sameName: policy })
          if (!omitted && undeveloped.length + offline.length) notice(t('studio.queued', ids.length) + t('studio.skippedPhotos', undeveloped.length + offline.length))
          return
        }
      }
    }
    const dates = ready.flatMap((a) => a.record?.exposedAt ? [a.record.exposedAt] : [])
    if (ready.length)
      return patch({
        exportSetupReason: reason ? [{ key: reason, arguments: [] }] : undefined,
        exportDateNotice: [!dates.length ? { key: 'export.noDate', arguments: [] }
          : dates.length === ready.length && new Set(dates).size === 1
            ? { key: 'export.oneDate', arguments: [dates[0]] }
            : { key: 'export.manyDates', arguments: [String(dates.length), String(ready.length)] }],
        exportDraftIDs: ready.map((x) => x.id),
        exportSkipped: undeveloped.length + offline.length ? { undeveloped, offline } : undefined,
      })
    if (undeveloped.length) {
      if (quick && previous && skippedMasters(undeveloped, previous.recipe))
        return notice(t(skipKey(previous.recipe), undeveloped.length))
      if (!offersConversion) return
      promptReply = (accepted) => {
        if (accepted) batch(undefined, undeveloped, () => beginExport(ids, false))
      }
      receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
        id: id(),
        title: [{ key: 'studio.exportConvert', arguments: [] }],
        message: [{ key: 'studio.exportConvertHint', arguments: [String(undeveloped.length)] }],
        accept: [{ key: 'studio.exportConvertAccept', arguments: [] }],
        cancel: [{ key: 'studio.cancel', arguments: [] }],
        warning: false,
      } })
    } else if (offline.length) notice(t('studio.exportOffline', offline.length))
  }
  const taken = (s: StudioState): Snapshot => ({ ...snapshot(s), mark: { log: written, count: written.length } })
  const photo = (s: StudioState, id?: string) => s.rolls.flatMap((r) => r.assets).find((x) => x.id === id)
  const queued = (s: StudioState, id?: string) => !!id && !!s.batch?.waiting.includes(id)
  /** Which photos may change, as `hold(on:framing:)` decides it in Swift. */
  const held = (s: StudioState, id?: string, framing = false) => {
    const a = photo(s, id)
    if (!a || queued(s, id) || a.isLocked) return !!a
    return framing && s.rolls.some((r) => r.assets.some((x) => x.isLocked && (x.copyOf ?? x.id) === (a.copyOf ?? a.id)))
  }
  let skipped: string[] = []
  /** What a command adds about the photos it left alone. */
  const leftLocked = (s: StudioState, ids: Iterable<string>, framing = false) => {
    const all = [...ids].filter((id) => held(s, id, framing) && !queued(s, id))
    if (all.length) skipped = all
    return all.length ? t('studio.leftLocked', all.length) : ''
  }
  let written: Written[] = []
  function batch(rollID?: string, photos?: string[], completion?: () => void, untouched = '') {
    if (state.batch) return
    const scope = photos ?? (rollID
      ? state.rolls
          .find((r) => r.id === rollID)
          ?.assets.filter((a) => !a.trashedAt)
          .map((a) => a.id)
      : state.filteredAssets)
    const ids = new Set(scope),
      items = state.rolls.flatMap((r) => r.assets).filter((a) => !developed(a) && ids.has(a.id)),
      slides = state.rolls.flatMap((r) => r.assets).filter((a) => a.isSlide && ids.has(a.id)).length,
      skipped = untouched + (slides ? t('studio.skippedSlides', slides) : '')
    if (!items.length) return notice(t('noWork') + skipped)
    patch({ editHistory: remember(title(editTitles.batch)) })
    let completed = 0
    left = []
    written = []
    const log = written, waiting = items.map((x) => x.id)
    patch({ failures: undefined })
    const tick = () => {
      // The step that began it was taken back.
      if (log !== written) return
      const next = waiting.includes(state.selectedAssetID ?? '') ? state.selectedAssetID : waiting[0],
        asset = items.find((x) => x.id === next)
      if (!asset || state.batch?.isCancelling) {
        const cancelled = !!state.batch?.isCancelling
        patch({ batch: undefined })
        notice(
          (cancelled ? t('studio.cancelled', completed) + (left.length ? t('studio.cancelledFailures', left.length) : '')
            : left.length ? t('studio.batchFailures', left.length) : t('studio.converted', completed)) + skipped,
          left.length ? 'failures' : undefined,
        )
        if (!cancelled) completion?.()
        return
      }
      patch({
        batch: {
          kind: 'conversion',
          completed,
          total: items.length,
          currentFilename: asset.filename,
          failed: left.length,
          isCancelling: false,
          waiting: [...waiting],
        },
      })
      setTimeout(() => {
        if (log !== written) return
        if (!state.batch?.isCancelling) {
          waiting.splice(waiting.indexOf(asset.id), 1)
          if (state.missingOriginals.includes(asset.id) || state.degraded[asset.id] || (q.has('broken') && /_00[57]\./.test(asset.filename)))
            left.push({ id: asset.id, filename: asset.filename, reason: [{ key: 'studio.unsupported', arguments: [asset.filename] }] })
          else {
            const home = state.rolls.find((r) => r.assets.some((a) => a.id === asset.id))!,
              values = { isConverted: true, isEdited: true, filmAnalysis: analysis(), adjustments: balanced(home.assets.find((a) => a.id === asset.id)!, home, state.preferences) }
            log.push({ id: asset.id, values })
            publish({ ...state, batch: { ...state.batch!, waiting: [...waiting] }, rolls: write(state.rolls, [{ id: asset.id, values }]) }, true)
          }
          completed++
        }
        tick()
      }, Number(q.get('batch')) || 300)
    }
    tick()
  }
  function applyingPreset(d: FilmAdjustments, preset: FilmAdjustments) {
    const { negativeConversionMethod, densityCalibration, paperResponse, skinProtection } = d
    return { ...paste(d, preset), negativeConversionMethod, densityCalibration, paperResponse, skinProtection }
  }
  let promptReply: ((include: boolean, alternative?: boolean, text?: string) => void) | undefined
  /** The photos of a new roll by folder, in the order of their paths. */
  function folders(paths: string[]) {
    const found = new Map<string, string[]>()
    for (const path of paths) {
      const folder = path.split(/[\\/]/).slice(0, -1).join('/')
      found.set(folder, [...(found.get(folder) ?? []), path])
    }
    return [...found].sort(([a], [b]) => a.localeCompare(b, undefined, { numeric: true }))
  }
  let cardDestination = ''
  const cardFolder = 'D:/Studio/100CAM'
  function cardPrompt(title: string, args: string[], message: string, values: string[], accept: string, alternative: string,
                      reply: (accepted: boolean, alternative?: boolean) => void) {
    promptReply = reply
    receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
      id: id(), title: [{ key: 'card.' + title, arguments: args }], message: [{ key: message, arguments: values }],
      accept: [{ key: 'card.' + accept, arguments: [] }], alternative: [{ key: 'card.' + alternative, arguments: [] }],
      cancel: [{ key: 'studio.cancel', arguments: [] }], warning: false,
    } })
  }
  function packagePrompt(title: string, args: string[], message: [string, string[]][], accept: string, alternative: string,
                         reply: (accepted: boolean, alternative?: boolean) => void) {
    promptReply = reply
    receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
      id: id(), title: [{ key: 'package.' + title, arguments: args }],
      message: message.map(([key, values]) => ({ key: 'package.' + key, arguments: values })),
      accept: [{ key: 'package.' + accept, arguments: [] }], alternative: [{ key: 'package.' + alternative, arguments: [] }],
      cancel: [{ key: 'studio.cancel', arguments: [] }], warning: false,
    } })
  }
  /** Writes a roll package: with the originals file by file, else at once. */
  function packageRoll(r: FilmRoll) {
    const photos = r.assets.filter((x) => !x.trashedAt),
      files = [...new Set(photos.map((x) => x.url))],
      online = [...new Set(photos.filter((x) => !state.missingOriginals.includes(x.id)).map((x) => x.url))]
    const saved = () => notice(t('package.saved', r.name + '.jnlroll'))
    packagePrompt('askTitle', [r.name], [
      ['askDetail', [String(online.length), (online.length * 48.2).toFixed(1) + ' MB']],
      ...(online.length < files.length ? [['askOffline', [String(files.length - online.length)]] as [string, string[]]] : []),
    ], 'withOriginals', 'without', (all, only) => {
      if (only) saved()
      else if (all) readSlowly(online, saved, 'package.writing', 'package.cancelled')
    })
  }
  /** Opens a roll package: a name with "+" holds its originals. */
  function openPackage(path: string) {
    const name = path.split(/[\\/]/).pop()!.replace(/\+?\.jnlroll$/i, ''), full = /\+\.jnlroll$/i.test(path)
    const source = state.rolls.find((r) => r.assets.filter((x) => !x.trashedAt).length > 2)!,
      made = source.assets.filter((x) => !x.trashedAt).map((x) => ({ ...x, id: id(), copyOf: undefined, sourceAssetID: undefined, url: 'D:/Rolls/' + name + '/' + x.filename }))
    const add = (offline: number) => {
      const lost = made.slice(made.length - offline).map((x) => x.id)
      const editHistory = remember(title('package.undo'))
      const roll = { ...source, id: id(), name, sourceFolder: 'D:/Rolls/' + name, assets: made }
      publish({ ...state, rolls: [...state.rolls, roll], metadata: { ...state.metadata, ...metadata(made) }, selectedRollID: roll.id, selectedSection: 'roll', selectedAssetID: made[0].id,
        selectedAssetIDs: [made[0].id], missingOriginals: [...state.missingOriginals, ...(offline ? lost : [])], editHistory }, true)
      notice(t('package.imported', name, made.length) + (offline ? t('package.offline', offline) : ''))
    }
    const missing = () => packagePrompt('missingTitle', ['2', name], [['missingDetail', [String(made.length - 2), String(made.length)]]], 'choose', 'later',
      (choose, later) => {
        if (later) add(2)
        else if (choose) readSlowly(made.slice(-2).map((x) => x.url), () => add(0), 'studio.locating')
        else notice(t('studio.importCancelled'))
      })
    if (path.includes('damaged')) throw Error(t('package.openFailed', path.split('/').pop()!) + t('package.damaged'))
    if (!full) return missing()
    packagePrompt('unpackTitle', [name], [['unpackDetail', [String(made.length), (made.length * 48.2).toFixed(1) + ' MB']]], 'beside', 'choose', (beside, choose) => {
      if (beside || choose) readSlowly(made.map((x) => x.url), () => add(0), 'package.reading')
      else notice(t('studio.importCancelled'))
    })
  }
  let surveyedRetakes: StudioState['retakes']
  let intake: ImportProgress | undefined
  /** Reads the files one after another, as a slow disk would. */
  function readSlowly(paths: string[], done: () => void, activity?: string, cancelled = 'studio.importCancelled') {
    const show = (progress?: ImportProgress) => {
      intake = progress
      receive({ v: 1, kind: 'event', event: 'studio.importing', payload: { progress } })
    }
    let completed = -1
    const tick = () => {
      if (intake?.isCancelling) {
        show()
        return notice(t(cancelled))
      }
      if (completed >= paths.length) {
        show()
        return done()
      }
      show(completed < 0 ? { completed: 0, filename: '', isCancelling: false, activity } : {
        activity,
        completed, total: paths.length, filename: paths[Math.min(completed, paths.length - 1)].split(/[\\/]/).pop()!, isCancelling: false,
      })
      completed++
      setTimeout(tick, Number(q.get('slow')) || 400)
    }
    tick()
  }
  function run(c: StudioCommand, checked = false, split?: boolean, detail = '', ready = !q.has('slow')) {
    const s = { ...state }
    const selected = new Set(s.selectedAssetIDs),
      focus = s.selectedAssetID
    const roll = s.rolls.find((r) => r.assets.some((a) => a.id === focus))
    const a = roll?.assets.find((a) => a.id === focus)
    let refresh = false,
      record = true
    const operation = (editTitles as Record<string, string>)[c.type] ?? commands.find(({ id }) => id === c.type)?.title
    let action = title(operation ?? 'inspector.develop')
    function change(fn: (a: FilmAsset) => Partial<FilmAsset>, ids = selected) {
      s.rolls = s.rolls.map((r) =>
        r.assets.some((item) => ids.has(item.id))
          ? { ...r, assets: r.assets.map((item) => (ids.has(item.id) ? { ...item, ...fn(item) } : item)) }
          : r,
      )
    }
    function refuse(id?: string) {
      if (queued(s, id)) return notice(t('studio.photoWaiting'))
      notice(t(photo(s, id)?.isLocked ? 'studio.photoLocked' : 'studio.versionLocked'), photo(s, id)?.isLocked ? 'unlock' : undefined)
    }
    function edit(fn: (d: FilmAdjustments, a: FilmAsset) => Partial<FilmAdjustments>, targets = selected, develop = false) {
      const ids = new Set([...targets].filter((id) => !held(s, id)))
      if (targets.size && !ids.size) {
        record = false
        return refuse([...targets][0])
      }
      change(
        (item) => ({
          adjustments: { ...item.adjustments, ...fn(item.adjustments, item), geometryOrder: 'scanFirst' as const },
          isEdited: true,
          ...(develop && !item.isSlide ? { isConverted: true, filmAnalysis: item.filmAnalysis ?? analysis() } : {}),
        }),
        ids,
      )
      if (c.type !== 'adjust') s.activeDevelopmentPresetID = undefined
      refresh = true
    }
    /** The copies of a photo are the same piece of film. */
    function treat(items: FilmAsset[], kind: FilmKind) {
      const related = new Set(s.rolls.flatMap((r) => items.filter((x) => r.assets.includes(x)).flatMap((x) => [x.id, ...family(r.assets, x).map((y) => y.id)])))
      change((x) => treatedAs(x, kind), related)
      s.activeDevelopmentPresetID = undefined
      refresh = true
    }
    function choose(ids: string[], primary = ids.at(-1)) {
      if (primary !== focus) s.greyPair = s.fade = undefined
      s.selectedAssetIDs = ids
      s.selectedAssetID = primary
      if (primary !== focus) {
        s.activeDevelopmentPresetID = undefined
        s.testStrip = undefined
        if (s.printer) s.printer = { isAtLimit: false, count: s.printer.count }
      }
    }
    const current = new Set(focus ? [focus] : [])
    switch (c.type) {
      case 'browse': {
        const reset = !!c.values.selectedSection
        const { albumOrder, ...values } = c.values
        const next = browse({ ...s, ...values, albumOrder: values.selectedAlbumID || albumOrder ? true : values.sortOrder ? undefined : s.albumOrder })
        if (reset || !next.selectedAssetID) {
          const last = places.get(collection(next))
          anchor = last && next.filteredAssets.includes(last) ? last : next.filteredAssets[0]
          next.selectedAssetIDs = anchor ? [anchor] : []
          next.selectedAssetID = anchor
          next.activeDevelopmentPresetID = undefined
        }
        return publish(next)
      }
      case 'goToRoll': {
        const r = rollShown(s)!, hides = !browse({ ...s, selectedSection: 'roll', selectedRollID: r.id, searchText: '' }).filteredAssets.includes(a!.id)
        if (hides) notice(t('studio.filterCleared'))
        places.set('roll' + r.id, a!.id)
        return run({ type: 'browse', values: { selectedSection: 'roll', selectedRollID: r.id, searchText: '',
          ...(hides && { libraryFilter: { minimumRating: 0, favoritesOnly: false, developmentState: 'any' as const } }) } })
      }
      case 'openPlace':
        if (c.target === 'roll') return run({ type: 'browse', values: { selectedSection: 'roll', selectedRollID: c.id } })
        if (c.target === 'album') return run({ type: 'browse', values: { selectedSection: 'smartAlbum', selectedAlbumID: c.id } })
        if (c.target === 'keyword') return run({ type: 'browse', values: { selectedSection: 'allPhotos', searchText: '关键词:"' + c.id + '"' } })
        if (c.target === 'preset') return run({ type: 'preset', action: 'apply', id: c.id })
        run({ type: 'filmStock', action: 'open', rollID: rollShown(s)!.id })
        return run({ type: 'filmStock', action: 'apply', name: c.id })
      case 'explain':
        return
      case 'rollList': {
        const list = s.rollList
        if (c.action === 'filter') return patch({ rollList: { ...list, filter: c.value ?? '' } })
        if (c.action === 'group') return patch({ rollList: { ...list, grouping: c.grouping! } })
        if (c.action === 'toggle') {
          folded = new Set(folded)
          if (!folded.delete(c.value!)) folded.add(c.value!)
          return patch({})
        }
        const first = list.groups.find((g) => g.rolls.length)?.rolls[0]
        if (first) run({ type: 'browse', values: { selectedSection: 'roll', selectedRollID: first } })
        return
      }
      case 'select': {
        s.presetAmount = undefined
        if (c.row) {
          const columns = c.columns ?? 1, index = s.filteredAssets.indexOf(focus ?? ''), last = s.filteredAssets.length - 1
          const next = c.row === 'up' ? index - columns
            : Math.floor(index / columns) < Math.floor(last / columns) ? Math.min(last, index + columns) : -1
          if (next < 0) return
          c.id = s.filteredAssets[next]
        }
        if (c.mode === 'all') choose(s.filteredAssets, focus ?? s.filteredAssets[0])
        else if (!c.id) choose([])
        else if (c.mode === 'range' && anchor && s.filteredAssets.includes(anchor)) {
          const x = s.filteredAssets.indexOf(anchor),
            y = s.filteredAssets.indexOf(c.id)
          choose(s.filteredAssets.slice(Math.min(x, y), Math.max(x, y) + 1), c.id)
        } else {
          anchor = c.id
          if (c.mode === 'toggle') {
            if (selected.has(c.id)) selected.delete(c.id)
            else selected.add(c.id)
            choose([...selected])
          } else choose([c.id])
        }
        return publish(s)
      }
      case 'photo':
        throw Error('Photo menus require Studio')
      case 'firstRoll': {
        const { hint, action } = c, now = s.firstRollHint
        if (!now || now.photoID !== hint.photoID || now.rollID !== hint.rollID ||
            now.total !== hint.total || now.remaining !== hint.remaining) return
        if (action === 'dismiss') {
          firstRoll = undefined
          return publish(s)
        }
        if (action === 'photo') return run({ type: 'prepareExport' })
        if (hint.total === 1) return
        const show = () => {
          const ready = state.firstRollHint
          if (!ready || ready.remaining || ready.rollID !== hint.rollID || ready.photoID !== hint.photoID || ready.total !== hint.total) return
          // As in exportRoll(), select every ready photo in display order.
          const ids = state.filteredAssets
          patch({ selectedAssetID: ids[0], selectedAssetIDs: ids })
          beginExport(ids)
        }
        if (!hint.remaining) return show()
        return batch(undefined, roll!.assets.filter((x) => !developed(x)).map((x) => x.id), show)
      }
      case 'prepareExport': {
        if (c.reveal) {
          const file = s.rolls.flatMap((r) => r.assets).find((x) => x.id === c.reveal)?.lastExport
          return notice(t('mockPath', file?.url ?? ''))
        }
        if (c.skipped) {
          const skipped = [...(s.exportSkipped?.undeveloped ?? []), ...(s.exportSkipped?.offline ?? [])],
            all = [...(s.exportDraftIDs ?? []), ...skipped],
            closed = { exportDraftIDs: undefined, exportSkipped: undefined, exportPreflight: undefined }
          if (c.skipped === 'convert') {
            const undeveloped = s.exportSkipped?.undeveloped ?? []
            patch(closed)
            return batch(undefined, undeveloped, () => beginExport(s.filteredAssets.filter((x) => all.includes(x)), false))
          }
          Object.assign(s, closed)
          choose(skipped, skipped[0])
          return publish(s)
        }
        const photos = s.rolls.find((r) => r.id === c.rollID)?.assets
        const ids = c.changed
          ? (photos?.map((x) => x.id) ?? (s.selectedAssetIDs.length > 1 ? s.selectedAssetIDs : s.filteredAssets)).filter((x) => s.changedExports.includes(x))
          : photos?.map((item) => item.id) ?? s.selectedAssetIDs
        return beginExport(ids, true, c.previous)
      }
      case 'exportProof': {
        if (!c.recipe) {
          if (s.exportProof?.token !== c.token) return
          proofRecipe = undefined
          return patch({ exportProof: undefined, exportProofEstimate: undefined })
        }
        if (c.recipe.format !== 'jpeg' || !c.assetID || s.exportDraftIDs?.[0] !== c.assetID) return
        const sample = photo(s, c.assetID)
        if (!sample) return
        proofRecipe = c.recipe
        // The browser demo has a fixed scan and a simulated file size.
        // Only a native host can provide an export proof.
        const fullWidth = Math.min(900, c.recipe.maxLongEdge ?? 900), fullHeight = Math.round(fullWidth * 2 / 3)
        const width = Math.min(320, fullWidth), height = Math.min(192, fullHeight)
        const left = Math.round((fullWidth - width) * (c.x ?? 0.5)), top = Math.round((fullHeight - height) * (c.y ?? 0.5))
        const bytes = Math.round(fullWidth * fullHeight * (0.08 + c.recipe.jpegQuality ** 3) * (c.recipe.sharpening ? 1.08 : 1))
        const grayscale = !!grayOutput(sample, c.recipe)
        return patch({
          exportProof: { token: c.token, info: {
            assetID: c.assetID, bytes, grayscale, colorSpace: grayscale ? 'sRGB' : c.recipe.colorSpace,
            crop: { fullWidth, fullHeight, width, height, left, top },
          } },
          exportProofEstimate: proofEstimate(c.recipe, s.exportDestinationFolder, s.exportSameName, bytes),
        })
      }
      case 'checkExport': {
        const folder = c.chooseFolder ? 'D:/Studio' : c.folder
        if (c.chooseFolder) {
          if (q.has('pickerError')) throw Error(t('pickError'))
          if (!s.exportDraftIDs) return patch({ exportSettingsFolder: folder })
          folderBeforePick ??= s.exportDestinationFolder
        }
        const policy = c.sameName ?? s.exportSameName,
          files = exportTargets(s.exportDraftIDs ?? [], c.recipe, folder, policy),
          count = (outcome: string) => files.filter((f) => f.outcome === outcome).length,
          written = files.filter((f) => f.outcome !== 'skipped')
        return patch({
          ...(c.chooseFolder && { exportDestinationFolder: folder }),
          exportSameName: policy,
          exportProofEstimate: s.exportProof?.info && proofEstimate(c.recipe, folder, policy, s.exportProof.info.bytes),
          exportPreflight: {
            folderExample: s.exportPlans.usesRollFolders ? files[s.exportPlans.selected.length]?.url.slice(folder.length + 1) : undefined,
            files: written.length,
            skippedMasters: skippedMasters(s.exportDraftIDs ?? [], c.recipe) || undefined,
            grayFiles: written.some((f) => f.wantsGray) ? written.filter((f) => f.recipe.grayscale).length : undefined,
            renamed: count('renamed'),
            skipped: count('skipped'),
            replaced: count('replaced'),
            protected: 0,
            estimatedBytes: written.reduce((sum, { recipe }) =>
              sum + (recipe.format === 'jpeg' ? (recipe.grayscale ? 11.2e6 : 14e6) : (recipe.grayscale ? 39e6 : 117e6) * recipe.bitDepth / 16), 0),
            freeBytes: q.has('full') ? 8e6 : 412e9,
            print: c.recipe.printSize && printCheck(c.recipe.printSize, s.exportDraftIDs?.length ?? 0),
          },
        })
      }
      case 'cancelExport': {
        if (c.settings) return patch({ exportSettingsFolder: undefined })
        const exportDestinationFolder = folderBeforePick ?? s.exportDestinationFolder
        folderBeforePick = undefined
        return patch({ exportDestinationFolder, exportDraftIDs: undefined, exportSkipped: undefined, exportPreflight: undefined })
      }
      case 'contactSheet': {
        if (c.recipe) patch({ contactSheetRecipe: c.recipe })
        const session = s.contactSheet
        if (c.action === 'open') {
          const photos = c.rollID
            ? s.rolls.find((r) => r.id === c.rollID)!.assets.filter((x) => !x.trashedAt).map((x) => x.id)
            : s.selectedAssetIDs.length > 1
              ? s.filteredAssets.filter((x) => s.selectedAssetIDs.includes(x))
              : s.filteredAssets
          if (!photos.length || s.batch) return
          contactPhotos = photos
          const rolls = s.rolls.filter((r) => r.assets.some((x) => photos.includes(x.id)))
          patch({
            contactSheet: { count: photos.length, title: rolls.map((r) => (r.processing?.sleeve ? r.processing.sleeve + ' · ' : '') + r.name).join(' · '), revision: 0, files: [] },
          })
        } else if (c.action === 'close' || c.action === 'cancel') {
          clearInterval(printing)
          patch({ contactSheet: c.action === 'cancel' && session ? { ...session, printed: undefined } : undefined })
        } else if (c.action === 'reveal') notice(t('mockPath', session?.files[0] ?? ''))
        else if (session && session.printed === undefined) {
          patch({ contactSheet: { ...session, printed: 0, files: [], sent: undefined } })
          printing = window.setInterval(() => {
            const now = state.contactSheet
            if (!now) return clearInterval(printing)
            const printed = (now.printed ?? 0) + 1
            if (printed < now.count) return patch({ contactSheet: { ...now, printed } })
            clearInterval(printing)
            if (c.action === 'send') {
              // An A4 printer that cannot reach the outer 4.2 mm.
              const [columns, rows] = contactGrid[state.contactSheetRecipe.layout],
                [w, h] = contactPage[state.contactSheetRecipe.size],
                pages = Math.ceil(now.count / (columns * rows)),
                percent = Math.round(100 * Math.min(1, 201.6 / w, 288.6 / h)),
                sent = percent < 100 ? { key: 'studio.sheetPrintedSmaller', arguments: [String(pages), String(percent)] } : { key: 'studio.photosPrinted', arguments: [String(pages)] }
              patch({ contactSheet: { ...now, printed: undefined, sent: [sent] } })
              return notice(t(sent.key, ...sent.arguments))
            }
            const name = t('contact.file', now.title) + '.' + { pdf: 'pdf', jpeg: 'jpg', tiff: 'tif' }[state.contactSheetRecipe.format]
            patch({ contactSheet: { ...now, printed: undefined, files: ['D:/Exports/' + name] } })
            notice(t('studio.contactSheetDone', name))
          }, 40)
        }
        return
      }
      case 'photoPrint': {
        if (c.settings) patch({ photoPrintSettings: c.settings })
        const session = s.photoPrint
        const draft = session?.sequence
        const source = (key: string) => s.rolls.flatMap((r) => r.assets).find((y) => y.id === key)!
        if (c.token !== draft?.token) return
        if (c.action === 'open' || c.action === 'compose') {
          const picked = s.filteredAssets.filter((x) => s.selectedAssetIDs.includes(x)).map(source),
            present = picked.filter((x) => !s.missingOriginals.includes(x.id)),
            ready = present.filter(developed),
            raw = present.filter((x) => !developed(x)).map((x) => x.filename),
            offline = picked.filter((x) => !present.includes(x)).map((x) => x.filename)
          if (!picked.length || s.batch) return
          if (!ready.length)
            return notice(offline.length ? t('studio.shareOffline', offline.join(', ')) : t('studio.shareUndeveloped', raw.join(', ')))
          printPhotos = ready.map((x) => x.id)
          const reason = picked.length < sequenceBounds.min || picked.length > sequenceBounds.max
            ? 'sequence.count' : ready.length !== picked.length ? 'sequence.unavailable' : undefined
          previousSequence = undefined
          if (reason && c.action === 'compose') return notice(t(reason))
          const sequence = c.action === 'compose' ? sequenceState(ready, {
            token: id(), revision: 0, settings: sequenceDefaults, order: printPhotos, prepared: ready.length, preparing: false,
            canUndo: false, exportBlock: s.protection ? [{ key: 'studio.locked', arguments: [] }] : undefined,
          }) : undefined
          patch({ photoPrint: { count: ready.length, offline, undeveloped: raw, paper: 'A4', width: 210, height: 297,
            sequence, sequenceBlock: reason ? [{ key: reason, arguments: [] }] : undefined } })
        } else if (draft && session && ['earlier', 'later', 'undoSequence', 'changeSequence'].includes(c.action)) {
          if (session.printed !== undefined) return
          const next = { ...draft, revision: draft.revision + 1, canUndo: true, order: [...draft.order] }
          if (c.action === 'undoSequence') {
            if (!previousSequence) return
            patch({ photoPrint: { ...session, sequence: { ...previousSequence, revision: next.revision, canUndo: false } } })
            previousSequence = undefined
            return
          }
          if (c.sequence) next.settings = c.sequence
          if (c.frame) {
            const from = next.order.indexOf(c.frame), to = from + (c.action === 'earlier' ? -1 : 1)
            if (from < 0 || to < 0 || to >= next.order.length) return
            next.order.splice(to, 0, ...next.order.splice(from, 1))
          }
          if (!c.group || c.group !== sequenceGroup) previousSequence = draft
          sequenceGroup = c.group
          patch({ photoPrint: { ...session, sequence: sequenceState(next.order.map(source), next) } })
        } else if (draft && c.action === 'exportSequence') {
          if (draft.problem || draft.exportBlock || session?.printed !== undefined) return
          const { format, colorSpace, longEdge } = draft.settings, extension = format === 'jpeg' ? '.jpg' : '.tif'
          let n = 1, file = 'JNL-Sequence' + extension
          const path = () => s.exportDestinationFolder + '/' + file
          while (disk.has(path()) || s.exportJobs.some((job) => job.destinationURL === path())) file = 'JNL-Sequence-' + ++n + extension
          const job: ExportJob = {
            id: id(), createdAt: now(), status: 'queued', cancellationRequested: false, destinationURL: path(),
            asset: { id: id(), url: '', filename: file, importedAt: now(), isFavorite: false, rating: 0, colorLabel: 0,
              isConverted: false, isEdited: false, adjustments: defaults },
            recipe: { format, colorSpace, maxLongEdge: longEdge, bitDepth: format === 'jpeg' ? 8 : 16,
              jpegQuality: 0.95, filenameSuffix: '', embedsMetadata: false },
          }
          patch({ photoPrint: undefined, exportJobs: [...s.exportJobs, job] })
          pump()
        } else if (c.action === 'close' || c.action === 'cancel') {
          clearInterval(printing)
          patch({ photoPrint: c.action === 'cancel' && session ? { ...session, printed: undefined } : undefined })
          if (session?.printed !== undefined) notice(t('studio.printCancelled'))
        } else if (session && session.printed === undefined) {
          patch({ photoPrint: { ...session, printed: 0 } })
          printing = window.setInterval(() => {
            const now = state.photoPrint
            if (!now) return clearInterval(printing)
            const printed = (now.printed ?? 0) + 1
            if (printed <= now.count) return patch({ photoPrint: { ...now, printed } })
            clearInterval(printing)
            patch({ photoPrint: undefined })
            notice(t('studio.photosPrinted', now.sequence ? 1 : now.count))
          }, 500)
        }
        return
      }

      case 'fade': {
        action = title(c.action === 'apply' ? editTitles.fadeGroup : 'command.restoreFade')
        const session = s.fade as Fade | undefined,
          channels = a?.adjustments.toneCurve,
          roll = s.rolls.find((r) => r.assets.some((x) => x.id === focus)),
          group = (selected.size > 1 ? s.rolls.flatMap((r) => r.assets).filter((x) => selected.has(x.id)) : roll?.assets ?? [])
            .filter((x) => !x.trashedAt && developed(x) && !monochrome(x))
        /** Everything the tool does to the photo is one step. */
        const show = (next: Fade) => {
          const curve = restored(next)
          if (JSON.stringify(curve) === JSON.stringify(a!.adjustments.toneCurve)) return patch({ fade: next })
          record = session?.step === undefined || session.step !== undo.length
          s.fade = { ...next, step: undo.length + (record ? 1 : 0) } as Fade
          edit(() => ({ toneCurve: curve }), new Set([focus!]))
          bends = true
        }
        let bends = false
        if (c.action === 'open') {
          if (!a || !developed(a)) return
          if (!checked && channels && [channels.red, channels.green, channels.blue].some((points) => !isLine(points))) {
            promptReply = (accepted) => {
              if (accepted) run(c, true)
            }
            receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
              id: id(),
              title: [{ key: 'studio.greyReplace', arguments: [] }],
              message: [{ key: 'studio.fadeReplaceText', arguments: [] }],
              accept: [{ key: 'studio.greyReplaceAccept', arguments: [] }],
              cancel: [{ key: 'studio.cancel', arguments: [] }],
              warning: false,
            } })
            return
          }
          setTimeout(() => state.fade?.phase === 'measuring' && run({ type: 'fade', action: 'strength', value: 1 }), 150)
          return patch({ fade: openFade(a, group.length > 1 ? group.length : 0, selected.size > 1) })
        }
        if (!session || !a) return
        if (c.action === 'keep') {
          notice(t(session.step !== undefined && session.phase === 'ready' ? 'studio.fadeKept' : 'studio.fadeNothing'))
          return patch({ fade: undefined })
        }
        if (c.action === 'discard') {
          if (session.step === undo.length) run({ type: 'undo' })
          notice(t('studio.fadeDiscarded'))
          return patch({ fade: undefined })
        }
        if (c.action === 'group') {
          if (session.isBusy) return
          const next = () => {
            const now = state.fade as Fade | undefined
            if (!now?.isBusy) return
            const after = measureNext(now)
            patch({ fade: after })
            if (after.isBusy) setTimeout(next, 60)
            else run({ type: 'fade', action: 'strength', value: after.strength })
          }
          setTimeout(next, 60)
          return patch({ fade: { ...session, isBusy: true, summary: t('fade.group.measuring', 1, group.length) } as Fade })
        }
        if (c.action === 'apply') {
          if (session.step === undo.length) {
            run({ type: 'undo' })
            patch({ fade: { ...session, step: undefined } as Fade })
            return run({ type: 'fade', action: 'apply' })
          }
          const bent = (x: FilmAsset) => !!x.adjustments.toneCurve && [x.adjustments.toneCurve.red, x.adjustments.toneCurve.green, x.adjustments.toneCurve.blue].some((p) => !isLine(p))
          const targets = group.filter((x) => x.id === focus || !bent(x)), { red, green, blue } = restored(session)!
          s.fade = undefined
          edit((v) => ({ toneCurve: { master: v.toneCurve?.master ?? line, red, green, blue } }), new Set(targets.map((x) => x.id)))
          notice(targets.length === group.length ? t('studio.fadeApplied', targets.length) : t('studio.fadeAppliedSome', targets.length, group.length - targets.length))
          break
        }
        show(session.phase === 'measuring' ? measureOne(session, roll!.assets.findIndex((x) => x.id === focus)) : { ...session, strength: c.value ?? 1 })
        if (!bends) return
        break
      }
      case 'greyPair': {
        const session = s.greyPair as GreyPair | undefined,
          channels = a?.adjustments.toneCurve,
          others = new Set(s.rolls.flatMap((r) => r.assets).filter((x) => x.id !== focus && selected.has(x.id) && developed(x)).map((x) => x.id))
        if (c.action === 'open') {
          if (!a || !developed(a)) return
          if (!checked && channels && [channels.red, channels.green, channels.blue].some((points) => !isLine(points))) {
            promptReply = (accepted) => {
              if (accepted) run(c, true)
            }
            receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
              id: id(),
              title: [{ key: 'studio.greyReplace', arguments: [] }],
              message: [{ key: 'studio.greyReplaceText', arguments: [] }],
              accept: [{ key: 'studio.greyReplaceAccept', arguments: [] }],
              cancel: [{ key: 'studio.cancel', arguments: [] }],
              warning: false,
            } })
            return
          }
          return patch({ greyPair: openGreyPair(a) })
        }
        if (!session) return
        if (c.action === 'keep') {
          notice(t(session.isRefused || session.points.length < 2 ? 'studio.greyNothing' : 'studio.greyKept'))
          return patch({ greyPair: undefined })
        }
        if (c.action === 'discard') {
          if (session.step === undo.length) run({ type: 'undo' })
          notice(t('studio.greyDiscarded'))
          return patch({ greyPair: undefined })
        }
        if (c.action === 'apply') {
          const { red, green, blue } = channels!
          s.greyPair = undefined
          edit((v) => ({ toneCurve: { master: v.toneCurve?.master ?? line, red, green, blue } }), others)
          notice(t('studio.greyApplied', others.size))
          break
        }
        const { next, curve } = changeGreyPair(session, c, others.size)
        if (!curve && session.step === undefined) return patch({ greyPair: next })
        // All moves of the points are one step.
        record = session.step !== undo.length
        s.greyPair = { ...next, step: undo.length + (record ? 1 : 0) } as GreyPair
        edit(() => ({ toneCurve: curve ?? session.original }), new Set([focus!]))
        break
      }
      case 'match': {
        action = title(editTitles.match)
        clearInterval(printing)
        const photos = s.rolls.flatMap((r) => r.assets),
          outliers = s.consistency?.report.frames.filter((f) => f.issues.length).map((f) => f.id)
        if (c.action === 'apply' && s.match) {
          const values = new Map(changes(s.match))
          s.match = undefined
          change((item) => ({ isEdited: true, adjustments: { ...item.adjustments, ...values.get(item.id) } }), new Set(values.keys()))
          notice(t('studio.matched', values.size))
          break
        }
        if (c.action === 'open' || c.action === 'outliers') {
          const targets = photos.filter((x) => x.id !== focus && (c.action === 'open' ? s.selectedAssetIDs : outliers)?.includes(x.id))
          if (!a || !developed(a) || !targets.some(developed)) return
          patch({ match: openMatch(a, targets.filter(developed)) })
        } else patch({ match: s.match && changeMatch(s.match, c) })
        if (state.match?.frames.some((f) => f.status === 'waiting'))
          printing = window.setInterval(() => {
            const next = state.match && compareNext(state.match)
            if (next) patch({ match: next })
            else clearInterval(printing)
          }, 60)
        return
      }
      case 'autoLevel': {
        if (c.action === 'fit') {
          const now = a?.adjustments.straightenDegrees ?? 0,
            level = (aspect: number, degrees: number) => ({ aspect, degrees, vertical: 0, horizontal: 0 })
          change((item) => {
            const { pixelWidth, pixelHeight } = s.metadata[item.id],
              aspect = pixelWidth / pixelHeight,
              upright = level(aspect, -tilt)
            const turn = item.adjustments.isHorizontallyFlipped ? tilt : -tilt
            return {
              isEdited: true,
              adjustments: { ...item.adjustments, straightenDegrees: turn || undefined, geometryOrder: 'scanFirst' },
              filmAnalysis: {
                ...(item.filmAnalysis ?? analysis()), manualAperture: place(frame, level(aspect, 0), upright), manualApertureLevel: upright,
              },
            }
          }, one(s, selected))
          const turned = (s.rolls.flatMap((r) => r.assets).find((x) => x.id === focus)?.adjustments.straightenDegrees ?? 0) - now
          notice(selected.size > 1 ? t('studio.fittedAll', selected.size)
            : Math.abs(turned) < 0.05 ? t('studio.fitted') : t('studio.fittedTurned', degrees(turned)))
          refresh = true
          break
        }
        if (c.action === 'photo' && s.selectedAssetIDs.length < 2) {
          const now = a?.adjustments.straightenDegrees ?? 0
          if (Math.abs(now - 1.4) < 0.1) notice(t('studio.levelAlready'))
          else {
            edit(() => ({ straightenDegrees: 1.4 }), current)
            notice(t('studio.levelByPicture', degrees(1.4 - now)))
          }
          break
        }
        clearInterval(printing)
        if (c.action === 'apply' && s.autoLevel) {
          const turns = new Map(s.autoLevel.frames.flatMap((f) => (f.isIncluded ? [[f.id, f.current + f.turn!]] : [])))
          s.autoLevel = undefined
          for (const [id, straightenDegrees] of turns) edit(() => ({ straightenDegrees }), new Set([id]))
          notice(t('studio.levelled', turns.size))
          break
        }
        if (c.action === 'photo' || c.action === 'open') {
          const roll = s.rolls.find((r) => (c.rollID ? r.id === c.rollID : r.assets.some((x) => x.id === s.selectedAssetID)))
          const photos = c.action === 'photo'
            ? s.rolls.flatMap((r) => r.assets).filter((x) => s.selectedAssetIDs.includes(x.id))
            : roll?.assets.filter((x) => !x.trashedAt) ?? []
          if (!photos.length) return
          patch({ autoLevel: openLevel(photos, roll?.name ?? '') })
        } else patch({ autoLevel: s.autoLevel && changeLevel(s.autoLevel, c) })
        if (state.autoLevel?.frames.some((f) => f.status === 'waiting'))
          printing = window.setInterval(() => {
            const next = state.autoLevel && lookAtNext(state.autoLevel)
            if (next) patch({ autoLevel: next })
            else clearInterval(printing)
          }, 30)
        return
      }
      case 'whiteSource': {
        action = title(c.action === 'remove' ? editTitles.ownWhite : editTitles.whiteSource)
        const session = s.whiteSource as WhiteSource | undefined,
          roll = s.rolls.find((r) => (session && c.action !== 'open' ? r.id === session.rollID : c.rollID ? r.id === c.rollID : r.assets.some((x) => x.id === focus)))
        if (c.action === 'close') return patch({ whiteSource: undefined })
        if (!roll) return
        if (c.action === 'open') return patch({ whiteSource: openWhiteSource(s, roll) })
        if (!session) return
        if (c.action === 'choose') return patch({ whiteSource: chooseWhite(session, roll, c.id!) })
        const next = takeWhite(roll, c.action === 'remove' ? { ...session, selected: undefined } : session, (x) => held(s, x))
        s.rolls = s.rolls.map((r) => (r === roll ? next : r))
        s.whiteSource = undefined
        notice(next.borrowedWhite ? t('studio.whiteSourceTaken', session.changes, next.borrowedWhite.name) : t('studio.whiteSourceRemoved'))
        break
      }
      case 'fixedDust': {
        clearInterval(printing)
        const session = s.fixedDust
        if (c.action === 'apply' && session?.changes) {
          s.fixedDust = undefined
          const repairs = fixedDust.repairs(session)
          change((item) => ({
            isEdited: true,
            adjustments: { ...item.adjustments, healSpots: [...(item.adjustments.healSpots ?? []), ...repairs.get(item.id)!] },
          }), new Set(repairs.keys()))
          notice(t('studio.fixedDustRepaired', repairs.size, session.finds.filter((f) => f.isIncluded).length))
          break
        }
        if (c.action === 'close') return patch({ fixedDust: undefined })
        if (c.action !== 'open') return patch({ fixedDust: session && fixedDust.changeFixedDust(session, c) })
        const photos = fixedDustPhotos(s, s.rolls.find((r) => r.id === c.rollID), s.rolls.find((r) => r.assets.some((x) => x.id === s.selectedAssetID))),
          title = s.rolls.find((r) => r.assets.some((x) => x.id === photos[0]?.id))?.name ?? ''
        if (photos.length < 4) return
        patch({ fixedDust: fixedDust.openFixedDust(photos, title) })
        printing = window.setInterval(() => {
          const next = state.fixedDust && fixedDust.compareNext(state.fixedDust)
          if (next) patch({ fixedDust: next })
          else clearInterval(printing)
        }, 30)
        return
      }
      case 'retakes': {
        action = title('retake.trash')
        const session = s.retakes
        if (c.action === 'close') return patch({ retakes: undefined })
        if (c.action === 'open') {
          const r = c.rollID ? s.rolls.find((x) => x.id === c.rollID) : roll
          if (!r || r.removedAt) return
          const photos = r.assets.filter((x) => !x.trashedAt && !x.copyOf && !x.sourceAssetID && !x.isSlide)
          if (photos.length < 2) return
          const work = { rollID: r.id, name: r.name, groups: [], reviewed: 0, skipped: 0, canEdit: !s.protection,
            progress: { completed: 1, total: photos.length, filename: photos[0].filename, isCancelling: false } }
          patch({ retakes: work })
          setTimeout(() => {
            if (state.retakes !== work) return
            const shots = photos.slice(0, 2).map((x, i) => ({ id: x.id, focus: 36 - i * 8 }))
            patch({ retakes: { ...work, progress: undefined, groups: [{ id: shots[0].id, shots }] } })
          }, 250)
          return
        }
        const group = session?.groups.find((g) => g.id === c.groupID)
        if (!session || !group) return
        const ids = group.shots.map((x) => x.id)
        if (c.action === 'survey') {
          surveyedRetakes = session
          chosen = tour = ids
          return publish({ ...s, retakes: undefined, selectedSection: 'roll', selectedRollID: session.rollID, searchText: '',
            selectedAssetID: ids[0], selectedAssetIDs: [ids[0]], lightbox: {
              viewID: id(), survey: ids, isPlaying: false, showsOriginal: false, position: 1, count: ids.length, details: [],
            } }, true)
        }
        const next = { ...session, groups: session.groups.filter((g) => g !== group), reviewed: session.reviewed + 1 }
        if (c.action === 'dismiss') return patch({ retakes: next })
        if (!session.canEdit || !c.keepID || !ids.includes(c.keepID)) return
        const from = s.rolls.find((r) => r.id === session.rollID)?.assets.find((x) => x.id === c.sourceID && ids.includes(x.id))
        if (from && held(s, c.keepID)) return refuse(c.keepID)
        const others = ids.filter((x) => x !== c.keepID), trashed = others.filter((x) => !held(s, x))
        if (!trashed.length) return refuse(others[0])
        if (from) edit((d) => paste(d, from.adjustments), new Set([c.keepID]), from.isConverted)
        change(() => ({ trashedAt: now() }), new Set(trashed))
        const kept = leftLocked(s, others)
        notice(t('studio.trashed', trashed.length) + kept, kept ? 'locked' : undefined)
        s.retakes = next
        choose([c.keepID])
        refresh = true
        break
      }
      case 'copyCheck': {
        if (c.action === 'close') return patch({ copyCheck: undefined })
        if (c.action === 'open' || c.action === 'latest') {
          const target = c.action === 'latest' ? s.rolls.flatMap((r) => r.assets).find((p) => p.id === tethered.photo) : a
          if (!target) return
          return patch({ copyCheck: {
            assetID: target.id, filename: target.filename, total: 0, completed: 0, locations: [], unreadable: 0,
          } })
        }
        if (!s.copyCheck) return
        const { assetID, filename } = s.copyCheck
        const base = { assetID, filename, completed: 0, locations: [], unreadable: 0 }
        if (c.action === 'cancel') return patch({ copyCheck: { ...base, total: 0, result: 'copyCheck.cancelled' } })
        const blank = c.action === 'blank', total = blank ? 1 : 6
        const check = { ...base, total }
        patch({ copyCheck: check })
        window.setTimeout(() => {
          if (state.copyCheck !== check) return
          const reading = blank
            ? { locations: ['copyCheck.left'], differenceEV: '0.46', result: 'copyCheck.dimmer' }
            : { locations: ['copyCheck.topLeft'], compared: total, result: 'copyCheck.weaker' }
          patch({ copyCheck: { ...check, completed: total, ...reading } })
        }, 600)
        return
      }
      case 'lightCheck': {
        if (c.action === 'close') return patch({ lightCheck: undefined })
        if (c.action === 'open') return patch({ lightCheck: mockLighting(roll!.flatFieldProfile!.sourceFilename) })
        if (!s.lightCheck) return
        if (c.action === 'save') return patch({ lightCheck: { ...s.lightCheck, saved: 'JNL-Light.txt' } })
        const check = { ...s.lightCheck, comparing: true, saved: undefined }
        patch({ lightCheck: check })
        setTimeout(() => {
          if (state.lightCheck === check) patch({ lightCheck: { ...check, comparing: false, difference: 'Blank.tif · R +0.10 · G −0.03 · B +0.08 EV' } })
        }, 200)
        return
      }
      case 'scanRigs': {
        action = title('rig.apply')
        if (c.action === 'close') return patch({ scanRigs: undefined })
        if (c.action === 'open') targetRig = c.rollID ?? roll?.id
        const target = s.rolls.find((r) => r.id === targetRig && !r.removedAt && !r.isSlide && !r.assets.some((x) => x.isSlide || x.sourceAssetID))
        const full = rigs.length >= 12, canEdit = !s.protection
        const item = rigs.find((r) => r.id === c.id)
        if (c.action === 'save' && !full && a && roll && target && canEdit) {
          const p = s.developmentPresets.find((x) => x.id === c.presetID)
          const profile = roll.flatFieldProfile?.isEnabled ? roll.flatFieldProfile : undefined
          rigs.push({ name: c.name!, id: id(), turns: a.adjustments.rotationQuarterTurns ?? 0,
            flipped: !!a.adjustments.isHorizontallyFlipped, policy: roll.rawOrientationPolicy ?? 'camera',
            profile, flat: profile?.sourceFilename, created: profile?.createdAt, preset: p && presetText(p), look: p?.adjustments })
        }
        if (c.action === 'choose' && canEdit) defaultRig = item
        if (c.action === 'delete' && canEdit) {
          rigs = rigs.filter((x) => x !== item)
          if (defaultRig === item) defaultRig = undefined
        }
        if (c.action === 'apply' && item && target && canEdit) {
          const fixed = target.assets.filter((x) => x.isLocked && !x.trashedAt).map((x) => x.id)
          // The flat field reaches every photo of the roll.
          if (fixed.length && item.profile && item.profile !== target.flatFieldProfile) {
            skipped = fixed
            patch({ scanRigs: undefined })
            return notice(t('studio.rollLocked', fixed.length), 'locked')
          }
          s.rolls = s.rolls.map((r) => r === target ? useRig(r, item) : r)
          s.scanRigs = undefined
          const left = leftLocked(s, target.assets.map((x) => x.id), true)
          notice(target.name + t('rig.used', item.name) + left, left ? 'locked' : undefined)
          refresh = true
          break
        }
        return patch({ defaultRigName: defaultRig?.name, scanRigs: {
          items: [...rigs], defaultID: defaultRig?.id, target: target?.name, canEdit, full: rigs.length >= 12,
          canSave: canEdit && rigs.length < 12 && !!target && target === roll && !!a && !a.trashedAt,
          canApply: canEdit && !!target && !s.batch && !s.tether?.session,
        } })
      }
      case 'tether': {
        const open = s.rolls.find((r) => r.id === (c.rollID ?? s.selectedRollID))
        if (c.action === 'start') {
          tetherSequence.clear()
          tetherJobs.clear()
          tetherSuccess.clear()
          tetherFailures.clear()
          tethered = { roll: s.tether?.draft?.usesRoll ? open?.id : undefined }
          const setup = tethered.roll ? undefined : defaultRig
          // One of the files that were already there is broken.
          const failures = s.tether?.draft?.includesExisting ? [{ filename: 'DSCF0099.RAF', reason: 'unreadable' as const }] : []
          clearInterval(shooting)
          let shots = 0
          shooting = window.setInterval(() => {
            const session = state.tether?.session
            if (!session || ++shots > 3) return clearInterval(shooting)
            const base = makeRoll(session.roll, 0, 1, [session.folder + '\\DSCF012' + shots + '.RAF']),
              shot = setup ? useRig(base, setup, state.tether!.settings.converts) : base,
              into = state.rolls.find((r) => r.id === tethered.roll),
              fresh = treatedAs(shot.assets[0], into ? filmKind(into) : 'negative'),
              photo = fresh.isSlide ? fresh : { ...fresh, isConverted: state.tether!.settings.converts },
              follows = state.tether!.settings.followsNewest
            const known = state.rolls.some((r) => r.id === tethered.roll)
            const next = {
              ...state,
              rolls: known
                ? state.rolls.map((r) => (r.id === tethered.roll ? { ...r, assets: [...r.assets, photo] } : r))
                : [...state.rolls, { ...shot, assets: [photo] }],
              metadata: { ...state.metadata, ...metadata([photo]) },
              density: { ...state.density, ...density([photo]) },
              ...(shots === 3 && { scanWarnings: { ...state.scanWarnings, [photo.id]: ['clipped' as const] } }),
              tether: { ...state.tether!, session: { ...session, failures, received: shots, warnings: shots === 3 ? ['clipped' as const] : undefined, unseen: follows ? 0 : session.unseen + 1 } },
            }
            tethered = { roll: known ? tethered.roll : shot.id, photo: photo.id }
            if (follows) Object.assign(next, { selectedRollID: tethered.roll, selectedSection: 'roll', selectedAssetID: photo.id, selectedAssetIDs: [photo.id] })
            publish(browse(next), true)
            if (state.tether?.autoExports) {
              tetherSequence.set(photo.id, shots)
              queueTether([photo.id])
            }
            notice(t('studio.tetherReceived', photo.filename))
          }, 600)
        }
        if (c.action === 'stop') notice(t('studio.tetherDone', s.tether?.session?.received ?? 0))
        if (c.action === 'newest' && tethered.photo) {
          s.selectedRollID = tethered.roll
          s.selectedSection = 'roll'
          Object.assign(s, browse(s))
          choose([tethered.photo])
        }
        if (c.action === 'reexport') return queueTether(staleTether())
        if (c.action === 'destination') s.exportDestinationFolder = 'D:/Exports'
        if (c.sameName) s.exportSameName = c.sameName
        if (s.tether) rememberedTether = c.settings ?? s.tether.settings
        return publish({ ...s, tether: changeTether(s, c, open?.name, rememberedTether) })
      }
      case 'webAlbum': {
        if (c.recipe) patch({ webAlbumRecipe: c.recipe })
        const session = s.webAlbum
        if (c.action === 'open') {
          const roll = s.rolls.find((r) => r.id === c.rollID)
          const ids = roll ? roll.assets.filter((x) => !x.trashedAt).map((x) => x.id)
            : s.selectedAssetIDs.length > 1 ? s.filteredAssets.filter((x) => s.selectedAssetIDs.includes(x)) : s.filteredAssets
          const photos = ids.filter((id) => s.rolls.some((r) => r.assets.some((x) => x.id === id && developed(x))))
          const rolls = s.rolls.filter((r) => r.assets.some((x) => photos.includes(x.id)))
          if (photos.length)
            patch({
              webAlbum: {
                photos: photos.slice(0, 24), count: photos.length, leftOut: ids.length - photos.length,
                title: rolls.map((r) => r.name).join(' · '), note: '',
                details: rolls.length === 1 ? [rolls[0].filmStock, rolls[0].filmCamera].filter(Boolean).join('   ·   ') : '',
              },
            })
        } else if (c.action === 'close' || c.action === 'cancel') {
          clearInterval(printing)
          patch({ webAlbum: c.action === 'cancel' && session ? { ...session, written: undefined } : undefined })
        } else if (c.action === 'reveal') notice(t('mockPath', session?.file ?? ''))
        else if (session && session.written === undefined) {
          patch({ webAlbum: { ...session, title: c.title ?? session.title, note: c.note ?? '', written: 0, file: undefined } })
          printing = window.setInterval(() => {
            const now = state.webAlbum
            if (!now) return clearInterval(printing)
            const written = (now.written ?? 0) + 1
            if (written < now.count) return patch({ webAlbum: { ...now, written } })
            clearInterval(printing)
            const name = state.webAlbumRecipe.packaging === 'file' ? now.title + '.html' : now.title + '/index.html'
            patch({ webAlbum: { ...now, written: undefined, file: 'D:/Exports/' + name } })
            notice(t('studio.webAlbumDone', name.replace('/index.html', '')))
          }, 40)
        }
        return
      }
      case 'frameLog': {
        action = title('record.edit')
        const log = s.frameLog
        const roll = s.rolls.find((r) => c.rollID ? r.id === c.rollID : log ? r.id === log.rollID : r.assets.some((x) => x.id === s.selectedAssetID))
        if (c.action === 'close') {
          track = undefined
          return patch({ frameLog: undefined })
        }
        if (!roll) return
        if (c.action === 'open')
          return patch({ frameLog: { rollID: roll.id, rows: rows(roll), numbering: { start: 1, isDescending: false }, isWarning: false, isReading: false } })
        const answer = (message: string, isWarning = false) => {
          if (state.frameLog) patch({ frameLog: { ...state.frameLog, notice: [{ key: 'studio.literal', arguments: [message] }], isWarning } })
          else notice(message)
        }
        if (c.action === 'export') return answer(t('record.exported', roll.name + '.csv'))
        if (c.action === 'import' && c.text === '') return answer(t('record.drop'), true)
        if (c.action === 'cancelImport' && log) {
          track = undefined
          return patch({ frameLog: { ...log, preview: undefined } })
        }
        if (log && c.action === 'import' && (c.text ? /\.gpx$/i.test(c.text) : q.has('gpx'))) {
          track = new MockTrack(roll, selected)
          return patch({ frameLog: { ...log, preview: track.review(roll, selected, c), notice: undefined } })
        }
        if (c.action === 'reviewImport') {
          if (track && log?.preview) patch({ frameLog: { ...log, preview: track.review(roll, selected, c) } })
          return
        }
        const frames = exposures(roll)
        const changes = new Map<string, Partial<FrameRecord>>()
        const numbered = (list: FilmAsset[], start: number, down: boolean) => list.forEach((a, i) => {
          const n = down ? start - i : start + i
          changes.set(a.id, { number: n >= 0 ? String(n) : n === -1 ? '00' : undefined })
        })
        if (c.action === 'applyImport') {
          if (!track || !log?.preview || log.preview.id !== c.id || !log.preview.changed) return
          if (!track.current(roll, selected)) {
            track = undefined
            patch({ frameLog: { ...log, preview: undefined } })
            return answer(t('record.stale'), true)
          }
          for (const match of log.preview.matches) {
            const frame = frames.find((a) => a.id === match.id)
            if (frame && match.selected) changes.set(frame.copyOf ?? frame.id, { place: undefined, trackPlace: match.changes[0].after })
          }
          track = undefined
          s.frameLog = { ...log, preview: undefined }
        } else if (c.action === 'set') {
          const values = parse(c.field!, c.text!)
          if (!values) return answer(t('record.unreadable', c.text!, t('record.' + c.field)), true)
          const ids = c.id ? [c.id] : c.field === 'number' ? [s.selectedAssetID!] : s.selectedAssetIDs
          for (const id of ids) {
            const a = s.rolls.flatMap((r) => r.assets).find((x) => x.id === id)!
            if (c.field === 'place' && a.record?.trackPlace && a.record.trackPlace === values.place) continue
            changes.set(a.copyOf ?? a.id, values)
          }
        } else if (c.action === 'fillDates') {
          const day = c.text?.trim() ?? ''
          if (!/^\d{4}-\d\d-\d\d$/.test(day) || !Number.isFinite(Date.parse(day)) ||
            new Date(day).toISOString().slice(0, 10) !== day) return answer(t('record.dayOnly'), true)
          for (const a of frames) if (!a.record?.exposedAt) changes.set(a.copyOf ?? a.id, { exposedAt: day })
          if (!changes.size) return answer(t('record.datesComplete'))
        } else if (c.action === 'fill') {
          const index = frames.findIndex((a) => a.id === c.id),
            { record } = frames[index]
          if (c.field === 'number') {
            if (!record?.number) return
            numbered(frames.slice(index), parseInt(record.number), log!.numbering.isDescending)
            changes.delete(c.id!)
          } else {
            const key = c.field === 'date' ? 'exposedAt' : c.field!
            for (const a of frames.slice(index + 1)) changes.set(a.id,
              key === 'place' ? { place: record?.place, trackPlace: record?.trackPlace } : { [key]: record?.[key] })
          }
        } else if (c.action === 'number') {
          numbered(frames, c.numbering!.start, c.numbering!.isDescending)
          s.frameLog = { ...log!, numbering: c.numbering! }
        } else if (c.action === 'import') {
          frames.slice(0, 3).forEach((a, i) => {
            if (a.isLocked || (selected.size > 1 && !selected.has(a.id))) return
            const sample = {
              number: String(i + 1), exposedAt: '2026-10-03 14:2' + i, aperture: [2.8, 4, 8][i],
              shutter: ['1/125', '1/250', '1/60'][i], place: 'Test・試験',
            }
            const values = Object.fromEntries(Object.entries(sample).filter(([key]) =>
              !a.record?.[key as keyof FrameRecord] && !(key === 'place' && a.record?.trackPlace)))
            if (Object.keys(values).length) changes.set(a.copyOf ?? a.id, values)
          })
        }
        s.rolls = s.rolls.map((r) => ({ ...r, assets: r.assets.map((a) => {
          const change = changes.get(a.copyOf ?? a.id)
          if (!change || (a.trashedAt && (c.action === 'import' || c.action === 'applyImport'))) return a
          const record = Object.fromEntries(Object.entries({ ...a.record, ...change }).filter(([, v]) => v !== undefined))
          return { ...a, record: Object.keys(record).length ? (record as FrameRecord) : undefined }
        }) }))
        const message = c.action === 'import' || c.action === 'applyImport' ? t('record.imported', changes.size)
          : changes.size === 1 ? t('record.saved') : t('record.savedMany', changes.size)
        if (s.frameLog) s.frameLog = { ...s.frameLog, notice: [{ key: 'studio.literal', arguments: [message] }], isWarning: false }
        else notice(message)
        refresh = true
        break
      }
      case 'words': {
        if (c.action === 'rename' || c.action === 'delete') action = title(c.action === 'rename' ? 'words.rename' : editTitles.deleteKeyword, c.action === 'rename' ? c.new : c.old)
        else if (c.action === 'readSidecar') action = title(editTitles.readSidecar)
        const clean = (value: string) => value.split('/').map((x) => x.trim()).filter(Boolean).join('/') || undefined
        if (c.action === 'rename' && c.old && c.new) {
          const old = clean(c.old), next = clean(c.new)
          s.rolls = s.rolls.map((r) => ({ ...r, assets: r.assets.map((a) => ({
            ...a, keywords: a.keywords?.map((x) => x.toLowerCase() === old?.toLowerCase() ? next! : x),
          })) }))
        } else if (c.action === 'delete' && c.old) {
          const old = clean(c.old)
          s.rolls = s.rolls.map((r) => ({ ...r, assets: r.assets.map((a) => ({
            ...a, keywords: a.keywords?.filter((x) => x.toLowerCase() !== old?.toLowerCase()),
          })) }))
        } else if (c.action === 'set') {
          const ids = c.id ? [c.id] : s.selectedAssetIDs.length ? s.selectedAssetIDs : [s.selectedAssetID!]
          const words = (c.keywords ?? []).map(clean).filter((x): x is string => !!x)
          const adds = (c.addKeywords ?? []).map(clean).filter((x): x is string => !!x)
          const removes = new Set((c.removeKeywords ?? []).map(clean).filter((x): x is string => !!x).map((x) => x.toLowerCase()))
          s.rolls = s.rolls.map((r) => ({ ...r, assets: r.assets.map((a) => ids.includes(a.id) ? {
            ...a,
            ...(c.title !== undefined ? { title: c.title.trim() || undefined } : {}),
            ...(c.caption !== undefined ? { caption: c.caption.trim() || undefined } : {}),
            ...(c.keywords !== undefined ? { keywords: words.length ? [...new Set(words)] : undefined } : {}),
            ...(c.addKeywords || c.removeKeywords ? { keywords: [...new Set((a.keywords ?? []).filter((x) => !removes.has(x.toLowerCase())).concat(adds))] } : {}),
          } : a) }))
        }
        refresh = true
        break
      }
      case 'shortcut': {
        const overrides = { ...s.shortcutOverrides }
        const spec = shortcutSpecs.find((v) => v.slot === c.slot)
        const binding = c.binding
        const reject = (key: string, ...args: string[]) => patch({ shortcutIssue: [{ key, arguments: args }] })
        if (c.resetAll) return patch({ shortcutOverrides: {}, shortcutIssue: undefined })
        if (!spec || !c.slot) return
        if (!binding || (binding.key === spec.key && binding.modifiers === spec.modifiers)) delete overrides[c.slot]
        else {
          const { key, modifiers } = binding
          const windows = (n: number) => (n & 3) | (n & 12 ? 4 : 0)
          // A held letter may share its key with a tap, but not with another hold.
          const shares = (v: typeof spec) => (v.scope === 'speedEdit') !== (spec.scope === 'speedEdit') && ![v.id, spec.id].includes('castView')
          const conflict = shortcutSpecs.find((v) => v !== spec && !shares(v) && [v, overrides[v.slot]].some((b) =>
            b?.key === key && windows(b.modifiers) === modifiers))
          if (key === 'y' && modifiers === 1) return reject('shortcut.taken', t('command.redo'))
          if (conflict) return reject('shortcut.taken', t(conflict.scope === 'speedEdit' ? 'inspector.' + conflict.id.slice(10) : 'command.' + conflict.id.split('.')[0]))
          if (!/^[a-z0-9]$/.test(key) || (spec.scope === 'speedEdit' && /[0-9]/.test(key)) || (spec.scope === 'menu' ? ![1, 3, 5, 7].includes(modifiers) : modifiers !== 0)
            || (modifiers === 1 && 'qwhmxcvzy'.includes(key)) || (modifiers === 3 && 'qz'.includes(key))
            || (modifiers === 5 && 'dhmfq'.includes(key)) || ((modifiers & 2) && /[0-9]/.test(key))) return reject('shortcut.reserved')
          overrides[c.slot] = binding
        }
        return patch({ shortcutOverrides: overrides, shortcutIssue: undefined })
      }
      case 'renameFiles': {
        action = title('photo.rename')
        if (c.action === 'close') return patch({ renameDraft: undefined })
        const template = c.template ?? '{roll}-{seq}'
        const rows = []
        const seen = new Set<string>(), targets = new Set<string>()
        const originals = new Set(s.rolls.flatMap((r) => r.assets.map((a) => a.url.toLowerCase())))
        let offline = 0, conflict = false
        for (const id of s.filteredAssets) {
          if (!selected.has(id)) continue
          const r = s.rolls.find((r) => r.assets.some((a) => a.id === id))!
          const item = r.assets.find((a) => a.id === id)!
          if (seen.has(item.url)) continue
          seen.add(item.url)
          if (s.missingOriginals.includes(id)) { offline++; continue }
          const before = item.url.split(/[\\/]/).pop()!
          const after: string = filename({ ...item, filename: before }, r, rows.length + 1,
            { ...s.exportRecipe, filenameTemplate: template, filenameSuffix: '' }).replace(/\.[^.]+$/, before.slice(before.lastIndexOf('.')))
          rows.push({ id, before, after })
          const path = (item.url.slice(0, -before.length) + after).toLowerCase()
          if (targets.has(path) || (before !== after && originals.has(path))) conflict = true
          targets.add(path)
        }
        const canApply = !!template.trim() && !conflict && rows.some((r) => r.before !== r.after)
        if (c.action !== 'apply') return patch({ renameDraft: { template, offline, rows, conflict, canApply } })
        if (!canApply || template !== s.renameDraft?.template) return
        const files = new Map(rows.map((row) => [s.rolls.flatMap((r) => r.assets).find((a) => a.id === row.id)!.url, row]))
        s.rolls = s.rolls.map((r) => ({ ...r, assets: r.assets.map((a) => {
          const row = files.get(a.url)
          if (!row) return a
          return { ...a, url: a.url.slice(0, -row.before.length) + row.after,
            filename: row.after.replace(/\.[^.]+$/, '') + a.filename.slice(row.before.lastIndexOf('.')) }
        }) }))
        s.renameDraft = undefined
        refresh = true
        break
      }
      case 'filmStock': {
        if (c.action === 'close') return patch({ stockDraft: undefined })
        if (c.action === 'open') {
          const r = s.rolls.find((r) => r.id === c.rollID)!
          const family = s.filmStocks.find((x) => x.name === r.filmStock)?.family ?? 'colorNegative'
          return patch({ stockDraft: { rollID: r.id, rollName: r.name, name: r.filmStock, family } })
        }
        const typed = c.name!.trim().replace(/\s+/g, ' ')
        const filmStock = stocks.find((x) => x.toLowerCase() === typed.toLowerCase()) ?? typed
        const { rollID } = s.stockDraft!
        if (c.family && !stocks.includes(filmStock)) kinds[filmStock.toLowerCase()] = c.family
        s.stockDraft = undefined
        if (s.rolls.find((r) => r.id === rollID)!.filmStock === filmStock) return publish(s)
        s.rolls = s.rolls.map((r) => (r.id === rollID ? { ...r, filmStock } : r))
        const marked = s.rolls.find((r) => r.id === rollID)!
        const black = s.filmStocks.find((x) => x.name.toLowerCase() === filmStock.toLowerCase())?.family ?? kinds[filmStock.toLowerCase()]
        if (black === 'blackAndWhiteNegative' && filmKind(marked) === 'negative') {
          stockRoll = rollID
          notice(t('studio.stockBlackAndWhite', marked.name, filmStock), 'blackAndWhite')
        } else notice(filmStock ? t('studio.stock', marked.name, filmStock) : t('studio.unspecified'))
        refresh = true
        break
      }
      case 'rollHistory': {
        if (c.action === 'close') return patch({ rollHistory: undefined })
        const draft = s.rollHistory
        if (c.action === 'open') {
          const r = s.rolls.find((r) => r.id === c.rollID && !r.removedAt)
          if (!r) return
          return patch({ rollHistory: { rollID: r.id, name: r.name, fromSettings: false, busy: false,
            canRestore: false, unreadable: false, dates: [818400000, 818313600, 818227200], locked: 0, missingLooks: [] } })
        }
        if (!draft) return
        const photo = s.rolls.find((r) => r.id === draft.rollID)?.assets[0]
        if (c.action === 'inspect') {
          const unreadable = c.date === draft.dates[2]
          return patch({ rollHistory: { ...draft, selected: c.date, changed: unreadable ? undefined : photo?.isLocked ? 0 : 1, locked: !unreadable && photo?.isLocked ? 1 : 0,
            canRestore: !unreadable, unreadable, missingLooks: c.date === draft.dates[1] ? ['Amber'] : [] } })
        }
        if (!draft.canRestore) return
        action = title('history.restoreBackup', draft.name)
        if (photo && !photo.isLocked) change((x) => ({ rating: x.rating === 5 ? 1 : 5 }), new Set([photo.id]))
        notice(t('studio.historyRestored', draft.changed ?? 0) + (photo ? leftLocked(s, [photo.id]) : ''), draft.locked ? 'locked' : undefined)
        s.rollHistory = undefined
        break
      }
      case 'newPhotos': {
        const draft = s.newPhotosDraft
        if (c.action === 'close') return patch({ newPhotosDraft: undefined })
        if (c.action === 'open') {
          // Three files wait beside the first roll, the last folder is offline.
          const r = s.rolls.find((r) => r.id === c.rollID)!
          if (r === s.rolls.at(-1)) return notice(t('studio.newPhotosOffline', r.name))
          const known = new Set(s.rolls.flatMap((r) => r.assets.map((a) => a.url)))
          const last = r.assets.at(-1)!, folder = last.url.slice(0, -last.filename.length)
          const files = (r === s.rolls[0] ? ['KAM_101.tif', 'KAM_102.tif', 'KAM_103.tif'] : [])
            .map((name, i) => ({ id: folder + name, name, modified: last.capturedAt! + i * 60 }))
            .filter((file) => !known.has(file.id))
          if (!files.length) return notice(t('studio.noNewPhotos', r.name))
          return patch({ newPhotosDraft: { rollID: r.id, rollName: r.name, isSearching: false, files, leftOut: [] } })
        }
        if (!draft) return
        if (c.action === 'toggle') {
          const leftOut = draft.leftOut.includes(c.file!) ? draft.leftOut.filter((x) => x !== c.file) : [...draft.leftOut, c.file!]
          return patch({ newPhotosDraft: { ...draft, leftOut } })
        }
        patch({ newPhotosDraft: undefined })
        const paths = draft.files.map((file) => file.id).filter((x) => !draft.leftOut.includes(x))
        run({ type: 'import', rollID: draft.rollID, paths }, true)
        return
      }
      case 'movePhotos': {
        if (c.action === 'close') return patch({ moveDraft: undefined })
        if (c.action === 'open' || c.action === 'split') {
          const all = c.action === 'open' ? s.rolls.flatMap((r) => r.assets) : roll!.assets
          const start = all.findIndex((x) => x.id === focus)
          const keys = new Set(all.filter((x, i) => (c.action === 'open' ? selected.has(x.id) : i >= start)).map((x) => x.copyOf ?? x.id))
          moving = new Set(all.filter((x) => keys.has(x.copyOf ?? x.id)).map((x) => x.id))
          const chosen = all.filter((x) => moving.has(x.id) && (c.action === 'split' || selected.has(x.id)))
          const sources = s.rolls.filter((r) => r.assets.some((x) => moving.has(x.id)))
          return patch({ moveDraft: {
            isSplit: c.action === 'split', count: chosen.length, first: chosen[0].filename, last: chosen.at(-1)!.filename,
            companions: moving.size - chosen.length,
            targets: s.rolls.filter((r) => !r.removedAt).filter((r) => sources.length > 1 || r !== sources[0]).map((r) => r.id),
            name: sources[0].name + ' 2', warnings: [], isMoving: false,
          } })
        }
        const draft = s.moveDraft!
        const target = s.rolls.find((r) => r.id === c.rollID)
        // The simulated second roll was scanned with another light.
        const warnings = target && s.rolls.indexOf(target) === 1
          ? [{ kind: 'filmBase' as const, count: moving.size + 2 }, { kind: 'orientation' as const, count: moving.size }] : []
        if (c.action === 'change') return patch({ moveDraft: { ...draft, rollID: c.rollID, name: c.name ?? draft.name, warnings } })
        const photos = s.rolls.flatMap((r) => r.assets).filter((x) => moving.has(x.id))
        const from = s.rolls.findLastIndex((r) => r.assets.some((x) => moving.has(x.id)))
        const next = s.filteredAssets.slice(s.filteredAssets.findLastIndex((x) => moving.has(x)) + 1)[0]
          ?? s.filteredAssets.findLast((x) => !moving.has(x))
        const name = target?.name ?? (c.name?.trim() || draft.name)
        action = title(draft.isSplit ? 'studio.splitRoll' : 'studio.moveToRoll', name)
        s.rolls = s.rolls.map((r) => ({ ...r, assets: r.assets.filter((x) => !moving.has(x.id)) }))
        const goal: FilmRoll = target ? s.rolls.find((r) => r.id === target.id)! : { ...s.rolls[from], id: id(), name, rollNotes: undefined, processing: film.set(s.rolls[from].processing, 'sleeve', ''), assets: [] }
        if (!target) s.rolls.splice(from + 1, 0, goal)
        s.rolls = s.rolls.map((r) => (r.id === goal.id ? { ...r, assets: [...r.assets, ...photos] } : r))
        s.moveDraft = undefined
        Object.assign(s, browse(s))
        if (s.selectedSection === 'roll') {
          if (next) choose([next])
          else {
            s.selectedRollID = goal.id
            Object.assign(s, browse(s))
            choose([s.filteredAssets[0]])
          }
        }
        notice(t('studio.moved', draft.count, name) + (draft.companions ? t('studio.movedAlong', draft.companions) : ''))
        refresh = true
        break
      }
      case 'yearbook': {
        if (c.action === 'close') return patch({ yearbook: undefined })
        if (c.action === 'open') return patch({ yearbook: yearbook(s, c.year) })
        const rules = [{ ...newRule(c.kind as 'stock'), comparison: 'equals' as const, value: c.label! }]
        return patch({ yearbook: undefined, albumDraft: draftState(s, { id: crypto.randomUUID().toUpperCase(), name: '', matchesAll: true, rules }, true) })
      }
      case 'album': {
        const open = (albumDraft: StudioState['albumDraft']) => patch({ albumDraft })
        if (c.action === 'cancel') return open(undefined)
        if (s.protection === 'locked' || s.protection === 'damaged') return
        if (c.action === 'new') {
          const f = s.libraryFilter, rules = []
          const search = searchRules(s)
          rules.push(...search.rules)
          if (f.minimumRating && !rules.some((r) => r.field === 'rating' && r.comparison === 'atLeast' && r.value === String(f.minimumRating))) rules.push({ ...newRule('rating'), value: String(f.minimumRating) })
          if (f.colorLabel !== undefined) rules.push({ ...newRule('colorLabel'), value: String(f.colorLabel) })
          if (f.favoritesOnly) rules.push(newRule('favorite'))
          if (f.lockedOnly) rules.push({ ...newRule('state'), value: 'locked' })
          if (f.developmentState !== 'any')
            rules.push({ ...newRule('state'), comparison: f.developmentState === 'converted' ? 'equals' as const : 'differs' as const })
          return open(draftState(s, { id: crypto.randomUUID().toUpperCase(), name: '', matchesAll: true, rules: rules.length ? rules : [newRule('rating')] }, true, search.leftOut))
        }
        if (c.action === 'edit') {
          const album = s.smartAlbums.find((x) => x.id === c.id)
          return album && open(draftState(s, album, false))
        }
        if (c.action === 'change') {
          if (!s.albumDraft || c.album?.id !== s.albumDraft.album.id) return
          const { album, isNew, leftOut } = s.albumDraft
          return open(draftState(s, { ...c.album!, rules: c.album!.rules.map((r) => adapt(r, album.rules.find((x) => x.id === r.id))) }, isNew, leftOut))
        }
        if (c.action === 'delete') {
          const album = s.smartAlbums.find((x) => x.id === c.id)
          if (!album) return
          const before = s.selectedAlbumID === c.id && s.selectedSection === 'smartAlbum'
            ? { ...s, selectedSection: 'allPhotos' as const, selectedAlbumID: undefined } : s
          const editHistory = remember(title('history.deleteSmartAlbum', album.name), before)
          publish({ ...before, smartAlbums: s.smartAlbums.filter((x) => x !== album), editHistory, albumDraft: undefined }, true)
          return notice(t('studio.albumDeleted', album.name))
        }
        if (!s.albumDraft?.canSave) return
        const { album, isNew } = s.albumDraft
        const old = s.smartAlbums.find((x) => x.id === album.id)
        if (isNew === !!old) return
        const saved = { ...album, name: album.name.trim() || c.name!, rules: album.rules.filter(complete) }
        const sameRules = old && saved.matchesAll === old.matchesAll && JSON.stringify(saved.rules) === JSON.stringify(old.rules)
        const editHistory = sameRules && old?.name === saved.name ? s.editHistory
          : remember(title(!old ? 'history.newSmartAlbum' : sameRules ? 'history.renameSmartAlbum' : 'history.editSmartAlbum', saved.name))
        const next = browse({ ...s, albumDraft: undefined, searchText: '', editHistory,
          smartAlbums: [...s.smartAlbums.filter((x) => x !== old), saved].sort((x, y) => x.name.localeCompare(y.name)),
          selectedSection: 'smartAlbum', selectedAlbumID: saved.id })
        next.selectedAssetID = next.selectedAssetID ?? next.filteredAssets[0]
        next.selectedAssetIDs = next.selectedAssetID ? [next.selectedAssetID] : []
        publish(next)
        return notice(t('studio.albumSaved', saved.name))
      }
      case 'photoAlbum': {
        const own = openAlbum(s), chosen = s.filteredAssets.filter((x) => selected.has(x)),
          dragged = c.photo && !selected.has(c.photo) ? [c.photo] : chosen
        const ask = (title: string, args: string[], name: string | undefined, accept: string, message: string | undefined, reply: (text: string) => void) => {
          promptReply = (ok, _, text) => { if (ok) reply(text ?? '') }
          receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
            id: id(), title: [{ key: 'studio.' + title, arguments: args }], message: message ? [{ key: 'studio.' + message, arguments: [] }] : [],
            accept: [{ key: 'studio.' + accept, arguments: [] }], cancel: [{ key: 'studio.cancel', arguments: [] }],
            initialText: name === undefined ? undefined : [{ key: 'studio.literal', arguments: [name] }], warning: name === undefined,
          } })
        }
        /** One step back, whatever the album was before. */
        const keep = (key: string, subject: string, next: Partial<StudioState>, message?: string) => {
          const shown = browse({ ...state, ...next, editHistory: remember(title(key, subject)) })
          if (!shown.selectedAssetID && shown.filteredAssets.length) {
            const gone = state.filteredAssets.indexOf(state.selectedAssetID!)
            shown.selectedAssetID = shown.filteredAssets[Math.min(Math.max(0, gone), shown.filteredAssets.length - 1)]
            shown.selectedAssetIDs = [shown.selectedAssetID]
          }
          publish(shown)
          if (message) notice(message)
        }
        const album = albumsOf(s).find((x) => x.id === c.id)
        switch (c.action) {
          case 'create':
          case 'collect': {
            const photos = c.action === 'collect' ? chosen : []
            const stem = c.stem ?? t('studio.photoAlbumName')
            let number = 1
            while (s.photoAlbums.some((album) => album.name === stem + ' ' + number)) number++
            const name = stem + ' ' + number
            return ask(photos.length ? 'collectAlbum' : 'newPhotoAlbum', photos.length ? [String(photos.length)] : [],
              name, 'create', 'newPhotoAlbumText', (text) => {
                const made = newAlbum(text.trim() || name, photos)
                keep('studio.newPhotoAlbum', made.name, { photoAlbums: [...state.photoAlbums, made], selectedSection: 'smartAlbum', selectedAlbumID: made.id, albumOrder: true, searchText: '' },
                  photos.length ? t('studio.photoAlbumFilled', made.name, photos.length) : t('studio.photoAlbumCreated', made.name))
              })
          }
          case 'rename': {
            const target = album ?? own!
            return ask('renamePhotoAlbum', [], target.name, 'rename', undefined, (name) =>
              keep('studio.renamePhotoAlbum', name, { photoAlbums: albumsOf(state).map((x) => (x.id === target.id ? { ...x, name } : x)) }, t('studio.photoAlbumRenamed', name)))
          }
          case 'delete': {
            const target = album ?? own!
            return ask('removePhotoAlbum', [target.name], undefined, 'deleteAlbum', 'removePhotoAlbumText', () =>
              keep('studio.deleteAlbum', target.name, { photoAlbums: state.photoAlbums.filter((x) => x.id !== target.id), ...(own?.id === target.id && { selectedSection: 'allPhotos' as const }) },
                t('studio.photoAlbumDeleted', target.name)))
          }
          case 'toggle':
          case 'add':
          case 'remove': {
            const target = album ?? own!, photos = c.action === 'add' ? dragged : chosen
            if (c.action === 'remove' || (c.action === 'toggle' && photos.every((x) => target.photos.includes(x))))
              return keep('studio.removeFromAlbum', target.name, { photoAlbums: withPhotos(s, target.id, (all) => all.filter((x) => !photos.includes(x))) }, t('studio.removedFromAlbum', photos.length, target.name))
            const added = photos.filter((x) => !target.photos.includes(x))
            if (!added.length) return notice(t('studio.inAlbumAlready', target.name))
            return keep('studio.addToAlbum', target.name, { photoAlbums: withPhotos(s, target.id, (all) => [...all, ...added]) }, t('studio.addedToAlbum', added.length, target.name))
          }
          case 'arrange':
          case 'place': {
            if (!s.albumOrder) return notice(t('studio.arrangeOrder'))
            const list = s.filteredAssets, places = chosen.map((x) => list.indexOf(x)), first = Math.min(...places), last = Math.max(...places)
            const [target, after] = c.action === 'place' ? [c.target, c.after ?? true]
              : c.step === 'earlier' ? [list[first - 1] ?? list[first], false]
                : c.step === 'later' ? [list[last + 1] ?? list[last], true]
                  : c.step === 'first' ? [own!.photos[0], false] : [undefined, true]
            const photoAlbums = withPhotos(s, own!.id, (all) => placed(all, c.action === 'place' ? dragged : chosen, target, after))
            if (photoAlbums.find((x) => x.id === own!.id)!.photos.join() === own!.photos.join())
              return c.action === 'arrange' ? notice(t(c.step === 'earlier' || c.step === 'first' ? 'studio.arrangeFirst' : 'studio.arrangeLast')) : undefined
            return keep('studio.arrangeAlbum', own!.name, { photoAlbums })
          }
          case 'roll': {
            const r = s.rolls.find((x) => x.id === c.id)!
            if (s.batch) return notice(t('studio.waitForBatch'))
            if (dragged.every((x) => r.assets.some((y) => y.id === x))) return notice(t('studio.inRollAlready', r.name))
            const before = { selectedAssetIDs: s.selectedAssetIDs, selectedAssetID: s.selectedAssetID }
            Object.assign(state, { selectedAssetIDs: dragged, selectedAssetID: dragged[0] })
            run({ type: 'movePhotos', action: 'open' })
            Object.assign(state, before)
            run({ type: 'movePhotos', action: 'change', rollID: r.id })
            const draft = state.moveDraft!
            if (!draft.warnings.length && !draft.companions) run({ type: 'movePhotos', action: 'apply', rollID: r.id })
            return
          }
        }
        return
      }
      case 'filmEdge': {
        const known = s.filmEdge ?? { measurement: { phase: 'idle' as const, progress: 0 }, sourceAvailable: false, candidates: [] }
        if (!roll || known.blocked) return
        if (c.action === 'setChoice') {
          const targets = new Set([...(s.linkDevelopment ? selected : [focus!])].filter((id) => !photo(s, id)?.isSlide))
          edit(() => ({ filmEdgeChoice: c.choice, preserveSprockets: c.choice === 'own' }), targets)
          break
        }
        const chosen = c.action === 'chooseSource'
        const candidate = roll.assets.find((x) => x.id === c.sourceID)
        if (chosen && (!candidate || !candidate.isConverted || candidate.isSlide || candidate.trashedAt || candidate.sourceCrop)) return
        const cancelled = c.action === 'cancelMeasurement'
        const offline = chosen && s.missingOriginals.includes(c.sourceID!)
        record = !cancelled && !offline
        const mockEdge: EdgeRoll['mockEdge'] = cancelled || offline
          ? { ...known, measurement: { phase: cancelled ? 'cancelled' : 'refused', progress: 0, reason: offline ? 'offline' : undefined } }
          : { ...known, measurement: { phase: chosen ? 'ready' : 'idle', progress: +chosen },
              sourceFormat: chosen ? c.format ?? 'perforated35' : undefined,
              sourceAssetID: chosen ? c.sourceID : undefined, sourceAvailable: chosen }
        s.rolls = s.rolls.map((r) => r === roll ? { ...r, mockEdge } : r)
        break
      }
      case 'negative': {
        clearTimeout(measureTimer)
        measuring = undefined
        const roll = s.rolls.find((r) => r.assets.some((x) => x.id === s.selectedAssetID))
        const waiting = roll?.assets.filter((x) => c.action === 'measureRoll' || x.id === s.selectedAssetID).map((x) => x.id) ?? []
        const step = () => {
          measured.add(waiting.shift()!)
          measuring = waiting.length || undefined
          if (measuring) measureTimer = window.setTimeout(step, 120)
          patch({})
        }
        if (c.action === 'toggle') negativeOpen = !negativeOpen
        else if (c.action !== 'stop') {
          measuring = waiting.length
          measureTimer = window.setTimeout(step, 400)
        }
        return patch({})
      }
      case 'castView':
        return patch({ castView: (c.on ?? !s.castView) || undefined })
      case 'densitometer':
        return patch({ densitometer: densitometer(s, c) })
      case 'consistency': {
        action = title(c.action === 'range' ? 'command.sharedRange' : c.action === 'whites' ? 'command.rollWhites' : 'command.ownRange')
        const show = (ids: string[]) => {
          if (!ids.length) return
          if (!ids.every((id) => state.filteredAssets.includes(id)))
            publish({ ...state, selectedSection: 'roll', selectedRollID: state.consistency!.rollID, searchText: '',
              libraryFilter: { minimumRating: 0, favoritesOnly: false, developmentState: 'any' } }, true)
          const focus = ids.includes(state.selectedAssetID!) ? state.selectedAssetID! : ids[0]
          anchor = focus
          publish({ ...state, selectedAssetIDs: ids, selectedAssetID: focus })
          if (ids.length > 1) notice(t('selected', ids.length))
        }
        if (c.action === 'close') return patch({ consistency: undefined })
        if (c.action === 'select') return show([c.id!])
        if (c.action === 'group') {
          const { ids } = s.consistency!.lights!.groups[c.index!],
            ready = ids.filter((x) => s.rolls.some((r) => r.assets.some((y) => y.id === x && developed(y))))
          return show([...ready, ...ids.filter((x) => !ready.includes(x))])
        }
        if (c.action === 'matchGroup') {
          run({ type: 'match', action: 'open' })
          return run({ type: 'match', action: 'settings', brightness: false })
        }
        if (c.action === 'groups') {
          const open = !s.consistency?.lights
          if (!s.consistency) run({ type: 'consistency', action: 'open' })
          return state.consistency && patch({ consistency: { ...state.consistency, lights: open ? lightGroups(state.consistency.report.frames, state.selectedAssetIDs, a) : undefined } })
        }
        if (c.action === 'range') {
          const roll = s.rolls.find((r) => (c.rollID ? r.id === c.rollID : r.assets.some((x) => x.id === s.selectedAssetID)))
          if (!roll || !canShareRange(roll)) return notice(t('studio.sharedRangeFew'))
          const next = shareRange(roll, sharesRange(roll) ? undefined : { setups: [], leftOut: roll.sharedRange?.leftOut }, (x) => held(s, x)),
            negatives = next.assets.filter((x) => !x.trashedAt && x.isConverted && !x.isSlide),
            shared = negatives.filter((x) => rangeRole(next, x) === 'shared').length
          s.rolls = s.rolls.map((r) => (r === roll ? next : r))
          notice(!next.sharedRange ? t('studio.sharedRangeOff')
            : shared === negatives.length ? t('studio.sharedRangeOn', shared) : t('studio.sharedRangeSome', shared, negatives.length - shared))
          break
        }
        if (c.action === 'ownRange') {
          const role = (x: string) => state.density[x]?.sharedRange,
            leaves = [...selected].some((x) => role(x) === 'shared'),
            ids = [...selected].filter((x) => role(x) === (leaves ? 'shared' : 'alone') && !held(s, x))
          if (!ids.length) return notice(t('studio.sharedRangeNone'))
          s.rolls = s.rolls.map((r) => {
            if (!r.sharedRange || !r.assets.some((x) => ids.includes(x.id))) return r
            const leftOut = r.assets.map((x) => x.id).filter((x) => ids.includes(x) ? leaves : r.sharedRange!.leftOut?.includes(x))
            return shareRange(r, { ...r.sharedRange, leftOut: leftOut.length ? leftOut : undefined }, (x) => held(s, x))
          })
          notice(t(leaves ? 'studio.sharedRangeLeft' : 'studio.sharedRangeJoined', ids.length))
          break
        }
        if (c.action === 'whites') {
          const roll = s.rolls.find((r) => (c.rollID ? r.id === c.rollID : r.assets.some((x) => x.id === s.selectedAssetID))),
            photos = new Set(roll ? withoutWhite(roll).map((a) => a.id) : [])
          if (!photos.size) return notice(t('studio.whitesEven'))
          change((a) => ({ isEdited: true, adjustments: { ...a.adjustments, densityCalibration: { ...a.adjustments.densityCalibration,
            maximumDensity: { linearRGB: { red: 0.09, green: 0.05, blue: 0.03 }, sampledAt: a.importedAt, isRollWhite: true } } } }), photos)
          notice(t('studio.whitesTaken', photos.size))
          break
        }
        if (c.action === 'outliers')
          return show(s.consistency!.report.frames
            .filter((f) => (c.issue ? f.issues.includes(c.issue) : f.issues.length)).map((f) => f.id))
        const roll = s.rolls.find((r) => (c.rollID ? r.id === c.rollID : r.assets.some((x) => x.id === s.selectedAssetID)))
        if (!roll?.assets.some((x) => !x.trashedAt)) return
        const first = roll.assets.find((x) => !x.trashedAt)!.id
        const pending = q.has('measuring') ? 4 : 0
        const session = consistency(roll, s.selectedAssetID, pending)
        const measure = () => {
          const now = state.consistency
          if (!now?.pending) return
          patch({ consistency: { ...now, pending: now.pending - 1 } })
          setTimeout(measure, 200)
        }
        if (pending) setTimeout(measure, 200)
        if (roll.assets.some((x) => x.id === s.selectedAssetID)) return patch({ consistency: session })
        return publish({ ...s, consistency: session, selectedSection: 'roll', selectedRollID: roll.id, searchText: '',
          selectedAssetID: first, selectedAssetIDs: [first] }, true)
      }
      case 'secondDisplay': {
        const second = s.secondDisplay
        if (c.action === 'lock') secondLock = second.isLocked ? undefined : focus
        const open = c.action === 'toggle' ? !second.isOpen : c.action !== 'close'
        return patch({ secondDisplay: {
          ...second, isOpen: open, content: c.content ?? second.content, displayID: c.display ?? second.displayID ?? second.displays[0]?.id,
        } })
      }
      case 'lightbox': {
        const ids = s.lightbox ? lightboxPhotos(s) : [],
          index = ids.indexOf(focus ?? '')
        const show = (id?: string) => id && patch({ selectedAssetID: id, selectedAssetIDs: [id] })
        const start = (isPlaying: boolean) => {
          chosen = selected.size > 1 ? [...selected] : undefined
          tour = chosen ? s.filteredAssets.filter((id) => selected.has(id)) : s.filteredAssets
          const id = focus && tour.includes(focus) ? focus : tour[0]
          if (id) patch({
            selectedAssetID: id, selectedAssetIDs: [id],
            lightbox: { viewID: crypto.randomUUID(), survey: c.action === 'survey' ? tour : undefined, isPlaying: isPlaying && tour.length > 1, showsOriginal: false, position: 1, count: tour.length, details: [] },
          })
        }
        switch (c.action) {
          case 'survey': return start(false)
          case 'focus': return show(c.id)
          case 'remove': {
            const index = ids.indexOf(c.id!)
            tour = ids.filter((id) => id !== c.id)
            chosen = tour
            return show(focus === c.id ? tour[index] ?? tour.at(-1) : focus)
          }
          case 'open': return s.lightbox ? undefined : start(false)
          case 'close': {
            clearTimeout(slide)
            const retakes = surveyedRetakes
            surveyedRetakes = undefined
            return patch({
              retakes, lightbox: undefined,
              ...(chosen && focus && chosen.includes(focus) ? { selectedAssetIDs: [...chosen.filter((id) => id !== focus), focus] } : {}),
            })
          }
          case 'previous': return show(ids[index - 1])
          case 'next': return show(ids[index + 1])
          case 'first': return show(ids[0])
          case 'last': return show(ids.at(-1))
          case 'compare':
            if (!s.lightbox || (c.id && c.id !== s.lightbox.viewID)) return
            return patch({ lightbox: { ...s.lightbox, viewID: c.id ?? id(), showsOriginal: !s.lightbox.showsOriginal } })
          case 'pause': return patch({ lightbox: { ...s.lightbox!, isPlaying: false } })
          case 'settings': return patch({ lightboxSettings: c.settings! })
          case 'play':
            if (!s.lightbox) return start(true)
            return patch({
              lightbox: { ...s.lightbox, isPlaying: true },
              ...(!s.lightboxSettings.loops && index === ids.length - 1 ? { selectedAssetID: ids[0], selectedAssetIDs: [ids[0]] } : {}),
            })
        }
        break
      }
      case 'videoExport': {
        const settings = c.settings ?? { secondsPerFrame: 3, transition: 'crossfade' as const, title: '', frameRate: 30, width: 1920, height: 1080 }
        const count = s.lightbox ? lightboxPhotos(s).length : s.selectedAssetIDs.length
        if (c.action === 'cancel') return patch({ videoExport: { phase: 'cancelled', progress: 0, count, settings } })
        const running = { phase: 'running' as const, progress: 0, count, settings }
        patch({ videoExport: running })
        setTimeout(() => patch({ videoExport: { ...running, phase: 'completed', progress: 1 } }), 250)
        return
      }
      case 'recipe': {
        const session = s.recipe
        const roll = s.rolls.find((r) => r.assets.some((x) => x.id === s.selectedAssetID))
        const show = (values: Partial<RecipeState>) =>
          patch({ recipe: { ...session!, revision: session!.revision + 1, file: undefined, preset: undefined, ...values } })
        const share = (name: string, note: string, includesFilmStock: boolean): Partial<RecipeState> => {
          const recipe: Recipe = {
            name, note, filmStock: includesFilmStock ? roll!.filmStock : '',
            look: s.colorLooks.find((l) => l.id === a!.adjustments.colorLookID)?.name.concat('.cube') ?? '',
            adjustments: a!.adjustments,
          }
          return { name, note, includesFilmStock, filmStock: recipe.filmStock, values: values(recipe), link: link(recipe) }
        }
        const open = (text: string) => {
          const found = text.trim() ? read(text) : undefined
          opened = typeof found === 'object' ? found : undefined
          show({
            name: opened?.name ?? '', note: opened?.note ?? '', filmStock: opened?.filmStock ?? '',
            values: opened ? values(opened) : [], isRead: !!opened, canApply: !!opened && !!a,
            failure: typeof found === 'string' ? [{ key: found, arguments: [] }] : undefined,
            lacksColorLook: !!opened?.look && !s.colorLooks.some((l) => l.name + '.cube' === opened!.look),
            isForAnotherFilm: !!opened?.filmStock && !!roll?.filmStock && opened.filmStock !== roll.filmStock,
          })
        }
        if (c.action === 'share' || c.action === 'open') {
          opened = undefined
          const empty: RecipeState = {
            mode: c.action, revision: 0, assetID: a?.id, name: '', note: '', rollStock: roll?.filmStock ?? '',
            includesFilmStock: true, filmStock: '', values: [], isRead: false, isBusy: false, lacksColorLook: false,
            isForAnotherFilm: false, canApply: false,
          }
          if (c.action === 'open') return patch({ recipe: empty })
          const preset = s.developmentPresets.find((p) => p.id === s.activeDevelopmentPresetID)
          return patch({ recipe: { ...empty, ...share(preset ? presetText(preset) : t('recipe.named', roll!.filmStock), '', true) } })
        }
        if (!session) return
        if (c.action === 'edit' || c.action === 'save') {
          const edited = share(c.name ?? session.name, c.note ?? session.note, c.includesFilmStock ?? session.includesFilmStock)
          if (c.action === 'edit') return show(edited)
          const file = 'D:/Exports/' + t('recipe.filename', edited.name!) + '.jpg'
          show({ ...edited, file })
          return notice(t('studio.recipeSaved', file.split('/').pop()!))
        }
        if (c.action === 'read') return open(c.text ?? '')
        if (c.action === 'choose')
          return open(link({
            name: t('recipe.named', stocks[1]), note: '', filmStock: stocks[1], look: 'Teal.cube',
            adjustments: { ...defaults, exposure: 0.4, contrast: 0.18, temperature: 420, tint: -6,
              colorGrading: { shadows: { hueDegrees: 205, amount: 0.24 }, midtones: { hueDegrees: 0, amount: 0 }, highlights: { hueDegrees: 42, amount: 0.14 } } },
          }))
        if (c.action === 'copied') return notice(t('studio.recipeCopied'))
        if (c.action === 'reveal') return notice(t('mockPath', session.file ?? ''))
        if (c.action === 'close') return patch({ recipe: undefined })
        if (!opened) return
        if (c.action === 'preset') {
          const name = opened.name || t('recipe.untitled')
          s.developmentPresets = [...s.developmentPresets, {
            version: 1, id: id(), name, summary: opened.note || opened.filmStock, adjustments: opened.adjustments,
            createdAt: now(), updatedAt: now(), isBuiltIn: false,
          }]
          return patch({ developmentPresets: s.developmentPresets, recipe: { ...session, preset: name } })
        }
        const look = opened.adjustments
        edit((d) => applied(d, look), selected, true)
        s.recipe = undefined
        notice(t('studio.recipeApplied', opened.name || t('recipe.untitled')))
        break
      }
      case 'resetGeometry':
        edit(() => ({ straightenDegrees: 0, keystoneHorizontal: 0, keystoneVertical: 0 }), current)
        break
      case 'crop': {
        if (!a || a.id !== c.id) return
        const { crop: before, straightenDegrees } = a.adjustments
        if (c.action === 'open') {
          cropBaseline = { crop: before, straightenDegrees }
          return notice(t('studio.crop'))
        }
        if (c.action === 'cancel') {
          const kept = cropBaseline
          cropBaseline = undefined
          if (!kept || (kept.crop === before && kept.straightenDegrees === straightenDegrees)) return
          edit(() => kept, current)
          notice(t('studio.cancelledCrop'))
          break
        }
        if (c.action === 'perspective' && c.corners) {
          const m = s.metadata[a.id]
          const result = perspectiveCrop(a, { width: m.pixelWidth, height: m.pixelHeight }, c.corners)
          if (!result) throw Error(t('crop.unreachable'))
          edit(() => result, current)
          cropBaseline = undefined
          break
        }
        if (c.action === 'nudge') {
          const rect = before?.rect ?? full
          edit(() => ({ crop: {
            ...(before ?? { aspect: 'free', orientation: 'landscape' }),
            rect: dragged(rect, 'move', { x: 0, y: 0 }, { x: (c.dx ?? 0) / 400, y: (c.dy ?? 0) / 400 }),
          } }), current)
          break
        }
        const surface = s.cropWidth! / s.cropHeight!
        const previous = a.adjustments.crop
        const aspect = c.aspect ?? previous?.format ?? previous?.aspect ?? 'original'
        const vertical = previous ? previous.orientation === 'portrait' : surface < 1
        const portrait = c.aspect ? vertical : !vertical
        const ratio = ratios[aspect] || Math.max(surface, 1 / surface)
        const scale = (portrait ? 1 / ratio : ratio) / surface
        const width = Math.min(1, scale), height = Math.min(1, 1 / scale)
        const rect = aspect === 'free' ? previous?.rect ?? full : { x: (1 - width) / 2, y: (1 - height) / 2, width, height }
        const extended = cropOptions.find((o) => o.id === aspect)?.extended
        edit(() => ({ crop: { aspect: extended ? 'free' : aspect, format: extended ? aspect : undefined, orientation: portrait ? 'portrait' : 'landscape', rect } }), current)
        break
      }
      case 'cropDrag': {
        action = title(editTitles.crop)
        if (!a || a.id !== c.id) return
        if (cropDrag?.group !== c.group)
          cropDrag = { group: c.group, crop: a.adjustments.crop, degrees: a.adjustments.straightenDegrees ?? 0 }
        const { crop: start = { aspect: 'free', orientation: 'landscape', rect: full }, degrees } = cropDrag,
          { rect } = start
        const at = (p: typeof c.point) => ({ x: p.x / c.width, y: p.y / c.height })
        if (c.grip === 'straighten') {
          const angle = (p: typeof c.point) =>
            (Math.atan2(p.y - (rect.y + rect.height / 2) * c.height, p.x - (rect.x + rect.width / 2) * c.width) * 180) / Math.PI
          const turn = ((angle(c.point) - angle(c.start) + 540) % 360) - 180
          edit(() => ({ straightenDegrees: Math.min(45, Math.max(-45, degrees + turn)) }), current)
          break
        }
        const locked = !!start.format || start.aspect !== 'free' || c.keepsShape
        const next = dragged(rect, c.grip, at(c.start), at(c.point), locked ? rect.width / rect.height : undefined, c.fromCenter)
        edit(() => ({ crop: { ...start, rect: next } }), current)
        break
      }
      case 'mark': {
        const { rating, colorLabel, isFavorite } = c.value
        if (rating !== undefined)
          action = rating ? [{ key: editTitles.rate, arguments: [String(rating)] }] : title(editTitles.clearRating)
        if (colorLabel !== undefined)
          action = colorLabel ? [{ key: editTitles.colorLabel, arguments: [''], argumentKeys: { 0: labels[colorLabel] } }] : title(editTitles.clearLabel)
        if (isFavorite !== undefined) action = title(isFavorite ? editTitles.favorite : editTitles.unfavorite)
        change(() => c.value)
        refresh = true
        const visible = s.lightbox ? lightboxPhotos(s) : s.filteredAssets
        const next = focus && visible[visible.indexOf(focus) + 1]
        if (s.lightbox) {
          const { filename, rating, colorLabel, isFavorite } = s.rolls.flatMap((r) => r.assets).find((x) => x.id === focus)!
          s.lightbox = { ...s.lightbox, mark: { number: (s.lightbox.mark?.number ?? 0) + 1, filename, rating, colorLabel, isFavorite } }
        }
        if (next && c.advance && selected.size === 1 && s.preferences.autoAdvance) choose([next])
        break
      }
      case 'lock': {
        const ids = c.unlock ? [c.unlock] : s.selectedAssetIDs,
          photos = ids.map((x) => photo(s, x)!).filter((x) => developed(x) && !queued(s, x.id)),
          on = !c.unlock && !photos.every((x) => x.isLocked),
          targets = photos.filter((x) => !!x.isLocked !== on).map((x) => x.id)
        if (!targets.length) return
        action = title(on ? 'command.lock' : 'command.unlock')
        change(() => ({ isLocked: on || undefined }), new Set(targets))
        const left = on ? ids.filter((x) => !developed(photo(s, x)!)).length : 0
        notice((ids.length === 1 ? t(on ? 'studio.lockedOne' : 'studio.unlockedOne') : t(on ? 'studio.lockedCount' : 'studio.unlockedCount', targets.length))
          + (left ? t('studio.lockUndeveloped', left) : ''))
        break
      }
      case 'preferences': {
        // Studio keeps these in its settings.
        if (c.values.foldedSections) globalThis.sessionStorage?.setItem('jnl.mock.folded', JSON.stringify(c.values.foldedSections))
        if (c.values.photoScope) globalThis.sessionStorage?.setItem('jnl.mock.scope', JSON.stringify(c.values.photoScope))
        if (c.values.layout) globalThis.sessionStorage?.setItem(layoutKey, JSON.stringify(c.values.layout))
        const { cropGuide = s.cropGuide, recentCommand, softProof, pickSoftProof, ...values } = c.values
        if (recentCommand) {
          recentCommands = [recentCommand, ...recentCommands.filter((x) => x !== recentCommand)].slice(0, 20)
          return
        }
        if (pickSoftProof) {
          return patch({ preferences: {
            ...s.preferences,
            softProof: {
              enabled: true,
              profilePath: 'D:/Profiles/JNL-Synthetic.icc',
              profileName: 'JNL-Synthetic.icc',
              intent: 1,
              gamutWarning: false,
              available: !q.has('softproof-missing'),
            },
          } })
        }
        if (softProof) {
          const current = s.preferences.softProof
          return patch({ cropGuide, preferences: {
            ...s.preferences,
            ...values,
            softProof: {
              enabled: softProof.enabled ?? current?.enabled ?? false,
              intent: softProof.intent ?? current?.intent ?? 1,
              gamutWarning: softProof.gamutWarning ?? current?.gamutWarning ?? false,
              profilePath: current?.profilePath,
              profileName: current?.profileName,
              available: current?.available ?? false,
            },
          } })
        }
        return patch({ cropGuide, preferences: { ...s.preferences, ...values } })
      }
      case 'copyPhotos': {
        const picked = s.filteredAssets.filter((id) => s.selectedAssetIDs.includes(id)).map((id) => s.rolls.flatMap((r) => r.assets).find((x) => x.id === id)!)
        const photos = picked.filter((x) => !s.missingOriginals.includes(x.id) && developed(x)),
          raw = picked.filter((x) => !s.missingOriginals.includes(x.id) && !developed(x)).map((x) => x.filename)
        if (picked.length > 20) return notice(t('studio.shareLimit', 20))
        if (!photos.length) return notice(t('studio.shareUndeveloped', raw.join(', ')))
        return share(photos.length, () =>
          notice(t('studio.copiedPhotos', photos.length, 2048) + (raw.length ? t('studio.shareSkippedUndeveloped', raw.join(', ')) : '')))
      }
      case 'chooseEditor':
        // The system dialog chooses the program; `?editor=` stands in for it.
        return patch({ preferences: { ...s.preferences, editor: q.get('editor') ?? 'Photo Editor' } })
      case 'externalEdit': {
        const picked = s.filteredAssets.filter((x) => s.selectedAssetIDs.includes(x)).map((x) => s.rolls.flatMap((r) => r.assets).find((y) => y.id === x)!)
        const present = picked.filter((x) => !s.missingOriginals.includes(x.id)),
          photos = present.filter(developed),
          raw = present.filter((x) => !developed(x)).map((x) => x.filename)
        if (!photos.length)
          return notice(raw.length ? t('studio.shareUndeveloped', raw.join(', ')) : t('studio.shareOffline', picked.map((x) => x.filename).join(', ')))
        if (!s.preferences.editor) patch({ preferences: { ...s.preferences, editor: q.get('editor') ?? 'Photo Editor' } })
        const fresh = photos.filter((x) => !x.retouchedFrom).map((x) => x.id),
          known = photos.filter((x) => x.retouchedFrom).map((x) => x.id),
          left = raw.length ? t('studio.shareSkippedUndeveloped', raw.join(', ')) : ''
        if (fresh.length <= 10) return retouch(fresh, known, left)
        promptReply = (accepted) => accepted && retouch(fresh, known, left)
        return receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
          id: id(),
          title: [{ key: 'studio.retouchMany', arguments: [String(fresh.length)] }],
          message: [{ key: 'studio.retouchManyText', arguments: [] }],
          accept: [{ key: 'studio.retouchManyAccept', arguments: [] }],
          cancel: [{ key: 'studio.cancel', arguments: [] }],
          warning: false,
        } })
      }
      case 'threeLight': {
        if (c.action === 'open') {
          const shots = threeLightShots(s)
          if (!shots) return notice(t('rgb.select'))
          return patch({ threeLightDraft: {
            ...threeLight, id: id(), ids: shots.map((a) => a.id), names: shots.map((a) => a.filename),
          } })
        }
        const draft = s.threeLightDraft
        if (!draft || c.id !== draft.id) return
        if (c.action === 'close') return patch({ threeLightDraft: undefined })
        const { gains, orders } = c
        if (!gains || gains.length !== 3 || !gains.every((v) => v >= draft.minimum && v <= draft.maximum) ||
            !orders || orders.length !== draft.ids.length / 3 || !orders.every((o) => draft.orders.includes(o))) return
        const groups = orders.map((order, i) => [...'RGB'].map((key) => draft.ids[3 * i + order.indexOf(key)]))
        patch({ threeLightDraft: undefined })
        share(100, () => {
          const source = state.rolls.find((roll) => roll.assets.some((a) => a.id === draft.ids[0]))
          if (!source || !draft.ids.every((id) => source.assets.some((a) => a.id === id && !a.trashedAt))) return
          const editHistory = remember(title('windows.rgb.title'))
          const folder = 'RGB-' + draft.id.slice(0, 8)
          const metadata = { ...state.metadata }, density = { ...state.density }
          const made = groups.map((ids, n): FilmAsset => {
            const first = source.assets.find((a) => a.id === ids[0])!
            const filename = (n + 1) + '-' + first.filename.replace(/\.[^.]+$/, '') + '-RGB.tif'
            const key = id()
            metadata[key] = metadata[first.id]
            density[key] = density[first.id]
            return {
              ...first, id: key, url: first.url.replace(/[^/\\]+$/, folder + '/' + filename), filename,
              isConverted: false, isEdited: false, isSlide: undefined, isBlackAndWhite: undefined,
              adjustments: { ...defaults, rotationQuarterTurns: first.adjustments.rotationQuarterTurns,
                isHorizontallyFlipped: first.adjustments.isHorizontallyFlipped },
              filmAnalysis: undefined, snapshots: undefined, isLocked: undefined, lastExport: undefined,
              rawSourceOrientation: undefined, rawEXIFOrientation: undefined, stitchedInto: undefined, threeLightFrom: ids,
            }
          })
          const created = made.map((a) => a.id)
          patch({ rolls: state.rolls.map((r) => r === source ? { ...r, assets: [...r.assets, ...made] } : r),
            editHistory, canUndo: true, canRedo: false, metadata, density, selectedAssetID: created[0], selectedAssetIDs: created,
            filteredAssets: [...state.filteredAssets, ...created] })
          notice(t('rgb.done', made.length, folder))
        }, undefined, groups.length)
        return
      }
      case 'stitch':
        if (stitchable(s)) stitch(s.filteredAssets.filter((x) => s.selectedAssetIDs.includes(x)))
        return
      case 'exposureBracket': {
        if (c.action === 'open') {
          const shots = exposureBracketShots(s)
          if (!shots) return notice(t('bracket.select'))
          return patch({ exposureBracketDraft: { id: id(), ids: shots.map((a) => a.id), names: shots.map((a) => a.filename), minimumShots: 2, maximumShots: 3 } })
        }
        const draft = s.exposureBracketDraft
        if (!draft || c.id !== draft.id) return
        if (c.action === 'close') return patch({ exposureBracketDraft: undefined })
        const source = state.rolls.find((roll) => roll.assets.some((a) => a.id === draft.ids[0]))
        if (!source || !draft.ids.every((id) => source.assets.some((a) => a.id === id && !a.trashedAt))) return patch({ exposureBracketDraft: undefined })
        patch({ exposureBracketDraft: undefined })
        share(100, () => {
          const first = source.assets.find((a) => a.id === draft.ids[0])!
          const filename = first.filename.replace(/\.[^.]+$/, '') + '-ExposureBracket.tif'
          const key = id(), metadata = { ...state.metadata }, density = { ...state.density }
          metadata[key] = metadata[first.id]; density[key] = density[first.id]
          const made: FilmAsset = { ...first, id: key, url: first.url.replace(/[^/\\]+$/, filename), filename,
            isConverted: false, isEdited: false, isSlide: undefined, isBlackAndWhite: undefined,
            adjustments: { ...defaults, rotationQuarterTurns: first.adjustments.rotationQuarterTurns, isHorizontallyFlipped: first.adjustments.isHorizontallyFlipped },
            filmAnalysis: undefined, snapshots: undefined, isLocked: undefined, lastExport: undefined,
            rawSourceOrientation: undefined, rawEXIFOrientation: undefined, stitchedInto: undefined, threeLightFrom: undefined, exposureBracketFrom: draft.ids }
          const editHistory = remember(title('windows.bracket.title')), created = [made.id]
          patch({ rolls: state.rolls.map((r) => r === source ? { ...r, assets: [...r.assets, made] } : r), editHistory, canUndo: true, canRedo: false,
            metadata, density, selectedAssetID: made.id, selectedAssetIDs: created, filteredAssets: [...state.filteredAssets, made.id] })
          notice(t('bracket.done', draft.ids.length, filename, first.originalFileInfo?.width ?? 0, first.originalFileInfo?.height ?? 0))
        }, undefined, undefined, draft.ids.length)
        return
      }
      case 'dragOut': {
        if (c.place === 'inside') return
        dragging = !!c.id
        if (c.place === 'back') {
          clearInterval(sharing)
          return patch({ sharing: undefined })
        }
        if (!c.id) return
        const taken = s.selectedAssetIDs.includes(c.id) ? s.filteredAssets.filter((id) => s.selectedAssetIDs.includes(id)) : [c.id]
        const n = taken.filter((id) => !s.missingOriginals.includes(id) && developed(s.rolls.flatMap((r) => r.assets).find((x) => x.id === id)!)).length
        if (taken.length > 20) return notice(t('studio.shareLimit', 20))
        // A browser cannot drag files out; the message tells how far it came.
        if (n) share(n, () => notice(dragging ? t('studio.draggedOut', n) : t('studio.dragOutReady')))
        return
      }
      case 'cancelShare':
        clearInterval(sharing)
        const wasStitching = sharingStitching != null
        sharingStitching = undefined
        patch({ sharing: undefined })
        return notice(t(s.sharing?.exposureBracket ? 'bracket.cancelled' : s.sharing?.threeLight ? 'rgb.cancelled' : wasStitching ? 'studio.stitchCancelled' : 'studio.shareCancelled'))
      case 'copy':
        if (a) {
          patch({
            adjustmentClipboard: {
              sourceFilename: a.filename,
              adjustments: { ...a.adjustments, pausedSections: undefined },
              sourceWasConverted: developed(a),
            },
          })
          notice(t('copied', a.filename))
        }
        return
      case 'reuse': {
        const from = s.rolls.flatMap((r) => r.assets).find((x) => x.id === s.lastDevelopedID)
        if (!from) return
        edit((d) => paste(d, from.adjustments), new Set([...selected].filter((id) => id !== from.id)), from.isConverted)
        notice(t('studio.reused', from.filename))
        break
      }
      case 'paste': {
        if (selected.size > 1) action = [{ key: editTitles.pasteMany, arguments: [String(selected.size)] }]
        const cb = s.adjustmentClipboard
        if (!cb || !c.groups.length) return
        s.pasteGroups = c.groups
        const source = { ...cb.adjustments }
        if (
          c.groups.includes('lut') &&
          source.colorLookID &&
          !s.colorLooks.some((l) => l.id === source.colorLookID)
        ) {
          delete source.colorLookID
          notice(t('preset.missing'))
        }
        edit(
          (d, x) => keepingKind(x, paste(d, source, c.groups)),
          selected,
          cb.sourceWasConverted &&
            c.groups.some((k) => !['orientation', 'border', 'crop', 'heal'].includes(k)),
        )
        {
          const late = [...selected].filter((id) => queued(s, id)).length, count = [...selected].filter((id) => held(s, id)).length
          if (count && count < selected.size)
            notice(t('studio.pastedSome', selected.size - count) + (late ? t('studio.leftWaiting', late) : '') + leftLocked(s, selected), late < count ? 'locked' : undefined)
        }
        break
      }
      case 'jumpToStep': {
        const target = s.editHistory?.find((step) => step.id === c.id)?.position
        if (target === undefined || s.batch) return
        while (undo.length !== target) {
          const [from, to] = target < undo.length ? [undo, redo] : [redo, undo]
          const entry = from.pop()
          if (!entry) break
          to.push(taken(s))
          restore(s, entry, from === redo)
        }
        refresh = true
        record = false
        break
      }
      case 'undo':
      case 'redo': {
        const [from, to] = c.type === 'undo' ? [undo, redo] : [redo, undo]
        const entry = from.pop()
        if (!entry) return
        to.push(taken(state))
        // Going back to before the batch began ends it.
        if (state.batch && entry.mark?.log !== written) {
          written = []
          s.batch = undefined
        }
        const copied = s.rolls.some((r) => r.assets.some((a) => a.url.startsWith(cardFolder + '/')))
        restore(s, entry, from === redo)
        if (copied && c.type === 'undo' && !s.rolls.some((r) => r.assets.some((a) => a.url.startsWith(cardFolder + '/')))) {
          notice(t('card.undo', cardFolder))
        } else {
          const target = c.type === 'undo' ? s.undoTarget : s.redoTarget
          if (target) notice(t(c.type === 'undo' ? 'studio.undone' : 'studio.redone') + studioText(target))
        }
        s.greyPair = s.fade = undefined
        refresh = true
        record = false
        break
      }
      case 'resolveImport':
        if (s.interruptedImport?.id !== c.id || (!c.discard && (s.batch || !s.interruptedImport.canResume))) return
        patch({ interruptedImport: undefined })
        if (c.discard) return notice(t('import.discarded'))
        return run({ type: 'import', paths: interrupted })
      case 'import': {
        if (s.frameLog && c.paths.some((path) => /\.(csv|tsv|txt|gpx)$/i.test(path)))
          return run({ type: 'frameLog', action: 'import', text: c.paths.length === 1 ? c.paths[0] : '' })
        action = title(c.rollID ? editTitles.importIntoRoll : editTitles.importFilm)
        if (!c.paths.length) return
        if (state.interruptedImport) throw Error(t('import.pending'))
        if (intake && !ready) throw Error(t('studio.importBusy'))
        if (/\.jnlroll$/i.test(c.paths[0])) return openPackage(c.paths[0])
        if (!checked && c.paths.some((path) => path.toLowerCase().includes('/dcim/'))) {
          const confirm = () => cardPrompt('confirm', ['48 MB', '240 GB'], 'card.where', [cardFolder], 'start', 'second',
            (start, second) => {
              if (!start && !second) return
              const paths = c.paths.map((path) => cardFolder + '/' + path.split('/').pop())
              const finish = () => {
                if (q.has('cardFail')) return notice(t('card.failed'))
                cardDestination = cardFolder
                const known = new Set(state.rolls.flatMap((r) => r.assets.map((a) => a.url)))
                const fresh = paths.filter((path) => !known.has(path))
                const detail = t('card.verified', paths.length, cardFolder)
                if (!fresh.length) return notice(t('studio.import', 0) + detail)
                run({ ...c, paths: fresh }, true, false, detail, true)
              }
              if (ready) finish()
              else readSlowly(paths, finish, 'card.verifying')
            })
          return cardPrompt('title', [String(c.paths.length)], 'card.detail', ['48 MB'], 'copy', 'reference',
            (copy, direct) => {
              if (direct) return run(c, true)
              if (!copy) return
              if (!cardDestination) return confirm()
              cardPrompt('reuse', [], 'studio.literal', ['D:/Studio'], 'continue', 'change',
                (reuse, change) => { if (reuse || change) confirm() })
            })
        }
        if (!checked) {
          const known = new Set(s.rolls.flatMap((r) => r.assets.map((a) => a.url)))
          // The fixture identifies a byte-for-byte copy without reading the local disk.
          const match = (path: string) => known.has(path) ? path
            : path === interrupted[0] && original && known.has(original) ? original : undefined
          const fresh = c.paths.filter((path) => !match(path))
          const count = c.paths.length - fresh.length
          const lost = s.rolls.flatMap((r) => r.assets).filter((x) => x.trashedAt && c.paths.includes(x.url))
          if (count) {
            promptReply = (include, alternative) => {
              if (alternative) {
                const n = { ...state }
                n.editHistory = remember(title(editTitles.restore))
                recover(n, new Set(lost.map((x) => x.id)))
                n.selectedSection = 'roll'
                n.selectedRollID = n.rolls.find((r) => r.assets.some((x) => x.id === lost[0].id))!.id
                n.selectedAssetID = lost[0].id
                n.selectedAssetIDs = [lost[0].id]
                publish(n, true)
                if (fresh.length) return run({ ...c, paths: fresh }, true, undefined, t('studio.restoredDuplicates', lost.length))
                return notice(t('studio.restored', lost.length))
              }
              const paths = include ? c.paths : fresh
              const detail = t(include ? 'studio.includingDuplicates' : 'studio.skippedDuplicates', count)
              if (!paths.length) return notice(t('studio.import', 0) + detail)
              run({ ...c, paths }, true, undefined, detail)
            }
            receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
              id: id(), title: [{ key: 'studio.duplicates', arguments: [String(count)] }],
              candidates: c.paths.flatMap((path) => {
                const other = match(path)
                return other ? [other === path ? path : path + '\n↔ ' + other] : []
              }),
              message: lost.length ? [{ key: 'studio.duplicatesInTrash', arguments: [String(lost.length)] }] : [],
              alternative: lost.length ? [{ key: 'studio.restoreDuplicates', arguments: [String(lost.length)] }] : undefined,
              accept: [{ key: 'studio.importAnyway', arguments: [] }], cancel: [{ key: 'studio.skipDuplicates', arguments: [] }], warning: false,
            } })
            return
          }
        }
        const parts = c.rollID ? [] : folders(c.paths)
        if (parts.length > 1 && split === undefined) {
          promptReply = (accepted, alternative) => {
            if (!accepted && !alternative) return
            run(c, true, !alternative, detail + (alternative ? '' : t('studio.intoRolls', parts.length)))
          }
          receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
            id: id(), title: [{ key: 'studio.folders', arguments: [String(parts.length), String(c.paths.length)] }], message: [],
            accept: [{ key: 'studio.rollPerFolder', arguments: [] }], alternative: [{ key: 'studio.singleRoll', arguments: [] }],
            cancel: [{ key: 'studio.cancel', arguments: [] }], warning: false,
          } })
          return
        }
        if (!ready) return readSlowly(c.paths, () => run(c, true, split ?? false, detail, true))
        const added = (split || parts.length === 1 ? parts : [['', c.paths] as const]).map(([folder, paths]) =>
          makeRoll(folder.split('/').pop() || t('imported', s.rolls.length + 1), 0, paths.length, paths as string[]))
        if (!c.rollID && defaultRig) {
          for (const [i, roll] of added.entries()) added[i] = useRig(roll, defaultRig)
          detail += t('rig.used', defaultRig.name)
        }
        const r = { ...added[0], assets: added.flatMap((x) => x.assets) }
        firstRoll = !s.rolls.length && added.length === 1 && !c.rollID
          ? { id: r.id, photos: r.assets.map((x) => x.id) } : undefined
        s.rolls = c.rollID
          ? s.rolls.map((item) =>
              item.id === c.rollID ? { ...item, assets: [...item.assets, ...r.assets.map((x) => treatedAs(x, filmKind(item)))] } : item,
            )
          : [...added, ...s.rolls]
        s.metadata = { ...s.metadata, ...metadata(r.assets) }
        s.density = { ...s.density, ...density(r.assets) }
        s.stripAnalyses = { ...s.stripAnalyses, ...strips(r.assets) }
        s.selectedRollID = c.rollID ?? r.id
        s.selectedSection = 'roll'
        s.searchText = ''
        s.libraryFilter = { minimumRating: 0, developmentState: 'any', favoritesOnly: false }
        choose([added[0].assets[0].id])
        const negatives = s.rolls.find((x) => x.id === c.rollID)?.isSlide ? [] : r.assets.filter((x) => !x.isConverted).map((x) => x.id)
        imported = negatives
        notice(t('studio.import', c.paths.length) + detail,
          !negatives.length ? undefined : added.length > 1 || c.rollID ? 'convertAll' : 'convertRoll')
        if (s.preferences.convertsImports && negatives.length) setTimeout(() => batch(undefined, negatives))
        refresh = true
        break
      }
      case 'failures': {
        if (c.action === 'close') return patch({ failures: undefined })
        const ids = left.map((x) => x.id)
        if (!ids.every((x) => s.filteredAssets.includes(x))) {
          s.selectedSection = 'allPhotos'
          Object.assign(s, browse(s))
        }
        choose(ids, ids[0])
        publish({ ...s, failures: c.action === 'open' ? { work: 'conversion', photos: left } : undefined })
        return c.action === 'retry' ? batch(undefined, ids) : undefined
      }
      case 'treatAsSlide':
      case 'treatAsNegative':
      case 'treatAsBlackAndWhite': {
        const kind = c.type === 'treatAsSlide' ? 'slide' : c.type === 'treatAsNegative' ? 'negative' : 'blackAndWhite',
          items = s.rolls.flatMap((r) => r.assets).filter((x) => selected.has(x.id) && filmKind(x) !== kind && (kind === 'slide' || !x.retouchedFrom))
        const free = items.filter((x) => !held(s, x.id, true))
        if (!items.length || s.selectedSection === 'trash') return
        if (!free.length) return refuse(items[0].id)
        treat(free, kind)
        const left = leftLocked(s, items.map((x) => x.id), true)
        notice((items.length === 1 ? t(`studio.${kind}One`) : t(`studio.${kind}Count`, free.length)) + left, left ? 'locked' : undefined)
        break
      }
      case 'convert':
      case 'reanalyze':
        if (selected.size > 1) {
          const items = s.rolls.flatMap((r) => r.assets).filter((x) => selected.has(x.id)),
            done = items.filter((x) => x.isConverted)
          if (c.type === 'convert' && items.some((x) => !developed(x) && !s.missingOriginals.includes(x.id)))
            return batch(undefined, s.selectedAssetIDs, undefined, done.length ? t('studio.skippedConverted', done.length) : '')
          if (c.type === 'convert') return notice(t(done.length ? 'studio.allConverted' : 'noWork'), done.length ? 'reanalyze' : undefined)
          change(() => ({ filmAnalysis: analysis() }), new Set(done.map((x) => x.id)))
          notice(t('studio.converted', done.length))
          break
        }
        if (a?.isSlide || held(s, focus)) return
        if (firstRoll && offered?.startsWith('convert')) notice('')
        s.degraded = { ...s.degraded }
        delete s.degraded[focus!]
        change((item) => ({ isConverted: true, isEdited: true, filmAnalysis: analysis(), adjustments: balanced(item, roll!, s.preferences) }), current)
        refresh = true
        break
      case 'autoBalance':
      case 'rollHeadroom': {
        const white = c.type === 'autoBalance',
          all = s.rolls.flatMap((r) => r.assets.map((x) => ({ x, r }))).filter(({ x }) => selected.has(x.id) && balanceable(x)),
          photos = all.filter(({ x }) => !white || !x.isBlackAndWhite)
        if (!photos.length || held(s, focus)) return
        if (white ? photos.every(({ x }) => x.adjustments.neutralWhiteBalance?.isAutomatic) : photos.every(({ x }) => x.adjustments.densityCalibration?.whiteHeadroom === 1.2))
          return notice(t(white ? 'studio.balanceSame' : 'studio.headroomEven'))
        const rolls = new Map(photos.map(({ x, r }) => [x.id, r]))
        change((item) => ({ isEdited: true, adjustments: white
          ? balanced({ ...item, adjustments: { ...item.adjustments, neutralWhiteBalance: undefined } }, rolls.get(item.id)!, { ...s.preferences, balancesColour: true, keepsQuietScenes: false })
          : { ...item.adjustments, densityCalibration: { ...item.adjustments.densityCalibration, whiteHeadroom: 1.2, isHeadroomAutomatic: undefined } },
        }), new Set(rolls.keys()))
        notice(t(white ? 'studio.balanced' : 'studio.headroomTaken', photos.length) + (all.length > photos.length ? t('studio.skippedBlackAndWhite', all.length - photos.length) : ''))
        break
      }
      case 'reset':
        if (selected.size > 1) action = [{ key: editTitles.resetMany, arguments: [String(selected.size)] }]
        change((item) => {
          const policy = s.rolls.find((r) => r.assets.includes(item))?.rawOrientationPolicy
          const rotation =
            policy === 'ignore'
              ? 0
              : ({ 6: 1, 3: 2, 8: 3 } as Record<number, number>)[item.rawEXIFOrientation ?? 1]
          const copies = s.rolls.some((r) => r.assets.includes(item) && family(r.assets, item).length > 1)
          return {
            adjustments: {
              ...defaults, ...(item.isSlide ? neutralTones : {}), ...(item.isBlackAndWhite && { monochrome: startingMonochrome }), geometryOrder: 'scanFirst' as const,
              ...(copies ? framing(item) : rotation ? { rotationQuarterTurns: rotation } : {}),
            },
            filmAnalysis: undefined,
            isEdited: false,
            isConverted: false,
          }
        })
        s.activeDevelopmentPresetID = undefined
        refresh = true
        break
      case 'adjust': {
        const field = Object.keys(c.values)[0] ?? c.clear?.[0]
        const control = controls.find(({ id }) => id === field || (field === 'preserveSprockets' && id === 'sprockets'))
        const source = (editTitles as Record<string, string>)[field]
        if (source || control) action = title(source ?? control!.title)
        if (c.clear?.includes('colorGrading')) action = title(editTitles.clearGrading)
        if (c.clear?.includes('colorLookID')) action = title(editTitles.removeLook)
        if (c.values.densityCalibration) action = title(c.values.densityCalibration.whiteHeadroom !== undefined ? 'inspector.whiteHeadroom' : 'inspector.chartStrength')
        if (c.values.linkDevelopment !== undefined) return patch({ linkDevelopment: c.values.linkDevelopment })
        const amount = c.values.presetAmount
        if (amount !== undefined && blend) {
          const { before, preset } = blend
          const originals = new Map(before.flatMap((r) => r.assets.map((item) => [item.id, item])))
          change((item) => {
            const start = originals.get(item.id)!
            if (!amount) return { adjustments: start.adjustments, isConverted: start.isConverted, isEdited: start.isEdited }
            const d = keepingKind(start, applyingPreset(start.adjustments, preset))
            for (const key of ['exposure', 'contrast', 'highlights', 'shadows', 'whites', 'blacks', 'temperature', 'tint', 'gamma', 'saturation'] as const) {
              const v = start.adjustments[key]
              const [min, max] = key === 'gamma' ? [0.4, 2] : key === 'saturation' ? [-1, 1] : ranges[key]
              d[key] = clamp(v + (d[key] - v) * amount / 100, min, max)
            }
            for (const key of ['highlightRollOff', 'shadowRollOff'] as const) {
              const v = start.adjustments[key] ?? 0
              d[key] = clamp(v + ((d[key] ?? 0) - v) * amount / 100) || undefined
            }
            return { adjustments: d, isConverted: !item.isSlide, isEdited: true }
          })
          s.presetAmount = amount
          break
        }
        const values = { ...c.values, ...Object.fromEntries((c.clear ?? []).map((key) => [key, undefined])) }
        if (c.values.densityCalibration)
          values.densityCalibration = { ...a?.adjustments.densityCalibration, ...c.values.densityCalibration }
        const linked = s.linkDevelopment && Object.keys(values).every((k) =>
          !['localAdjustments', 'neutralWhiteBalance', 'densityCalibration', 'straightenDegrees', 'keystoneHorizontal',
            'keystoneVertical', 'crop', 'preserveSprockets'].includes(k))
        edit(() => values, linked ? selected : new Set([c.id]))
        refresh = !a?.isEdited
        break
      }
      case 'burnEdges': {
        const targets = new Set([...selected].filter((x) => {
          const item = s.rolls.flatMap((r) => r.assets).find((y) => y.id === x)
          return item && developed(item) && (item.adjustments.localAdjustments?.length ?? 0) < maskLimit
        }))
        change((x) => ({
          isEdited: true,
          adjustments: { ...x.adjustments, localAdjustments: [...(x.adjustments.localAdjustments ?? []), edges(x, x.id === focus && c.id ? c.id : id())] },
        }), targets)
        notice(t('studio.edgesBurned'))
        refresh = true
        break
      }
      case 'printMap': {
        const settings = c.settings ? { ...c.settings, seconds: Math.round(clamp(c.settings.seconds, 1, 600) * 10) / 10 } : s.printMapSettings,
          photo = s.rolls.flatMap((r) => r.assets).find((x) => x.id === (s.printMap?.assetID ?? focus))
        if (!photo) return
        const lines = mapLines(photo, settings.seconds)
        if (c.action === 'open') return patch({ printMap: { assetID: photo.id, lines, revision: 0, isBusy: false } })
        if (c.action === 'close') return patch({ printMap: undefined })
        if (!s.printMap) return
        const page = c.settings ? { ...s.printMap, lines, revision: s.printMap.revision + 1, file: undefined } : s.printMap
        if (c.action === 'edit') return patch({ printMapSettings: settings, printMap: page })
        if (c.action === 'reveal') return notice(t('mockPath', page.file ?? ''))
        const file = t('printmap.file', photo.filename.replace(/\.[^.]+$/, '')) + '.' + settings.format
        patch({ printMapSettings: settings, printMap: { ...page, file: 'D:/Exports/' + file } })
        return notice(t('studio.printMapSaved', file))
      }
      case 'testStrip': {
        action = title('testStrip.title')
        if (!a) return
        if (c.action === 'open') return s.testStrip ? undefined : patch({ testStrip: openStrip(a.id, a.adjustments) })
        if (!s.testStrip) return
        if (c.action === 'close') return patch({ testStrip: undefined })
        if (c.action !== 'finish') return patch({ testStrip: changeStrip(s.testStrip, a.adjustments, c) })
        const values = s.testStrip.values
        s.testStrip = undefined
        if (JSON.stringify(values) === JSON.stringify(valuesOf(a.adjustments))) return patch({ testStrip: undefined })
        // Only what the strip changed reaches the linked photos.
        const changed = Object.fromEntries(Object.entries(values).filter(([k, v]) => v !== a.adjustments[k as 'tint']))
        edit(() => changed, s.linkDevelopment ? selected : current)
        break
      }
      case 'printerKeys':
        return patch({ printer: s.printer ? undefined : { isAtLimit: false, count: 0 } })
      case 'fineTune': {
        action = title('inspector.' + c.control)
        if (!a) return
        const [min, max] = ranges[c.control],
          was = shownValue(c.control, a.adjustments[c.control]),
          value = +clamp(was + (fineTuneSteps[c.control] / (c.fine ? 3 : 1)) * (c.up ? 1 : -1), min, max).toFixed(6)
        if (s.printer) s.printer = { changed: c.control, isAtLimit: value === was, count: s.printer.count + 1 }
        else notice(value === was ? t(c.up ? 'studio.atMaximum' : 'studio.atMinimum', t('inspector.' + c.control))
          : t('studio.fineTuned', t('inspector.' + c.control), String(value)))
        if (value === was) return s.printer && patch({ printer: s.printer })
        edit(() => ({ [c.control]: shownValue(c.control, value) }), s.linkDevelopment ? selected : current)
        break
      }
      case 'speedEdit': {
        action = title('inspector.' + c.control)
        const { control, group } = c, ids = [...selected].sort().join()
        if (!a || s.protection || s.selectedSection === 'trash') return
        const free = s.rolls.flatMap((r) => r.assets).filter((x) => selected.has(x.id) && !held(s, x.id)),
          developedPhotos = free.filter((x) => developed(x)),
          photos = developedPhotos.filter((x) => control !== 'saturation' || !x.adjustments.monochrome?.isEnabled)
        if (developedPhotos.length !== free.length)
          notice(t('studio.convertFirst'))
        if (free.length && !photos.length) return notice(t('studio.speedEditMono'))
        if (pressed?.group !== group || pressed.control !== control || pressed.ids !== ids)
          pressed = { group, control, ids, offset: 0, starts: new Map(photos.map((x) => [x.id, shownValue(control, x.adjustments[control])])) }
        const { starts } = pressed, [min, max] = ranges[control],
          // The last digit the slider shows.
          grain = control === 'temperature' ? 10 : control === 'tint' ? 1 : 0.01,
          targets = starts.size ? new Set(starts.keys()) : selected
        pressed.offset = clamp(pressed.offset + (c.by ?? 0), Math.min(0, min - Math.max(...starts.values())), Math.max(0, max - Math.min(...starts.values())))
        const offset = Math.round(pressed.offset / grain) * grain
        const next = (x: FilmAsset) => c.reset ? { ...defaults, ...(x.isSlide ? neutralTones : {}) }[control]
          : shownValue(control, +clamp(starts.get(x.id)! + offset, min, max).toFixed(6))
        if (c.reset) pressed = undefined
        if (starts.size && photos.every((x) => next(x) === x.adjustments[control])) return
        edit((_, x) => ({ [control]: next(x) }), targets)
        break
      }
      case 'aperture': {
        if (!c.edge && !c.handle) action = title('command.automaticAperture')
        if (!a) return
        const { pixelWidth: width, pixelHeight: height } = s.metadata[a.id],
          now = around(pictureOf(a, { width, height }, 'whole').frame),
          { x, y } = c.start ?? now,
          r = c.start ? { x, y, right: x + c.start.width, bottom: y + c.start.height } : { x, y, right: x + now.width, bottom: y + now.height },
          grip = c.handle?.toLowerCase() ?? ''
        if (c.edge) Object.assign(r, { left: { x: c.value }, top: { y: c.value }, right: { right: 1 - c.value! }, bottom: { bottom: 1 - c.value! } }[c.edge])
        if (grip.includes('left')) r.x = clamp(r.x + c.dx!, 0, r.right - 0.06)
        if (grip.includes('right')) r.right = clamp(r.right + c.dx!, r.x + 0.06)
        if (grip.includes('top')) r.y = clamp(r.y + c.dy!, 0, r.bottom - 0.06)
        if (grip.includes('bottom')) r.bottom = clamp(r.bottom + c.dy!, r.y + 0.06)
        const drawn = c.handle || c.edge
          ? drawnFrame(a, { width, height }, c.start ?? now, { x: r.x, y: r.y, width: r.right - r.x, height: r.bottom - r.y })
          : { manualAperture: undefined, manualApertureLevel: undefined }
        change((item) => ({ filmAnalysis: { ...(item.filmAnalysis ?? analysis()), ...drawn } }), current)
        break
      }
      case 'rotateLeft':
      case 'rotateRight':
        edit((d) => ({
          rotationQuarterTurns: ((d.rotationQuarterTurns ?? 0) + (c.type === 'rotateRight' ? 1 : 3)) % 4,
        }), one(s, selected))
        break
      case 'flip':
        edit((d) => ({ isHorizontallyFlipped: !d.isHorizontallyFlipped }), one(s, selected))
        break
      case 'virtualCopy': {
        if (!a || s.batch || s.selectedSection === 'trash') return
        const created: string[] = []
        s.metadata = { ...s.metadata }
        s.density = { ...s.density }
        for (const source of one(s, selected)) {
          const r = s.rolls.find((r) => r.assets.some((x) => x.id === source))!,
            original = r.assets.find((x) => x.id === source)!,
            key = id(),
            members = family(r.assets, original),
            copyIndex = Math.max(0, ...members.map((x) => x.copyIndex ?? 0)) + 1,
            master = members.find((x) => !x.copyOf) ?? original
          const copy: FilmAsset = {
            ...original, id: key, copyIndex, copyOf: original.copyOf ?? original.id, isLocked: undefined, snapshots: undefined,
            filename: master.filename.replace(/(\.[^.]+)$/, '-' + t('version.suffix') + copyIndex + '$1'),
          }
          const last = r.assets.findLastIndex((x) => members.includes(x))
          s.rolls = s.rolls.map((x) => (x === r ? { ...r, assets: r.assets.toSpliced(last + 1, 0, copy) } : x))
          s.metadata[key] = s.metadata[source]
          s.density[key] = s.density[source]
          created.push(key)
          const own = openAlbum(s)
          if (own) s.photoAlbums = withPhotos(s, own.id, (all) => all.flatMap((x) => (x === source ? [x, key] : [x])))
        }
        choose(created, created[0])
        refresh = true
        notice(created.length === 1
          ? t('studio.virtualCopy', s.rolls.flatMap((r) => r.assets).find((x) => x.id === created[0])!.filename)
          : t('studio.virtualCopies', created.length))
        break
      }
      case 'restoreRoll': {
        const back = s.rolls.filter((r) => r.removedAt && r.assets.some((x) => selected.has(x.id))),
          photos = back.flatMap((r) => r.assets.filter((x) => x.trashedAt === r.removedAt))
        if (!back.length) return
        recover(s, new Set(photos.map((x) => x.id)))
        choose([])
        notice(back.length === 1 ? t('studio.restoredRoll', back[0].name, photos.length) : t('studio.restoredRolls', back.length, photos.length))
        refresh = true
        break
      }
      case 'trash':
      case 'restore': {
        const moment = now(), back = s.rolls.filter((r) => r.removedAt && r.assets.some((x) => selected.has(x.id)))
        if (c.type === 'trash') change(() => ({ trashedAt: moment }))
        else {
          recover(s, selected)
          notice(t('studio.restored', selected.size) + (!back.length ? '' : back.length === 1 ? t('studio.rollBack', back[0].name) : t('studio.rollsBack', back.length)))
        }
        if (s.lightbox) {
          const ids = lightboxPhotos(state),
            index = ids.indexOf(focus!),
            next = ids[index + 1] ?? ids[index - 1]
          choose(next ? [next] : [])
        } else choose([])
        refresh = true
        break
      }
      case 'empty': {
        const gone = s.rolls.filter((r) => r.removedAt).length
        notice(gone ? t('studio.emptiedRolls', gone) : t('studio.emptied'))
        s.rolls = s.rolls.filter((r) => !r.removedAt).map((r) => ({ ...r, assets: r.assets.filter((a) => !a.trashedAt) }))
        refresh = true
        break
      }
      case 'batch':
        return batch(c.rollID)
      case 'cancelImport':
        if (!intake) {
          promptReply = undefined
          return notice(t('studio.importCancelled'))
        }
        intake = { ...intake, isCancelling: true }
        return receive({ v: 1, kind: 'event', event: 'studio.importing', payload: { progress: intake } })
      case 'cancelBatch':
        if (s.batch) patch({ batch: { ...s.batch, isCancelling: true } })
        return
      case 'processing': {
        action = title('processing.edit')
        const r = s.rolls.find((item) => item.id === c.rollID)!
        if (s.batch || s.selectedSection === 'trash' || ['locked', 'readonly', 'damaged'].includes(s.protection ?? '')) return
        let processing = r.processing
        if (c.action === 'repeat') {
          const known = film.source(s.rolls, r.id)
          if (!known) return
          processing = film.filled(processing, known.processing!)
          notice(t('processing.repeated', known.name))
        } else {
          const value = film.read(c.field!, c.text ?? '')
          if (value === undefined) return notice(t('processing.unreadable.' + c.field, c.text!))
          processing = film.set(processing, c.field!, value)
          notice(t('processing.saved'))
        }
        s.rolls = s.rolls.map((item) => (item === r ? { ...r, processing } : item))
        refresh = true
        break
      }
      case 'rollArchive': {
        action = title('studio.editRollArchive')
        const r = s.rolls.find((item) => item.id === c.rollID)
        if (!r || s.batch || s.selectedSection === 'trash' ||
            ['locked', 'readonly', 'damaged'].includes(s.protection ?? '')) return
        const { equipment, notes, minISO, maxISO } = archiveLimits
        const clean = (value: string | undefined, limit: number) =>
          value && prefix(value.replace(/[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]/gu, '').trim(), limit).trim() || undefined
        const next = { ...r }
        if (!c.field || c.field === 'filmCamera') next.filmCamera = clean(c.filmCamera, equipment)
        if (!c.field || c.field === 'filmLens') next.filmLens = clean(c.filmLens, equipment)
        if (!c.field || c.field === 'rollNotes') next.rollNotes = clean(c.rollNotes, notes)
        if (!c.field || c.field === 'ratedISO')
          next.ratedISO = c.ratedISO && c.ratedISO >= minISO && c.ratedISO <= maxISO ? c.ratedISO : undefined
        if (r.filmCamera === next.filmCamera && r.filmLens === next.filmLens &&
            r.ratedISO === next.ratedISO && r.rollNotes === next.rollNotes) return
        s.rolls = s.rolls.map((item) => (item === r ? next : item))
        notice(t('studio.rollArchive'))
        refresh = true
        break
      }
      case 'libraryCheck': {
        const updates = check(c)
        if (!updates) return
        action = title('check.' + c.change)
        Object.assign(s, updates)
        break
      }
      case 'archive': {
        if (c.action === 'stop') return patch({ archive: { busy: false, pending: false, sameVolume: false, overdue: false } })
        if (c.action === 'cancel') return patch({ archive: { ...s.archive, busy: false, pending: false } })
        if (c.action === 'restore') {
          if (!checked) {
            promptReply = (accepted) => { if (accepted) run(c, true) }
            receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
              id: id(), title: [{ key: 'archive.confirm', arguments: ['JNL 2026-12-24 101525 A42112BD'] }],
              message: [{ key: 'archive.detail', arguments: [] }], accept: [{ key: 'archive.accept', arguments: [] }],
              cancel: [{ key: 'studio.cancel', arguments: [] }], warning: true,
            } })
            return
          }
          return patch({ archive: { ...s.archive, pending: true } })
        }
        return patch({ archive: { ...s.archive, last: now(), folder: 'E:\\Backups\\Film' } })
      }
      case 'findOriginals': {
        const ids = new Set(s.missingOriginals)
        const rolls = s.rolls.filter((r) => !r.removedAt && r.assets.some((x) => ids.has(x.id)))
        if (!checked) {
          promptReply = (accepted) => { if (accepted) run(c, true) }
          receive({ v: 1, kind: 'event', event: 'studio.prompt', payload: {
            id: id(), title: [{ key: 'studio.located', arguments: [String(rolls.length), String(ids.size)] }],
            message: [{ key: 'studio.locationsOnly', arguments: [] }], accept: [{ key: 'studio.linkTogether', arguments: [] }],
            cancel: [{ key: 'studio.cancel', arguments: [] }], warning: false,
          } })
          return
        }
        change((x) => ({ url: 'file:///New/' + x.filename }), ids)
        s.missingOriginals = []
        notice(t('studio.linked', ids.size, 0, 0))
        break
      }
      case 'roll': {
        const r = s.rolls.find((item) => item.id === c.id)!
        const result: FilmRoll = { ...r }
        if (c.action === 'package') return packageRoll(r)
        switch (c.action) {
          case 'remove':
            {
              const active = s.rolls.filter((x) => !x.removedAt), place = active.indexOf(r), moment = now(),
                next = active[place + 1] ?? active[place - 1], open = s.selectedSection === 'roll' && s.selectedRollID === r.id
              if (r.assets.length) {
                result.removedAt = moment
                result.assets = r.assets.map((x) => (x.trashedAt ? x : { ...x, trashedAt: moment }))
              } else s.rolls = s.rolls.filter((x) => x !== r)
              if (s.selectedRollID === r.id) s.selectedRollID = next?.id
              if (open) choose(next ? next.assets.filter((x) => !x.trashedAt).slice(0, 1).map((x) => x.id) : [])
              action = title(editTitles.removeRoll, r.name)
              removal = undo.length + 1
              notice(r.assets.length ? t('studio.removedRoll', r.name) : t('studio.removedEmptyRoll', r.name), 'undo')
            }
            break
          case 'rename':
            result.name = c.value!
            action = title('studio.renameRoll', result.name)
            break
          case 'camera':
          case 'ignore': {
            action = title(editTitles.rawPolicy)
            if (r.rawOrientationPolicy !== c.action) {
              const sign = c.action === 'ignore' ? -1 : 1
              result.assets = r.assets.map((a) => {
                const turns = ({ 6: 1, 3: 2, 8: 3 } as Record<number, number>)[a.rawEXIFOrientation ?? 1]
                return turns
                  ? {
                      ...a,
                      adjustments: {
                        ...a.adjustments,
                        rotationQuarterTurns:
                          ((a.adjustments.rotationQuarterTurns ?? 0) + 4 + turns * sign) % 4,
                      },
                    }
                  : a
              })
            }
            result.rawOrientationPolicy = c.action
            break
          }
          case 'stock':
            action = title(editTitles.filmStock)
            result.filmStock = c.value!
            break
          case 'relink':
            action = title(editTitles.findOriginals)
            result.sourceFolder = c.value
            result.assets = r.assets.map((item) => ({ ...item, url: c.value + '/' + item.filename }))
            s.missingOriginals = s.missingOriginals.filter((key) => !r.assets.some((item) => item.id === key))
            notice(t('linked', r.name))
            break
          case 'clear':
            action = title(editTitles.clearFlat)
            result.flatFieldProfile = undefined
            break
          case 'slide':
          case 'negative':
          case 'blackAndWhite': {
            action = title(c.action === 'slide' ? 'command.treatAsSlide' : c.action === 'negative' ? 'command.treatAsNegative' : 'command.treatAsBlackAndWhite')
            const kind = c.action
            result.isSlide = kind === 'slide' || undefined
            result.isBlackAndWhite = kind === 'blackAndWhite' || undefined
            const left = leftLocked(s, r.assets.filter((x) => filmKind(x) !== kind).map((x) => x.id), true)
            result.assets = r.assets.map((x) => (held(s, x.id, true) ? x : treatedAs(x, kind)))
            notice(t(`studio.${kind}Roll`, r.name) + left, left ? 'locked' : undefined)
            break
          }
          case 'enable':
          case 'disable':
            action = title(c.action === 'disable' ? editTitles.disableFlat : editTitles.enableFlat)
            result.flatFieldProfile = { ...r.flatFieldProfile!, isEnabled: c.action === 'enable' }
            break
          case 'flat':
            action = title(editTitles.flat)
            s.lightCheck = mockLighting(c.value!)
            result.flatFieldProfile = {
              version: 1,
              id: id(),
              renderRevision: id(),
              domain: 'linearSRGBPostDecodeV1',
              decodeClass: 'renderedImageLinearV1',
              sourceFilename: c.value!,
              sourcePixelWidth: 5400,
              sourcePixelHeight: 3600,
              gridWidth: 32,
              gridHeight: 24,
              log2GainData: '',
              diagnostics: {
                centerReference: rgb(0.7, 0.7, 0.7),
                maximumCompensationEV: 0.47,
                residualTextureEV: 0.01,
                validPixelFraction: 0.99,
                clippedPixelFraction: 0,
              },
              isEnabled: true,
              createdAt: now(),
            }
            break
        }
        s.rolls = s.rolls.map((item) => (item === r ? result : item))
        refresh = true
        break
      }
      case 'recommend': {
        const film = s.filmStocks.find((x) => x.name === roll!.filmStock)
        const n = film?.isBuiltIn ? stocks.indexOf(film.name) : film?.family === 'blackAndWhiteNegative' ? 15 : 14
        const [temperature, tint, contrast, highlights] = [
          [220, 5, 0.06, -0.18],
          [120, 7, -0.02, -0.28],
          [180, 8, 0.01, -0.24],
          [260, 5, 0.09, -0.14],
          [120, 3, 0.13, -0.16],
          [-80, -2, 0.04, -0.17],
          [-100, -3, 0.12, -0.15],
          [-420, 6, 0.1, -0.22],
          ...Array.from({ length: 4 }, () => [0, 0, 0.04, -0.18]),
          [0, 0, 0.07, -0.2],
          [0, 0, 0.18, -0.12],
          [0, 0, 0.04, -0.18],
          [0, 0, 0.08, -0.18],
        ][n]
        edit(
          () => ({ temperature: 0 - temperature, tint: 0 - tint, contrast, highlights, saturation: [12, 13, 15].includes(n) ? -1 : 0 }),
          selected,
          true,
        )
        break
      }
      case 'sample': {
        action = title(c.mode === 'neutralWhiteBalance' ? editTitles.sampleWhite : c.mode === 'colorChecker'
          ? editTitles.colorChecker : c.mode === 'densityFilmBase' ? editTitles.densityFilmBase : editTitles.maximumDensity)
        const point = c.points[0],
          sample = {
            point,
            linearRGB: rgb(0.65 + point.x * 0.15, 0.36 + point.y * 0.1, 0.22),
            sampledAt: now(),
            sourceAssetID: focus,
            sourceFlatFieldRevision: roll?.flatFieldProfile?.isEnabled
              ? roll.flatFieldProfile.renderRevision
              : undefined,
          }
        if (c.mode === 'neutralWhiteBalance')
          edit(
            () => ({
              neutralWhiteBalance: {
                point,
                gains: rgb(0.95 + point.x * 0.15, 1, 0.96 + point.y * 0.2),
                strength: 1,
                sampledColor: sample.linearRGB,
                sampleRadius: 0.01,
                sourceFlatFieldRevision: sample.sourceFlatFieldRevision,
              },
            }),
            current,
          )
        else if (c.mode === 'colorChecker') {
          const [p, b, d, e] = c.points
          if (Math.abs((b.x - p.x) * (e.y - p.y) - (e.x - p.x) * (b.y - p.y)) < 0.01 || !d)
            throw Error(t('invalidChart'))
          edit(
            (v) => ({
              negativeConversionMethod: 'densityV1',
              densityCalibration: {
                ...v.densityCalibration,
                crosstalkStrength: 1,
                channelSlope: rgb(1.05, 1, 0.94),
                crosstalkMatrix: { row0: rgb(1.1, -0.1, 0), row1: rgb(0, 1, 0), row2: rgb(-0.04, 0, 1.04) },
                colorChart: {
                  meanDeltaE: 2.4,
                  maxDeltaE: 4.2,
                  uncalibratedMeanDeltaE: 7.8,
                  fittedAt: now(),
                  sourceAssetID: focus,
                },
              },
            }),
            current,
          )
        } else
          edit(
            (v) => ({
              densityCalibration: {
                ...v.densityCalibration,
                ...(c.mode === 'densityFilmBase'
                  ? { filmBase: sample }
                  : { maximumDensity: { ...sample, linearRGB: rgb(0.01 + point.x * 0.02, 0.01, 0.006) } }),
              },
            }),
            current,
          )
        break
      }
      case 'syncChart':
      case 'syncDensity': {
        const { filmBase, maximumDensity, ...chart } =
          paste(defaults, a!.adjustments).densityCalibration ?? {}
        edit(
          (v) => ({
            negativeConversionMethod: 'densityV1',
            densityCalibration: {
              ...v.densityCalibration,
              ...(c.type === 'syncChart' ? chart : { filmBase, maximumDensity }),
            },
          }),
          new Set(roll!.assets.filter((item) => item.id !== focus && !item.trashedAt).map((item) => item.id)),
        )
        notice(t('synced', roll!.name))
        break
      }
      case 'level': {
        action = title(editTitles.straightenDegrees)
        const angle = (Math.atan2(-c.dy, c.dx) * 180) / Math.PI
        edit((d) => ({ straightenDegrees: (d.straightenDegrees ?? 0) + angle - Math.round(angle / 90) * 90 }), current)
        break
      }
      case 'heal': {
        if (c.action === 'add') action = title((c.spot?.points.length ?? 0) > 1 ? editTitles.addStroke : editTitles.addSpot)
        if (c.action === 'clear') action = title(editTitles.clearDust)
        if (c.action === 'remove') action = title('heal.delete')
        if (c.action === 'accept' || c.action === 'discard') action = title(c.action === 'accept' ? editTitles.applyDust : editTitles.discardDust)
        if (c.action === 'removeDetected') action = title('heal.automatic')
        if (c.action === 'repick' || c.action === 'source') action = title('heal.source')
        if (c.action === 'move') action = title('canvas.spot')
        if (c.action === 'properties') {
          const field = Object.keys(c.values ?? {})[0]
          action = title('heal.' + (field === 'isEnabled' ? 'enable' : field === 'mode' ? 'method' : field))
        }
        const before = a?.adjustments.healSpots ?? []
        const spots = before.flatMap((h) => {
          if (c.action === 'clear' || (c.action === 'removeDetected' && h.origin !== 'manual')) return []
          if (h.isPendingReview && c.action === 'discard') return []
          if (h.isPendingReview && c.action === 'accept') return [{ ...h, isPendingReview: false, isEnabled: true }]
          if (c.id !== h.id) return [h]
          if (c.action === 'remove') return []
          if (c.action === 'properties') {
            const next = { ...h, ...c.values }
            if (c.values?.isEnabled !== undefined) next.isPendingReview = false
            return [next]
          }
          if (c.action === 'repick') return [{ ...h, source: spot(h.points, h.radius, h.mode).source, isSourceManual: false }]
          if (c.action === 'source' && c.point) return [{ ...h, source: c.point, isSourceManual: true }]
          if (c.action !== 'move' || !c.point) return [h]
          const dx = c.point.x - h.points[0].x, dy = c.point.y - h.points[0].y
          const shift = (p: typeof h.source) => ({ x: p.x + dx, y: p.y + dy })
          return [{ ...h, source: shift(h.source), points: h.points.map(shift) }]
        })
        if (c.action === 'add' && c.spot) spots.push(c.spot)
        edit(() => ({ healSpots: spots }), current)
        break
      }
      case 'detect': {
        const batchIDs = s.selectedAssetIDs.length > 1 ? s.selectedAssetIDs : []
        if (batchIDs.length > 1) {
          if (s.batch) return
          const waiting = [...batchIDs]
          patch({ batch: { kind: 'dust', total: waiting.length, completed: 0, failed: 0, currentFilename: '', isCancelling: false, waiting } })
          let completed = 0
          const run = () => {
            const id = waiting.shift()
            if (!id || state.batch?.isCancelling) {
              patch({ batch: undefined })
              notice(t('studio.dustBatchCancelled', completed, completed * (4 + Math.round(c.sensitivity * 16))))
              return
            }
            const item = state.rolls.flatMap((r) => r.assets).find((photo) => photo.id === id)
            const points = Array.from({ length: Math.round(4 + c.sensitivity * 16) }, (_, i): HealSpotResult => ({
              ...spot([{ x: 0.15 + ((i * 31) % 71) / 100, y: 0.22 + ((i * 19) % 56) / 100 }], 0.01, 'heal'),
              origin: 'automatic', isEnabled: false, isPendingReview: true,
            }))
            if (item) edit((d) => ({ healSpots: [...(d.healSpots ?? []), ...points] }), new Set([item.id]))
            completed++
            patch({ batch: { ...state.batch!, completed, waiting: [...waiting], currentFilename: item?.filename ?? '' } })
            setTimeout(run, Number(q.get('batch')) || 100)
          }
          setTimeout(run, Number(q.get('batch')) || 100)
          break
        }
        const ir = s.metadata[focus!].mayHaveInfraredChannel && !roll?.filmStock.includes('HP5')
        if (!ir && s.metadata[focus!].mayHaveInfraredChannel) notice(t('irRejected'))
        const points = Array.from(
          { length: Math.round(4 + c.sensitivity * 16) },
          (_, i): HealSpotResult => ({
            ...spot([{ x: 0.15 + ((i * 31) % 71) / 100, y: 0.22 + ((i * 19) % 56) / 100 }], 0.01, 'heal'),
            origin: ir ? 'infrared' : 'automatic',
            isEnabled: ir,
            isPendingReview: !ir,
          }),
        )
        if (!ir) {
          const path = Array.from({ length: 16 }, (_, i) => ({ x: 0.33 + i * 0.02, y: 0.62 + 0.03 * Math.sin(i / 3) }))
          points.push({ ...spot(path, 0.004, 'heal'), origin: 'automatic', isEnabled: false, isPendingReview: true })
        }
        edit(
          (d) => ({ healSpots: [...(d.healSpots ?? []).filter((p) => p.origin === 'manual'), ...points] }),
          current,
        )
        break
      }
      case 'preset': {
        action = title(c.action === 'apply' ? 'command.applyPreset' : 'preset.' + c.action)
        const preset = s.developmentPresets.find((p) => p.id === c.id)
        if (preset && !preset.isBuiltIn) action = title(action[0].key, c.name ?? preset.name)
        if (c.action === 'apply' && preset) {
          blend = { before: s.rolls, preset: preset.adjustments }
          s.presetAmount = 100
          edit((d, x) => keepingKind(x, applyingPreset(d, preset.adjustments)), selected, true)
          s.activeDevelopmentPresetID = c.id
        }
        if (c.action === 'save' || c.action === 'import') {
          const imported = c.action === 'import'
          const item = {
            version: 1,
            id: id(),
            name: c.paths?.[0] ?? c.name!,
            summary: t('custom'),
            adjustments: imported ? { ...defaults, contrast: 0.19 } : paste(defaults, a!.adjustments),
            createdAt: now(),
            updatedAt: now(),
            isBuiltIn: false,
          }
          s.developmentPresets = [...s.developmentPresets, item]
          if (!imported) s.activeDevelopmentPresetID = item.id
        }
        if (c.action === 'delete') {
          s.developmentPresets = s.developmentPresets.filter((p) => p !== preset)
          s.activeDevelopmentPresetID = undefined
        }
        if (c.action === 'rename' || c.action === 'update')
          s.developmentPresets = s.developmentPresets.map((p) =>
            p === preset
              ? {
                  ...p,
                  updatedAt: now(),
                  name: c.name ?? p.name,
                  adjustments: c.action === 'update' ? paste(defaults, a!.adjustments) : p.adjustments,
                }
              : p,
          )
        if (c.action === 'export' && preset) {
          const link = document.createElement('a')
          link.download = preset.name + '.json'
          link.href = URL.createObjectURL(
            new Blob([JSON.stringify({ schemaVersion: 1, presets: [preset] })], { type: 'application/json' }),
          )
          link.click()
          setTimeout(() => URL.revokeObjectURL(link.href), 500)
          return
        }
        break
      }
      case 'snapshot': {
        const list = a?.snapshots ?? [],
          item = list.find((x) => x.id === c.id)
        if (!a || (c.action !== 'save' && !item)) return
        const state = {
          adjustments: { ...a.adjustments, healSpots: a.adjustments.healSpots?.filter((h) => !h.isPendingReview) },
          isConverted: a.isConverted,
          isSlide: a.isSlide,
          isBlackAndWhite: a.isBlackAndWhite,
          manualAperture: a.filmAnalysis?.manualAperture,
        }
        if (!state.adjustments.healSpots?.length) delete state.adjustments.healSpots
        const name = prefix(c.name?.trim() ?? '', snapshotLimits.name)
        action = title(c.action === 'update' ? editTitles.updateSnapshot : 'snapshot.' + c.action, name || item?.name)
        if ((c.action === 'save' || c.action === 'rename') && (!name || list.some((x) => x.id !== c.id && x.name === name)))
          return notice(name ? t('studio.duplicateSnapshot', name) : t('studio.emptySnapshot'))
        if (c.action === 'apply' && item)
          change((asset) => ({
            adjustments: item.adjustments, isConverted: item.isConverted, isSlide: item.isSlide, isBlackAndWhite: item.isBlackAndWhite, isEdited: true,
            filmAnalysis: item.isConverted
              ? { ...(asset.filmAnalysis ?? analysis()), manualAperture: item.manualAperture } : asset.filmAnalysis,
          }), current)
        else
          change(() => ({
            snapshots:
              c.action === 'save' ? [...list, { id: id(), name, createdAt: now(), ...state }]
                : c.action === 'delete' ? list.filter((x) => x !== item)
                  : list.map((x) => (x !== item ? x
                    : c.action === 'rename' ? { ...x, name } : { ...x, ...state, updatedAt: now() })),
          }), current)
        if (c.action === 'apply') s.activeDevelopmentPresetID = undefined
        notice(t({
          save: 'studio.savedSnapshot', apply: 'studio.restoredSnapshot', delete: 'studio.deletedSnapshot',
          rename: 'studio.renamedSnapshot', update: 'studio.updatedSnapshot',
        }[c.action as 'save']!, name || item!.name))
        break
      }
      case 'look': {
        action = title(c.action === 'delete' ? 'studio.deleteLUT' : c.id || c.action === 'import' ? 'command.applyLook' : editTitles.removeLook)
        let colorLookID = c.id
        if (c.action === 'import') {
          const item = look(c.paths![0])
          s.colorLooks = [...s.colorLooks, item]
          colorLookID = item.id
        }
        if (c.action === 'delete') {
          s.colorLooks = s.colorLooks.filter((l) => l.id !== c.id)
          s.developmentPresets = s.developmentPresets.map((p) =>
            p.adjustments.colorLookID === c.id
              ? { ...p, adjustments: { ...p.adjustments, colorLookID: undefined } }
              : p,
          )
          edit(
            () => ({ colorLookID: undefined }),
            new Set(
              s.rolls.flatMap((r) =>
                r.assets.filter((a) => a.adjustments.colorLookID === c.id).map((a) => a.id),
              ),
            ),
          )
        } else edit(() => ({ colorLookID }))
        break
      }
      case 'template': {
        action = title(c.action === 'import' ? 'split.import-templates' : 'split.' + c.action, c.name)
        const template = s.filmStripTemplates.find((item) => item.id === c.id)
        const layout = s.stripLayout
        if (c.action === 'export' && template) {
          const link = document.createElement('a')
          link.download = template.name + '.jnltemplate.json'
          const portable = { ...template, isBuiltIn: false }
          const json = JSON.stringify({ schemaVersion: 1, templates: [portable] }, null, 2)
          link.href = URL.createObjectURL(new Blob([json], { type: 'application/json' }))
          link.click()
          setTimeout(() => URL.revokeObjectURL(link.href), 500)
          return
        }
        if (c.action === 'delete' && template && !template.isBuiltIn) {
          s.filmStripTemplates = s.filmStripTemplates.filter((item) => item !== template)
          if (layout?.templateID === template.id) s.stripLayout = { ...layout, templateID: undefined }
        }
        if (layout && (c.action === 'save' || c.action === 'import')) {
          const names = c.action === 'save' ? [c.name!] : c.paths ?? []
          for (const name of names) {
            const item = {
              frames: layout.frames, axis: layout.axis, name, version: 1, id: id(), summary: '',
              createdAt: now(), updatedAt: now(), isBuiltIn: false,
            }
            s.filmStripTemplates = [...s.filmStripTemplates, item]
            if (c.action === 'save' && !layout.batchPerStrip) s.stripLayout = { ...layout, templateID: item.id }
          }
        }
        if (s.stripLayout) {
          const { recommendedTemplateID } = simulatedLayout(s)
          s.stripLayout = { ...s.stripLayout, recommendedTemplateID }
        }
        break
      }
      case 'analyzeStrip':
        return patch({ stripReady: focus, stripRevision: s.revision + 1, stripLayout: simulatedLayout(s) })
      case 'editStrip':
        return patch({ stripLayout: simulatedLayout(s, c) })
      case 'split': {
        if (c.cancel) return patch({ stripReady: undefined, stripLayout: undefined })
        const { batchPerStrip, frames } = s.stripLayout!
        const layouts = new Map<string, typeof frames>()
        for (const key of selected) {
          const detected = batchPerStrip ? s.stripAnalyses[key]?.frames : frames
          if (detected?.length) layouts.set(key, detected)
        }
        s.stripLayout = undefined
        s.stripReady = undefined
        if (!layouts.size) {
          notice(t('studio.batchAutoFailed'))
          return publish(s)
        }
        const ids: string[] = []
        s.metadata = { ...s.metadata }
        s.density = { ...s.density }
        s.rolls = s.rolls.map((r) => ({
          ...r,
          assets: r.assets
            .filter((a) => !layouts.has(a.sourceAssetID ?? ''))
            .flatMap((a) =>
              !layouts.has(a.id)
                ? [a]
                : [
                    a,
                    ...layouts.get(a.id)!.map((f) => {
                      const key = id()
                      ids.push(key)
                      s.density[key] = { ...s.density[a.id], filmBaseOrigin: 'roll' }
                      const m = s.metadata[a.id]
                      s.metadata[key] = {
                        ...m,
                        pixelWidth: Math.round(m.pixelWidth * f.crop.width),
                        pixelHeight: Math.round(m.pixelHeight * f.crop.height),
                      }
                      return {
                        ...a,
                        id: key,
                        filename: a.filename.replace(
                          /(\.[^.]+)$/,
                          '-' + String(f.index).padStart(2, '0') + '$1',
                        ),
                        sourceAssetID: a.id,
                        sourceFrameIndex: f.index,
                        sourceCrop: f.crop,
                        adjustments: a.isSlide ? { ...defaults, ...neutralTones } : defaults,
                        otherDevelopment: undefined,
                        filmAnalysis: undefined,
                        isConverted: false,
                        isEdited: false,
                      }
                    }),
                  ],
            ),
        }))
        s.searchText = ''
        s.libraryFilter = { minimumRating: 0, favoritesOnly: false, developmentState: 'any' }
        s.selectedSection = 'allPhotos'
        choose(ids, ids[0])
        if (batchPerStrip)
          notice(layouts.size === selected.size
            ? t('studio.batchAutoDone', layouts.size, ids.length)
            : t('studio.batchAutoPartial', layouts.size, selected.size, ids.length, selected.size - layouts.size))
        refresh = true
        break
      }
      case 'exportPlan': {
        const { plans, selected } = s.exportPlans
        const save = (value: Partial<StudioState['exportPlans']>) => patch({ exportPlans: { ...s.exportPlans, ...value } })
        const change = (value: Partial<(typeof plans)[0]>) => save({ plans: plans.map((p) => (p.id === c.id ? { ...p, ...value } : p)) })
        if (c.action === 'select') return save({ selected: plans.map((p) => p.id).filter((x) => (x === c.id ? c.value : selected.includes(x))) })
        if (c.action === 'rollFolders') return save({ usesRollFolders: c.value || undefined })
        if (c.action === 'subfolders') return save({ usesSubfolders: !!c.value })
        if (c.action === 'update') return change({ recipe: c.recipe! })
        if (c.action === 'rename') return change({ name: plans.find((p) => p.id === c.id)!.name + ' 2' })
        if (c.action === 'delete') return save({ plans: plans.filter((p) => p.id !== c.id), selected: selected.filter((x) => x !== c.id) })
        const { format, bitDepth, maxLongEdge, printSize, picture, linearDNG } = outputRecipe(c.recipe!)
        const name = [picture === 'flatMaster' && t('export.flatMaster'), linearDNG ? 'DNG' : format.toUpperCase(), format === 'tiff' && bitDepth + '-bit', maxLongEdge && maxLongEdge + ' px', printSize && printTitle(printSize)].filter(Boolean).join(' ')
        return save({ plans: [...plans, { id: id(), name, recipe: c.recipe! }] })
      }
      case 'export': {
        if (!c.ids.length) {
          const folder = s.exportSettingsFolder ?? s.exportDestinationFolder
          if (folder !== c.folder) throw Error(t('studio.exportFolderChanged'))
          return patch({ exportSettingsFolder: undefined, exportDestinationFolder: folder, exportRecipe: c.recipe })
        }
        if (includesDNG(c.recipe, s.exportPlans) && c.ids.join() !== s.exportDraftIDs?.join())
          throw Error(t('studio.negativeChanged'))
        folderBeforePick = undefined
        const policy = c.sameName ?? s.exportSameName
        const jobs = queueJobs(c.ids, c.recipe, c.folder, policy)
        const omitted = c.ids.length ? skippedMasters([...c.ids, ...(s.exportSkipped?.undeveloped ?? [])], c.recipe) : 0
        if (jobs.length) {
          previous = { recipe: c.recipe, folder: c.folder, policy }
          exported.skippedMasters += omitted
        } else if (omitted) notice(t(skipKey(c.recipe), omitted))
        patch({
          previousExportSummary: previous ? [previous.recipe.linearDNG ? t('export.linearDNG') : previous.recipe.picture === 'flatMaster' ? t('export.flatMaster') : previous.recipe.format.toUpperCase(), previous.recipe.maxLongEdge && previous.recipe.maxLongEdge + ' px']
            .filter(Boolean).join(' ') + ' → ' + previous.folder.split('/').pop() : undefined,
          exportDraftIDs: undefined,
          exportSkipped: undefined,
          exportPreflight: undefined,
          exportSameName: policy,
          exportRecipe: c.recipe,
          exportDestinationFolder: c.folder,
          exportJobs: [...s.exportJobs, ...jobs],
        })
        pump()
        return
      }
      case 'queue': {
        // A first export can finish while the import notice still has a
        // target, or with all three developed photos selected.
        if (c.action === 'follow' && offered === 'reveal') return notice(t('mockPath', exported.file))
        if (c.action === 'follow' && offered === 'unlock') return run({ type: 'lock' })
        if (c.action === 'follow' && offered === 'locked') {
          const ids = skipped.filter((x) => s.filteredAssets.includes(x))
          if (ids.length) choose(ids, ids[0])
          return publish(s)
        }
        if (c.action === 'follow' && stockRoll) {
          const id = stockRoll
          stockRoll = undefined
          return run({ type: 'roll', id, action: 'blackAndWhite' })
        }
        if (c.action === 'follow' && removal === undo.length && undo.length) {
          removal = 0
          return run({ type: 'undo' })
        }
        if (c.action === 'follow' && s.selectedAssetIDs.length > 1 && s.rolls.every((r) => r.assets.every((x) => !selected.has(x.id) || developed(x))))
          return run({ type: 'reanalyze' })
        if (c.action === 'follow' && imported.length) return batch(undefined, imported)
        if (c.action === 'follow') return notice(t('mockPath', exported.file))
        const jobs = s.exportJobs.map((j): ExportJob => {
          if (c.id && c.id !== j.id) return j
          if (c.action === 'moveWaiting' && j.status === 'queued')
            return { ...j, destinationURL: j.destinationURL.replace(s.exportDestinationFolder, 'D:/Exports') }
          if (c.action === 'retry' || (c.action === 'retryFailed' && j.status === 'failed' && !j.retryBlocked)) return { ...j, status: 'queued', failureMessage: undefined }
          if (c.action === 'cancel' && ['running', 'queued'].includes(j.status))
            return { ...j, status: 'cancelled', finishedAt: now() }
          return j
        })
        patch({
          queuePaused: s.queuePaused && !['moveWaiting', 'resume'].includes(c.action) && jobs.some((j) => j.status === 'queued'),
          queueProblem: ['moveWaiting', 'resume', 'cancel'].includes(c.action) ? undefined : s.queueProblem,
          exportJobs:
            c.action === 'clear' ? jobs.filter((j) => ['running', 'queued'].includes(j.status)) : jobs,
        })
        pump()
        return
      }
      case 'recover':
        if (c.mode === 'new') {
          undo.length = redo.length = 0
          s.editHistory = []
          return publish(makeLibrary(new URLSearchParams('empty')), true)
        }
        return patch({ protection: c.mode === 'readonly' ? 'readonly' : undefined })
      case 'dismissWarning':
        return patch({ backupWarning: false })
      case 'restartUpdate':
        patch({ version: state.availableVersion, update: 'idle' })
        return notice(t('mockRestart'))
      case 'whatsNew': return patch({ releaseNotes: release })
      case 'closeNotes': return patch({ releaseNotes: undefined })
      case 'revealLog': return notice(t('mockPath', 'library.json.log'))
      case 'checkUpdates':
        patch({ update: 'checking' })
        updateProgress('checking')
        clearInterval(updateTimer)
        if (q.has('current') || q.has('invalid')) {
          setTimeout(() => patch({ update: q.has('current') ? 'current' : 'failed' }), 450)
          return
        }
        updateTimer = window.setInterval(() => {
          // The line breaks half-way, for about a second.
          if (received === packageSize / 2 && broken++ < 7) return updateProgress('interrupted')
          received = Math.min(packageSize, received + packageSize / 12)
          updateProgress(received === packageSize ? 'verifying' : 'downloading')
          if (received < packageSize) return
          clearInterval(updateTimer)
          setTimeout(() => patch({ update: 'ready' }), 200)
        }, 150)
        return
      case 'hideUpdate':
        return patch({ update: 'idle' })
      default: {
        const exhaustive: never = c
        throw Error(String(exhaustive))
      }
    }
    if (record && !(c.type === 'preset' && c.action === 'apply') &&
        !(c.type === 'adjust' && c.values.presetAmount !== undefined)) s.presetAmount = undefined
    if (['adjust', 'fineTune', 'testStrip', 'preset', 'paste', 'look', 'recipe'].includes(c.type)) {
      const look = (rolls: FilmRoll[]) => {
        const item = rolls.flatMap((r) => r.assets).find((x) => x.id === focus)
        return item && JSON.stringify(paste(defaults, item.adjustments))
      }
      if (look(s.rolls) !== look(state.rolls)) s.lastDevelopedID = focus
    }
    s.rolls = shareFraming(s.rolls, state.rolls)
    const nextGroup = 'group' in c ? c.group : undefined
    if (record && (!nextGroup || nextGroup !== group)) {
      s.editHistory = remember(action)
    }
    group = nextGroup
    publish(s, refresh)
  }
  // The simulated counterpart of LibraryStore.comparisonRender.
  function compared(a: FilmAsset, reference?: string): FilmAsset | undefined {
    if (!reference || reference === 'current') return a
    const [kind, key] = reference.split(':'),
      d = a.adjustments
    const framing = {
      rotationQuarterTurns: d.rotationQuarterTurns, isHorizontallyFlipped: d.isHorizontallyFlipped,
      straightenDegrees: d.straightenDegrees, keystoneVertical: d.keystoneVertical,
      keystoneHorizontal: d.keystoneHorizontal, crop: d.crop, healSpots: d.healSpots, preserveSprockets: d.preserveSprockets,
    }
    if (kind === 'snapshot') {
      const item = a.snapshots?.find((x) => x.id === key)
      return item && { ...a, isConverted: item.isConverted, isSlide: item.isSlide, adjustments: { ...item.adjustments, ...framing } }
    }
    if (kind === 'preset') {
      const item = state.developmentPresets.find((x) => x.id === key)
      return item && { ...a, isConverted: !a.isSlide, adjustments: { ...keepingKind(a, applyingPreset(d, item.adjustments)), ...framing } }
    }
    return { ...a, isConverted: false, adjustments: { ...defaults, ...(a.isSlide ? neutralTones : {}), ...framing } }
  }
  type HealSpotResult = NonNullable<FilmAdjustments['healSpots']>[number]
  function payload(asset: FilmAsset, r: FilmRoll) {
    const source = r.assets.find((item) => item.id === asset.sourceAssetID) ?? asset
    return {
      asset,
      tilt,
      index: scene(source.url.split('/').pop()!),
      mono: [stocks[12], stocks[13], stocks[15]].includes(r.filmStock),
      flat: r.flatFieldProfile?.isEnabled,
      revision: r.flatFieldProfile?.isEnabled ? r.flatFieldProfile.renderRevision : undefined,
      look: state.colorLooks.findIndex((l) => l.id === asset.adjustments.colorLookID),
    }
  }
  function render(request: PixelRequest, key: string) {
    if (request.reference?.startsWith('photo:'))
      request = { ...request, assetID: request.reference.slice(6), reference: 'current' }
    if (!worker) {
      worker = new Worker(new URL('./render.ts', import.meta.url), { type: 'module' })
      worker.onmessage = ({ data }) => {
        const id = data.header?.bufferId ?? data.id
        if (!rendering.delete(id)) return
        if (data.error)
          receive({ v: 1, kind: 'response', id, ok: false, error: { code: 'render', message: data.error } })
        else {
          receive({ v: 1, kind: 'response', id, ok: true, result: undefined })
          receive(data.header, data.buffer)
        }
      }
      worker.onerror = (e) => {
        worker?.terminate()
        worker = undefined
        for (const id of rendering)
          receive({
            v: 1,
            kind: 'response',
            id,
            ok: false,
            error: { code: 'worker', message: e.message || t('workspace.alert') },
          })
        rendering.clear()
      }
    }
    if (request.sequenceToken) {
      const draft = state.photoPrint?.sequence
      if (draft?.token !== request.sequenceToken || draft.revision !== request.renderRevision)
        return receive({ v: 1, kind: 'response', id: key, ok: false, error: { code: 'cancelled', message: 'sequence' } })
      const cells = draft.order.map((id) => {
        const r = state.rolls.find((r) => r.assets.some((a) => a.id === id))!
        return payload(r.assets.find((a) => a.id === id)!, r)
      })
      worker.postMessage({ request, key, ...cells[0], sequence: { settings: draft.settings, cells } })
      rendering.add(key)
      return
    }
    const recipe = request.contactSheet
    if (recipe) {
      const [columns, rows] = contactGrid[recipe.layout],
        first = (request.page ?? 0) * columns * rows,
        pages = Math.ceil(contactPhotos.length / (columns * rows))
      const cells = contactPhotos.slice(first, first + columns * rows).map((key) => {
        const r = state.rolls.find((r) => r.assets.some((a) => a.id === key))!,
          a = r.assets.find((a) => a.id === key)!
        return {
          ...payload({ ...a, adjustments: { ...a.adjustments, preserveSprockets: !recipe.showsFilm } }, r),
          texts: { number: a.record?.number ?? String(frameNumber(a, r)), stock: r.filmStock, date: a.record?.exposedAt?.slice(0, 10).replaceAll('-', '.') ?? '2026.05.01', filename: a.filename.replace(/\.[^.]+$/, '') },
          missing: state.missingOriginals.includes(key),
        }
      })
      const r = state.rolls.find((r) => r.assets.some((a) => a.id === contactPhotos[0]))!
      worker.postMessage({
        request, key, index: cells[0].index, asset: cells[0].asset,
        contact: {
          recipe, cells, title: state.contactSheet?.title ?? '',
          details: [r.filmStock, r.filmCamera, r.filmLens, r.ratedISO && 'ISO ' + r.ratedISO].filter(Boolean).join('   ·   '),
          page: pages > 1 ? (request.page ?? 0) + 1 + ' / ' + pages : '',
        },
      })
      rendering.add(key)
      return
    }
    if (request.proofToken && request.proofToken !== state.exportProof?.token)
      return receive({ v: 1, kind: 'response', id: key, ok: false, error: { code: 'cancelled', message: 'exportProof' } })
    const shown = request.photoPrint ? printPhotos[request.page ?? 0] : request.assetID
    const r = state.rolls.find((r) => r.assets.some((a) => a.id === shown))!,
      a = r.assets.find((a) => a.id === shown)!
    const asset = request.match && state.whiteSource ? withWhite(a, request.match, state.whiteSource) : request.match ? matched(a, request.match, state.match)
      : request.strip ? { ...a, adjustments: { ...a.adjustments, ...request.strip } }
      : request.recipe === 'after' && opened
      ? { ...a, isConverted: !a.isSlide, adjustments: applied(a.adjustments, opened.adjustments) }
      : compared(a, request.reference)
    if (!asset)
      return receive({ v: 1, kind: 'response', id: key, ok: false, error: { code: 'cancelled', message: 'reference' } })
    worker.postMessage({
      request,
      key,
      ...payload(asset, r),
      softProof: request.purpose === 'preview' && state.preferences.softProof ? {
        enabled: state.preferences.softProof.enabled,
        intent: state.preferences.softProof.intent,
        gamutWarning: state.preferences.softProof.gamutWarning,
        available: state.preferences.softProof.available,
      } : undefined,
      proof: request.proofToken && { recipe: proofRecipe, crop: state.exportProof?.info?.crop },
      map: request.printMap && mapText(asset, r, state.printMapSettings.seconds),
      card: request.recipe === 'card' && state.recipe && {
        name: state.recipe.name, film: state.recipe.filmStock, note: state.recipe.note, link: state.recipe.link, hint: t('recipe.hint'),
        rows: state.recipe.values.map((v) => [studioText(v.title), studioText(v.value)]),
      },
      caption: request.frame && [
        request.frame.caption.includes('stock') && r.filmStock,
        [
          request.frame.caption.includes('camera') && r.filmCamera,
          request.frame.caption.includes('lens') && (a.record?.lens ?? r.filmLens),
          request.frame.caption.includes('exposure') && [text(a.record, 'aperture'), text(a.record, 'shutter')].filter(Boolean).join(' · '),
          request.frame.caption.includes('date') && a.record?.exposedAt?.slice(0, 10),
          request.frame.caption.includes('number') && '№ ' + (a.record?.number ?? frameNumber(a, r)),
        ]
          .filter(Boolean)
          .join('   ·   '),
      ],
    })
    rendering.add(key)
  }
  return {
    start(fn) {
      receive = fn
    },
    send(message) {
      if (message.kind === 'event') {
        window.chrome?.webview?.postMessage(message)
        return
      }
      const { id: key, method, params } = message
      try {
        let result: unknown
        switch (method) {
          case 'studio.photoMenu': result = { commands: [] }; break
          case 'studio.palette': result = { places: palette((params as PaletteQuery).text), recentCommands }; break
          case 'studio.curveTarget': {
            const { x, y, channel, id } = params as CurvePress
            const a = state.rolls.flatMap((r) => r.assets).find((v) => v.id === id)
            const points = a?.adjustments.toneCurve?.[channel] ?? line
            const sample = reading(x, y, state)!
            const at = { x: sample[channel === 'master' ? 'green' : channel] / 255, y: 0.5 }
            const point = takePoint(at, points, 0)
            result = point?.at(at) ?? { points, index: 0 }
            break
          }
          case 'studio.measure': {
            const { x, y } = params as { x: number; y: number }
            result = { reading: reading(x, y, state) }
            break
          }
          case 'studio.hello':
            result = { capabilities: { studio: false } }
            break
          case 'host.theme':
            result = { dark: document.documentElement.dataset.theme === 'dark' }
            break
          case 'host.setTheme':
          case 'host.setLanguage':
            break
          case 'studio.respond': {
            const reply = promptReply
            promptReply = undefined
            reply?.((params as { text?: string }).text !== undefined, !!(params as { alternative?: boolean }).alternative, (params as { text?: string }).text)
            break
          }
          case 'studio.close': result = true; break
          case 'studio.state':
            result = state
            // Holds one moment of the download still.
            if (state.update === 'checking' && !updateTimer) {
              const phase = (q.get('updating') || 'downloading') as UpdatePhase
              received = phase === 'verifying' ? packageSize : 12_340_000
              setTimeout(() => updateProgress(phase), 50)
            }
            break
          case 'studio.command':
            run(params as StudioCommand)
            break
          case 'studio.preview': {
            const p = params as PixelRequest,
              wait = (p.purpose === 'preview' && !p.draft) || p.purpose.startsWith('surveyDetail') ? Number(q.get('decoding') ?? 0) : 0
            if (wait) return void setTimeout(() => render(p, key), wait)
            return render(p, key)
          }
          case 'studio.cancel': {
            const { id } = params as { id: string }
            rendering.delete(id)
            worker?.postMessage({ cancel: id })
            break
          }
          case 'host.pick':
            if (q.has('pickerError')) throw Error(t('pickError'))
            result = (
              {
                import: q.has('package') ? ['D:/Rolls/' + (q.get('package') || '京都') + '.jnlroll']
                  : q.has('card') ? ['E:/DCIM/100CAM/001.NEF', 'E:/DCIM/100CAM/001.JPG']
                  : q.has('folders')
                  ? ['D:/Scans/Roll 10/01.tif', 'D:/Scans/Roll 2/01.tif', 'D:/Scans/Roll 2/02.tif', 'D:/Scans/京都/01.tif']
                  : ['Scan_001.tif', 'Scan_002.tif', 'Scan_007.tif'],
                folder: ['D:/Studio'],
                flat: ['Lightbox.tif'],
                template: ['Rig 01'],
                saveTemplate: ['Rig 01.jnltemplate.json'],
                preset: ['Warm Print'],
                savePreset: ['Preset.json'],
                cube: ['Amber 85'],
                softProof: ['D:/Profiles/JNL-Synthetic.icc'],
              } as Record<string, string[]>
            )[(params as { kind: string }).kind]
            break
          case 'host.reveal':
            notice(t('mockPath', (params as { url: string }).url))
            break
          case 'host.badge':
            document.title =
              t('app') +
              ((params as { count: number }).count ? ' · ' + (params as { count: number }).count : '')
            break
          case 'host.window':
            document.documentElement.dataset.fullscreen = String(document.documentElement.dataset.fullscreen !== 'true')
            break
          case 'host.close':
          case 'host.restart':
            notice(t('mockClose'))
            break
          default: {
            const exhaustive: never = method
            throw Error(String(exhaustive))
          }
        }
        receive({ v: 1, kind: 'response', id: key, ok: true, result })
      } catch (error) {
        receive({
          v: 1,
          kind: 'response',
          id: key,
          ok: false,
          error: { code: 'mock', message: String(error) },
        })
      }
    },
  }
}

function mockLighting(name: string) {
  const pixels = Array.from({ length: 48 * 32 }, (_, i) =>
    Math.round(230 - 100 * (((i % 48 - 23.5) / 24) ** 2 + ((Math.floor(i / 48) - 15.5) / 16) ** 2)))
  return {
    name, pixels, columns: 48, comparing: false,
    rows: [
      { title: 'light.even', result: 'light.fair', value: '0.47 / 0.25 EV', advice: 'light.correct' },
      { title: 'light.tint', result: 'light.good', value: 'R/G 0.3% · B/G 0.7%', advice: 'light.steady' },
      { title: 'light.bands', result: 'light.poor', value: '1.05%', advice: 'light.slower' },
      { title: 'light.exposure', result: 'light.good', value: 'R 70.0% · G 68.0% · B 50.0% · ↓ B', advice: 'light.lock' },
    ],
  }
}
