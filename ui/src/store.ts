import { useSyncExternalStore } from 'react'
import type {
  CurveChannel,
  DensityReading,
  StudioState,
  StateDelta,
  StudioCommand,
  SpeedEditControl,
  SpatialEditingMode as StudioMode,
  UUID,
  FilmRoll,
  FilmAsset,
  WorkspaceLayout,
} from './bridge/generated/studio'
import { applyDelta } from './bridge/delta'
import type { Client } from './bridge/client'
import type { ImportProgress, InterfaceLanguage, NoticeAction, StudioPhrase, UpdateProgress } from './bridge/generated/studio'
import { studioText, t } from './i18n'
import type { Comparison } from './comparison'
export function createStore<T extends object>(initial: T) {
  let current = initial
  const listeners = new Set<() => void>()
  const get = () => current
  const subscribe = (fn: () => void) => {
    listeners.add(fn)
    return () => {
      listeners.delete(fn)
    }
  }
  return {
    get,
    subscribe,
    set(patch: Partial<T>) {
      current = { ...current, ...patch }
      listeners.forEach((l) => l())
    },
    use<S>(selector: (s: T) => S) {
      return useSyncExternalStore(subscribe, () => selector(get()))
    },
  }
}
type SpatialEditingMode = StudioMode | 'aperture'
export type Sheet =
  | 'settings'
  | 'whatsNew'
  | 'help'
  | 'export'
  | 'contact'
  | 'photoPrint'
  | 'recipe'
  | 'printMap'
  | 'log'
  | 'album'
  | 'renameFiles'
  | 'movePhotos'
  | 'filmStock'
  | 'rollHistory'
  | 'newPhotos'
  | 'threeLight'
  | 'exposureBracket'
  | 'yearbook'
  | 'web'
  | 'level'
  | 'copyCheck'
  | 'lightCheck'
  | 'retakes'
  | 'fixedDust'
  | 'whiteSource'
  | 'scanRigs'
  | 'match'
  | 'tether'
  | 'queue'
  | 'failures'
  | 'split'
  | 'selective'
  | 'about'
  | 'palette'
  | 'recover'
  | 'restart'
export type Tab = 'develop' | 'local' | 'color' | 'frame' | 'info'
export interface UI {
  state: StudioState
  assets: Map<UUID, FilmAsset>
  rollFor: Map<UUID, FilmRoll>
  tab: Tab
  /** The text size of the system, 1 being its standard. */
  systemText?: number
  /** The language chosen when this window opened; another one needs a restart. */
  startLanguage?: InterfaceLanguage
  curveTool?: CurveChannel
  tool: SpatialEditingMode
  perspective?: { x: number; y: number }[]
  sheet?: Sheet
  /** What the palette starts with, when the manual names a command. */
  paletteText?: string
  /** The manual lies over everything, also over a sheet. */
  guide?: boolean
  guideTopic?: string
  sidebar: boolean
  inspector: boolean
  /** Only the photo and its tools. Never stored; the panes keep their own state. */
  photoOnly: boolean
  compare: boolean
  comparison?: Comparison
  overlay: boolean
  /** The anchor is where the pointer is, as a share of the pane from its middle. */
  zoomRequest?: { type: 'actual' | 'toggle' | 'fit'; x?: number; y?: number }
  /** The same for all photos of the survey. */
  surveyZoom?: 'actual' | 'toggle'
  /** Space is down: a drag moves the photo, whatever tool is open. */
  hand: boolean
  /** Photos per row of the contact sheet, for the up and down keys. */
  columns: number
  /** How far a longer import has come. */
  importing?: ImportProgress
  toast?: string
  /** How far the check goes that `state.update` calls checking. */
  updateProgress?: UpdateProgress
  /** What the button inside the notice does. */
  toastAction?: NoticeAction
  toastCount: number
  error?: string
  prompt?: {
    title: string
    card?: boolean
    duplicates?: boolean
    candidates?: string[]
    confirmLabel?: string
    cancelLabel?: string
    message?: string
    name?: string
    /** A second way to go on. It leads when photos lie in the trash. */
    alternativeLabel?: string
    alternative?: () => void
    cancel?: () => void
    accept: (text: string) => void
  }
  brush: number
  dustView?: boolean
  sensitivity: number
  mode: 'heal' | 'clone'
  mask?: UUID
  maskPart?: number
  maskOverlay?: boolean
  spot?: UUID
  /** The preset that is looked at; `applied` until the photo is drawn with it. */
  presetPreview?: { id: UUID; applied?: boolean }
  /** The one whose picture has arrived. */
  presetShown?: UUID
  /** What the densitometer reads under the pointer, relative to the picture. */
  pointed?: { x: number; y: number; reading?: DensityReading }
  /** What the held key changes, while its value stands next to the picture. */
  speedEdit?: SpeedEditControl
}
const store = createStore<UI>({
  state: {} as StudioState,
  assets: new Map(),
  rollFor: new Map(),
  tab: 'develop',
  toastCount: 0,
  tool: 'none',
  sidebar: true,
  inspector: true,
  photoOnly: false,
  compare: false,
  overlay: false,
  hand: false,
  columns: 1,
  brush: 0.012,
  sensitivity: 0,
  mode: 'heal',
})
export const { use: useUI, set: ui, get, subscribe } = store

