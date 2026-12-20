import { useSyncExternalStore } from 'react'
import type {
  StudioState,
  StateDelta,
  StudioCommand,
  SpatialEditingMode as StudioMode,
  UUID,
  FilmRoll,
  FilmAsset,
} from './bridge/generated/studio'
import { applyDelta } from './bridge/delta'
import type { Client } from './bridge/client'
import { studioText, t } from './i18n'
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
  | 'help'
  | 'export'
  | 'queue'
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
  tool: SpatialEditingMode
  sheet?: Sheet
  sidebar: boolean
  inspector: boolean
  compare: boolean
  overlay: boolean
  zoomRequest?: { type: 'actual' | 'toggle' | 'fit' }
  imports?: number
  pendingCrop?: FilmAsset['adjustments']['crop']
  toast?: string
  error?: string
  prompt?: {
    title: string
    confirmLabel?: string
    cancelLabel?: string
    message?: string
    name?: string
    cancel?: () => void
    accept: (text: string) => void
  }
  brush: number
  sensitivity: number
  mode: 'heal' | 'clone'
  mask?: UUID
  spot?: UUID
  exportIDs?: UUID[]
}
const store = createStore<UI>({
  state: {} as StudioState,
  assets: new Map(),
  rollFor: new Map(),
  tab: 'develop',
  tool: 'none',
  sidebar: true,
  inspector: true,
  compare: false,
  overlay: false,
  brush: 0.012,
  sensitivity: 0.5,
  mode: 'heal',
})
export const { use: useUI, set: ui, get } = store
export const current = (s: UI) => s.assets.get(s.state.selectedAssetID ?? '')
export const currentRoll = (s: UI) => s.rollFor.get(s.state.selectedAssetID ?? '')
function reuseInputs(old: FilmAsset | undefined, asset: FilmAsset) {
  if (old && JSON.stringify(asset.adjustments) === JSON.stringify(old.adjustments))
    asset.adjustments = old.adjustments
  if (old && JSON.stringify(asset.filmAnalysis) === JSON.stringify(old.filmAnalysis))
    asset.filmAnalysis = old.filmAnalysis
}

export function receive(state: StudioState, delta?: StateDelta) {
  const prev = get()
  if (state.revision <= prev.state.revision && state !== prev.state) return
  const patch: Partial<UI> = { state }
  if (state.updateFailure) state.updateFailure = localizedMessage(state.updateFailure)
  for (const job of state.exportJobs) {
    if (job.failureMessage) job.failureMessage = localizedMessage(job.failureMessage)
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
  if (state.enabledCommands && prev.state.rolls) {
    if (
      state.stripReady &&
      state.stripRevision !== prev.state.stripRevision &&
      state.stripReady === state.selectedAssetID
    )
      patch.sheet = 'split'
  }
  if (prev.state.rolls !== state.rolls) {
    patch.assets = new Map()
    patch.rollFor = new Map()
    for (const roll of state.rolls)
      for (const asset of roll.assets) {
        patch.assets.set(asset.id, asset)
        patch.rollFor.set(asset.id, roll)
      }
  }
  if (prev.pendingCrop) {
    const selected = (patch.assets ?? prev.assets).get(state.selectedAssetID ?? '')
    const crop = selected?.adjustments.crop
    if (
      prev.state.selectedAssetID !== state.selectedAssetID ||
      prev.tool !== 'crop' ||
      (crop?.aspect === prev.pendingCrop.aspect && crop.orientation === prev.pendingCrop.orientation)
    ) patch.pendingCrop = undefined
  }
  if (prev.state.selectedAssetID !== state.selectedAssetID)
    Object.assign(patch, {
      compare: false,
      tool: 'none',
      overlay: false,
      mask: undefined,
      spot: undefined,
    })
  if (state.protection === 'damaged' && prev.state.protection !== 'damaged') patch.sheet = 'recover'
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
  c.on('studio.error', (e) => fail(new Error(e.message)))
  c.on('studio.prompt', (p) => {
    const respond = (text?: string) => void c.invoke('studio.respond', { id: p.id, text }).catch(fail)
    ui({
      prompt: {
        title: studioText(p.title),
        message: studioText(p.message),
        confirmLabel: studioText(p.accept),
        cancelLabel: studioText(p.cancel),
        // Names in rename prompts belong to the user, even when they
        // match a built-in name or a generated suggestion.
        name: p.initialText && ['studio.savePreset', 'studio.saveTemplate'].some(id => studioText(p.title) === t(id))
          ? studioText(p.initialText)
          : p.initialText,
        accept: respond,
        cancel: () => respond(),
      },
    })
  })
  c.on('studio.notice', (e) => notice(studioText(e.message)))
}
// Foundation returns the key when the host has no localized app bundle.
// Windows ships these strings in the web catalogue.
function localizedMessage(message: string) {
  const [key, name, detail] = message.split('|', 3)
  if (key === 'source.decode' && name && detail) return t(key, name, detail)
  if (key === 'source.tooLarge' && name) return t(key, name)
  switch (message) {
    case 'update.invalidManifest':
    case 'update.invalidSignature':
    case 'update.invalidArchive':
    case 'update.restartBusy':
      return t(message)
    default:
      return studioText(message)
  }
}
export function fail(e: Error & { code?: string }) {
  // The selected preview and its companion tile share one studio.error.
  if (e.code === 'preview_reported') return
  ui({
    pendingCrop: undefined,
    error: e.code === 'update.installFailed' ? t(e.code, e.message) : localizedMessage(e.message),
  })
}
let timer = 0
export function notice(toast: string) {
  ui({ toast })
  clearTimeout(timer)
  timer = window.setTimeout(() => ui({ toast: undefined }), 3200)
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
export function command(params: StudioCommand) {
  if ((params.type === 'adjust' || params.type === 'heal') && params.group && get().state.enabledCommands) {
    const result = client.invoke('studio.command', params).catch(fail)
    draft?.()
    return result
  }
  if (params.type === 'adjust' && params.group) {
    if (queued && queued.group !== params.group) flush()
    if (!queued) animation = requestAnimationFrame(flush)
    queued = params
    return Promise.resolve()
  }
  flush()
  // Studio can expand a folder and sends no per-file progress. Keep the
  // indicator indeterminate, including when two drops overlap.
  if (params.type === 'import') {
    ui({ imports: (get().imports ?? 0) + 1 })
    return client.invoke('studio.command', params).catch(fail).finally(() => {
      ui({ imports: (get().imports ?? 1) - 1 })
    })
  }
  return client.invoke('studio.command', params).catch(fail)
}
export function sheet(sheet?: Sheet) {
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
export function tool(mode: SpatialEditingMode, tab?: Tab) {
  const active = get().tool === mode ? 'none' : mode
  ui({
    tool: active,
    compare: false,
    ...(tab && active !== 'none' ? { tab, inspector: true } : {}),
  })
}
export function adjust(values: Partial<FilmAsset['adjustments']>, group?: string) {
  const id = get().state.selectedAssetID
  // WebView can deliver the first handle drag before the coalesced
  // snapshot of a ratio change. Keep that drag on the chosen ratio.
  if (id && 'crop' in values && !group) ui({ pendingCrop: values.crop })
  if (id)
    void command({
      type: 'adjust',
      id,
      values,
      clear: (Object.keys(values) as (keyof typeof values)[]).filter((key) => values[key] === undefined),
      group,
    })
}