// The delta path keeps the large indexes in place for memory and latency. A
// revision subscription lets components that read a map directly observe an
// in-place entry update without rebuilding the whole map.
export function useAssets() {
  useUI((s) => s.state.revision)
  return get().assets
}

export function useRollFor() {
  useUI((s) => s.state.revision)
  return get().rollFor
}

export function useAsset(id: UUID | undefined) {
  useUI((s) => s.state.revision)
  return id ? get().assets.get(id) : undefined
}

let offlineList: UUID[] | undefined, offlineSet = new Set<UUID>()
/** The photos whose original is offline, for one lookup per cell. */
export function missingIn({ missingOriginals }: UI['state']) {
  if (missingOriginals !== offlineList) offlineSet = new Set((offlineList = missingOriginals))
  return offlineSet
}
/** Removed rolls wait in the trash, with their photos. */
export const isActive = (r: FilmRoll) => !r.removedAt
/** There is no roll to work with. The trash may still hold some. */
export const isEmpty = ({ state }: UI) =>
  !state.rolls.some(isActive) && (state.selectedSection !== 'trash' || !state.rolls.length)
export const current = (s: UI) => s.assets.get(s.state.selectedAssetID ?? '')
/** The running batch has this photo, or another version of it, before it. */
export const waiting = (s: UI, id = s.state.selectedAssetID) => {
  const list = s.state.batch?.waiting
  if (!id || !list?.length) return false
  const family = s.assets.get(id)?.copyOf ?? id
  return list.some((other) => other === id || (s.assets.get(other)?.copyOf ?? other) === family)
}
/** Finished: nothing changes how it looks. The versions of a photo share its
 * framing, so for that one locked version holds them all. */
export const locked = (s: UI, id = s.state.selectedAssetID, framing = false) => {
  const a = s.assets.get(id ?? '')
  if (!a || a.isLocked || !framing) return !!a?.isLocked
  const family = a.copyOf ?? a.id
  return !!s.rollFor.get(a.id)?.assets.some((x) => x.isLocked && (x.copyOf ?? x.id) === family)
}
export const held = (s: UI, id = s.state.selectedAssetID, framing = false) => waiting(s, id) || locked(s, id, framing)
export const currentRoll = (s: UI) => s.rollFor.get(s.state.selectedAssetID ?? '')
function reuseInputs(old: FilmAsset | undefined, asset: FilmAsset) {
  if (old && JSON.stringify(asset.adjustments) === JSON.stringify(old.adjustments))
    asset.adjustments = old.adjustments
  if (old && JSON.stringify(asset.filmAnalysis) === JSON.stringify(old.filmAnalysis))
    asset.filmAnalysis = old.filmAnalysis
}

// Another tool or the lightbox takes over: the curves stay, as on macOS.
let lastTool: string
subscribe(() => {
  const { tool, state } = get(),
    left = lastTool === 'greyPair' && tool !== 'greyPair',
    leftFade = lastTool === 'fade' && tool !== 'fade'
  lastTool = tool
  if (left && state.greyPair) void command({ type: 'greyPair', action: 'keep' })
  if (leftFade && state.fade) void command({ type: 'fade', action: 'keep' })
})
export function receive(state: StudioState, delta?: StateDelta) {
  const prev = get()
  if (state.revision <= prev.state.revision && state !== prev.state) return
  const patch: Partial<UI> = { state }
  sent.forEach((entry, key) => entry.settled && sent.delete(key))
  if (state.updateFailure) state.updateFailure = localizedMessage(state.updateFailure)
  for (const job of state.exportJobs) {
    if (job.failureMessage) job.failureMessage = localizedMessage(job.failureMessage)
  }
  // The window opens the way it was left.
  if (!prev.state.preferences && state.preferences.layout) {
    const { sidebar, inspector } = state.preferences.layout
    Object.assign(patch, { sidebar, inspector })
  }
  if (state.preferences.brush !== undefined) patch.brush = state.preferences.brush
  if (state.preferences.sensitivity !== undefined) patch.sensitivity = state.preferences.sensitivity
  const pending = state.healProposals && new Set(state.healProposals)
  const reconcile = (asset: FilmAsset) => {
    if (pending && asset.id === state.selectedAssetID)
      for (const spot of asset.adjustments.healSpots ?? []) spot.isPendingReview = pending.has(spot.id)
    reuseInputs(prev.assets.get(asset.id), asset)
  }
  if (delta) {
    for (const { asset } of delta.replacements) reconcile(asset)
  } else if (state.enabledCommands) {
    for (const roll of state.rolls) {
      const oldRoll = prev.rollFor.get(roll.assets[0]?.id)
      if (oldRoll && JSON.stringify(oldRoll.flatFieldProfile) === JSON.stringify(roll.flatFieldProfile))
        roll.flatFieldProfile = oldRoll.flatFieldProfile
      roll.assets.forEach(reconcile)
    }
  }
  if (prev.state.rolls) {
    if (
      state.stripReady &&
      state.stripRevision !== prev.state.stripRevision &&
      state.stripReady === state.selectedAssetID
    )
      patch.sheet = 'split'
  }
  if (prev.state.rolls !== state.rolls) {
    // A delta replaces a handful of assets while preserving every other roll.
    // Copying 50,000 map entries for a one-photo edit made slider drags scale
    // with the whole library and briefly retained two complete maps. Update
    // only affected rolls and keep the maps shared for the common case.
    if (delta?.replacements.length && state.rolls.length === prev.state.rolls.length) {
      // These maps are private to this store and are never exposed as
      // historical snapshots. Mutating them avoids a second O(library-size)
      // copy while the new immutable StudioState still carries the delta.
      const assets = prev.assets
      const rollFor = prev.rollFor
      const affected = new Set(delta.replacements.map(({ roll }) => roll))
      for (const index of affected) {
        const roll = state.rolls[index]
        if (!roll) continue
        for (const asset of roll.assets) {
          assets.set(asset.id, asset)
          rollFor.set(asset.id, roll)
        }
      }
      patch.assets = assets
      patch.rollFor = rollFor
    } else {
      patch.assets = new Map()
      patch.rollFor = new Map()
      for (const roll of state.rolls)
        for (const asset of roll.assets) {
          patch.assets.set(asset.id, asset)
          patch.rollFor.set(asset.id, roll)
        }
    }
  }
  if (state.exportDraftIDs?.length && !prev.state.exportDraftIDs) patch.sheet = 'export'
  // Studio keeps the draft open if the destination disappears before confirmation.
  if (!state.exportDraftIDs && prev.state.exportDraftIDs && prev.sheet === 'export') patch.sheet = undefined
  if (state.contactSheet && !prev.state.contactSheet) patch.sheet = 'contact'
  if (state.photoPrint && !prev.state.photoPrint) patch.sheet = 'photoPrint'
  // Pages that reached the printer close their panel.
  if (!state.photoPrint && prev.state.photoPrint && prev.sheet === 'photoPrint') patch.sheet = undefined
  if (state.recipe && !prev.state.recipe) patch.sheet = 'recipe'
  if (state.printMap && !prev.state.printMap) patch.sheet = 'printMap'
  if (state.frameLog && !prev.state.frameLog) patch.sheet = 'log'
  if (state.webAlbum && !prev.state.webAlbum) patch.sheet = 'web'
  if (state.autoLevel && !prev.state.autoLevel) patch.sheet = 'level'
  if (!state.autoLevel && prev.state.autoLevel && prev.sheet === 'level') patch.sheet = undefined
  if (state.copyCheck && !prev.state.copyCheck) patch.sheet = 'copyCheck'
  if (!state.copyCheck && prev.state.copyCheck && prev.sheet === 'copyCheck') patch.sheet = undefined
  if (state.lightCheck && !prev.state.lightCheck) patch.sheet = 'lightCheck'
  if (!state.lightCheck && prev.state.lightCheck && prev.sheet === 'lightCheck') patch.sheet = undefined
  if (state.whiteSource && !prev.state.whiteSource) patch.sheet = 'whiteSource'
  if (!state.whiteSource && prev.state.whiteSource && prev.sheet === 'whiteSource') patch.sheet = undefined
  if (state.fixedDust && !prev.state.fixedDust) patch.sheet = 'fixedDust'
  if (!state.fixedDust && prev.state.fixedDust && prev.sheet === 'fixedDust') patch.sheet = undefined
  if (state.retakes && !prev.state.retakes) patch.sheet = 'retakes'
  if (!state.retakes && prev.state.retakes && prev.sheet === 'retakes') patch.sheet = undefined
  if (state.scanRigs && !prev.state.scanRigs) patch.sheet = 'scanRigs'
  if (!state.scanRigs && prev.state.scanRigs && prev.sheet === 'scanRigs') patch.sheet = undefined
  if (state.greyPair && !prev.state.greyPair) Object.assign(patch, { tool: 'greyPair', compare: false, curveTool: undefined })
  if (!state.greyPair && prev.state.greyPair && prev.tool === 'greyPair') patch.tool = 'none'
  if (state.fade && !prev.state.fade) Object.assign(patch, { tool: 'fade', compare: false, curveTool: undefined })
  if (!state.fade && prev.state.fade && prev.tool === 'fade') patch.tool = 'none'
  if (state.match && !prev.state.match) patch.sheet = 'match'
  if (!state.match && prev.state.match && prev.sheet === 'match') patch.sheet = undefined
  if (state.tether?.draft && !prev.state.tether?.draft) patch.sheet = 'tether'
  if (!state.tether?.draft && prev.state.tether?.draft && prev.sheet === 'tether') patch.sheet = undefined
  if (state.releaseNotes && !prev.state.releaseNotes) patch.sheet = 'whatsNew'
  if (!state.releaseNotes && prev.state.releaseNotes && prev.sheet === 'whatsNew') patch.sheet = undefined
  if (state.failures && !prev.state.failures) patch.sheet = 'failures'
  if (!state.failures && prev.state.failures && prev.sheet === 'failures') patch.sheet = undefined
  if (state.renameDraft && !prev.state.renameDraft) patch.sheet = 'renameFiles'
  if (!state.renameDraft && prev.state.renameDraft && prev.sheet === 'renameFiles') patch.sheet = undefined
  if (state.stockDraft && !prev.state.stockDraft) patch.sheet = 'filmStock'
  if (!state.stockDraft && prev.state.stockDraft && prev.sheet === 'filmStock') patch.sheet = undefined
  if (state.rollHistory && !prev.state.rollHistory) patch.sheet = 'rollHistory'
  if (!state.rollHistory && prev.state.rollHistory && prev.sheet === 'rollHistory') patch.sheet = undefined
  if (state.threeLightDraft && !prev.state.threeLightDraft) patch.sheet = 'threeLight'
  if (!state.threeLightDraft && prev.state.threeLightDraft && prev.sheet === 'threeLight') patch.sheet = undefined
  if (state.exposureBracketDraft && !prev.state.exposureBracketDraft) patch.sheet = 'exposureBracket'
  if (!state.exposureBracketDraft && prev.state.exposureBracketDraft && prev.sheet === 'exposureBracket') patch.sheet = undefined
  if (state.newPhotosDraft && !prev.state.newPhotosDraft) patch.sheet = 'newPhotos'
  if (!state.newPhotosDraft && prev.state.newPhotosDraft && prev.sheet === 'newPhotos') patch.sheet = undefined
  if (state.moveDraft && !prev.state.moveDraft) patch.sheet = 'movePhotos'
  if (!state.moveDraft && prev.state.moveDraft && prev.sheet === 'movePhotos') patch.sheet = undefined
  if (state.yearbook && !prev.state.yearbook) patch.sheet = 'yearbook'
  if (state.albumDraft && !prev.state.albumDraft) patch.sheet = 'album'
  // A saved album closes its editor.
  if (!state.albumDraft && prev.state.albumDraft && prev.sheet === 'album') patch.sheet = undefined
  // Applying a recipe closes its panel.
  if (!state.recipe && prev.state.recipe && prev.sheet === 'recipe') patch.sheet = undefined
  if (state.lightbox && !prev.state.lightbox) Object.assign(patch, { comparison: undefined, compare: false, tool: 'none', overlay: false })
  if (prev.state.selectedAssetID !== state.selectedAssetID)
    Object.assign(patch, {
      compare: false,
      tool: 'none',
      overlay: false,
      mask: undefined,
      perspective: undefined,
      maskPart: 0,
      maskOverlay: false,
      spot: undefined,
    })
  if (state.protection === 'damaged' && prev.state.protection !== 'damaged') patch.sheet = 'recover'
  if (state.update !== 'checking' && prev.state.update === 'checking') patch.updateProgress = undefined
  ui(patch)
}
export let client: Client
export function connect(c: Client) {
  client = c
  c.on('studio.state', receive)
  let resyncing = false
  c.on('studio.delta', (delta) => {
    const previous = get().state
    if (delta.state.revision <= previous.revision) return
    const next = applyDelta(previous, delta)
    if (next) return receive(next, delta)
    if (resyncing) return
    resyncing = true
    void c
      .invoke('studio.state', {})
      .then(receive)
      .catch(fail)
      .finally(() => {
        resyncing = false
      })
  })
  c.on('studio.progress', ({ revision, batch }) => {
    if (revision > get().state.revision) ui({ state: { ...get().state, batch } })
  })
  c.on('studio.update', (updateProgress) => ui({ updateProgress }))
  c.on('studio.importing', ({ progress }) => ui({ importing: progress }))
  c.on('studio.error', (e) => fail(Object.assign(new Error(e.message), e)))
  c.on('studio.prompt', (p) => {
    const respond = (text?: string) => void c.invoke('studio.respond', { id: p.id, text }).catch(fail)
    ui({
      prompt: {
        card: p.title[0]?.key.startsWith('card.'),
        duplicates: p.title[0]?.key === 'studio.duplicates',
        candidates: p.candidates,
        title: studioText(p.title),
        message: studioText(p.message),
        confirmLabel: studioText(p.accept),
        cancelLabel: studioText(p.cancel),
        name: p.initialText && studioText(p.initialText),
        accept: respond,
        alternativeLabel: p.alternative && studioText(p.alternative),
        alternative: () => void c.invoke('studio.respond', { id: p.id, alternative: true }).catch(fail),
        cancel: () => respond(),
      },
    })
  })
  // Work somebody left open stays open.
  c.on('studio.opened', (e) => {
    if (e.queue && !get().sheet && !get().prompt) sheet('queue')
  })
  c.on('studio.notice', (e) => notice(studioText(e.message), e.action))
}
// Foundation returns the key when the host has no localized app bundle.
// Windows ships these strings in the web catalogue.
function localizedMessage(message: string) {
  const [key, name, detail] = message.split('|', 3)
  if (key === 'source.decode' && name && detail) return t(key, name, detail)
  if (key === 'source.tooLarge' && name) return t(key, name)
  switch (message) {
    case 'sequence.large':
    case 'sequence.changed':
    case 'sequence.unavailable':
    case 'update.invalidManifest':
    case 'update.invalidSignature':
    case 'update.invalidArchive':
    case 'update.restartBusy':
      return t(message)
    default:
      return message
  }
}
export function fail(e: Error & { code?: string; details?: StudioPhrase[] }) {
  // The selected preview and its companion tile share one studio.error.
  if (e.code === 'preview_reported') return
  ui({
    error: e.code === 'update.installFailed' ? t(e.code, e.message)
      : localizedMessage(Array.isArray(e.details) ? studioText(e.details) : e.message),
  })
}
let layout: Partial<WorkspaceLayout> = {},
  layoutTimer = 0
/** The panes come back the way they were left. */
export function rememberLayout(values: Partial<WorkspaceLayout>) {
  layout = { ...layout, ...values }
  clearTimeout(layoutTimer)
  layoutTimer = window.setTimeout(() => {
    const { sidebar, inspector, state } = get()
    void command({
      type: 'preferences',
      values: { layout: { ...defaultLayout, ...state.preferences.layout, sidebar, inspector, ...layout } },
    })
    layout = {}
  }, 400)
}
export const defaultLayout: WorkspaceLayout = {
  sidebar: true, inspector: true, sidebarWidth: 204, contactWidth: 280, inspectorWidth: 344, thumbnail: 110,
}
let timer = 0
export function notice(toast: string, toastAction?: NoticeAction) {
  clearTimeout(timer)
  ui({ toast, toastAction, toastCount: get().toastCount + 1 })
  // A button waits in the preview until it can be seen and reached.
  if (!toastAction) timer = window.setTimeout(() => ui({ toast: undefined }), 3200)
}
// Inputs and draft requests share an ordered transport. A slider must not
// wait for a React commit and the next coalesced state before drawing.
let draft: (() => void) | undefined
export function subscribeDraft(draw: () => void) {
  draft = draw
  return () => {
    if (draft === draw) draft = undefined
  }
}

// Coalesce pointer updates from the same gesture. Flush before a discrete
// command so a rapid release followed by Undo or navigation cannot reorder edits.
let queued: Extract<StudioCommand, { type: 'adjust' }> | undefined
let animation = 0
function flush() {
  if (!queued) return
  const params = queued
  queued = undefined
  cancelAnimationFrame(animation)
  void client.invoke('studio.command', params).catch(fail)
}
function sendDiscrete(params: StudioCommand) {
  flush()
  return client.invoke('studio.command', params)
}
export function command(params: StudioCommand) {
  if ((params.type === 'adjust' || params.type === 'speedEdit' || params.type === 'heal' || params.type === 'cropDrag') && params.group && get().state.enabledCommands) {
    const result = client.invoke('studio.command', params).catch(fail)
    // Moving the crop leaves the picture under it as it is.
    if (params.type !== 'cropDrag' || params.grip === 'straighten') draft?.()
    return result
  }
  if (params.type === 'adjust' && params.group) {
    if (queued && queued.group !== params.group) flush()
    if (!queued) animation = requestAnimationFrame(flush)
    queued = params
    return Promise.resolve()
  }
  return sendDiscrete(params).catch(fail)
}

/** A command can be acknowledged before the next Studio snapshot. Balance
 * the accepted press once, even when key-up came before either message. */
export function pressLightboxCompare(viewID: string) {
  const toggle = { type: 'lightbox', action: 'compare', id: viewID } as const
  const accepted = sendDiscrete(toggle).then(() => true, (error) => {
    fail(error)
    return false
  })
  return async () => {
    if (await accepted && get().state.lightbox?.viewID === viewID) await command(toggle)
  }
}
export function sheet(sheet?: Sheet) {
  if (get().sheet === 'export' && !sheet) void command({ type: 'cancelExport' })
  ui({ sheet })
}
export function studioPrompt(...args: Parameters<typeof confirmAction>) {
  if (get().state.enabledCommands) args[1]('')
  else confirmAction(...args)
}
export function confirmAction(
  title: string,
  accept: (text: string) => void,
  message?: string,
  name?: string,
) {
  ui({ prompt: { title, accept, message, name } })
}
/** Opens the inspector for a tool, unless only the photo is wanted. */
export const opened = () => (get().photoOnly ? {} : { inspector: true })
export function tool(mode: SpatialEditingMode, tab?: Tab) {
  const active = get().tool === mode ? 'none' : mode
  const id = get().state.selectedAssetID
  // Studio remembers the crop as it is now, for Escape.
  if (active === 'crop' && id) void command({ type: 'crop', id, action: 'open' })
  ui({
    tool: active,
    compare: false,
    ...(tab && active !== 'none' ? { tab, ...opened() } : {}),
  })
}
type Adjustments = FilmAsset['adjustments']
// Values sent for the focused photo that no state has shown yet.
let sentFor: string | undefined
const sent = new Map<keyof Adjustments, { value: unknown; settled?: boolean }>()
export function adjust(values: Partial<Adjustments>, group?: string) {
  const id = get().state.selectedAssetID
  if (!id) return
  if (sentFor !== id) sent.clear()
  sentFor = id
  const entries = (Object.keys(values) as (keyof Adjustments)[]).map((key) => {
    const entry: { value: unknown; settled?: boolean } = { value: values[key] }
    sent.set(key, entry)
    return entry
  })
  void command({
    type: 'adjust',
    id,
    values,
    clear: (Object.keys(values) as (keyof typeof values)[]).filter((key) => values[key] === undefined),
    group,
  }).then(() => entries.forEach((entry) => (entry.settled = true)))
}

/** Changes one part of a structure. Two quick edits of different parts must
 *  not undo each other, so this builds on what was sent, not on what is shown. */
export function revise<K extends keyof Adjustments>(
  key: K,
  change: (value: Adjustments[K]) => Adjustments[K],
  group?: string,
) {
  const s = get(),
    entry = sentFor === s.state.selectedAssetID ? sent.get(key) : undefined
  const value = entry ? (entry.value as Adjustments[K]) : current(s)?.adjustments[key]
  adjust({ [key]: change(value as Adjustments[K]) }, group)
}

const textSizes = { standard: 1, large: 1.15, larger: 1.3 }
/** The setting, or the text size of Windows where that is larger. Beyond the
 * largest setting the panels could not show their labels any more. */
export const textScale = (s: UI) =>
  Math.min(textSizes.larger, Math.max(textSizes[s.state.preferences.textSize ?? 'standard'], s.systemText ?? 1))
