import { useSyncExternalStore } from 'react'
import type {
  StudioState,
  StudioCommand,
  SpatialEditingMode,
  UUID,
  FilmRoll,
  FilmAsset,
} from './bridge/generated/studio'
import type { Client } from './bridge/client'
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
  toast?: string
  error?: string
  prompt?: { title: string; message?: string; name?: string; accept: (text: string) => void }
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
export function receive(state: StudioState) {
  const prev = get()
  const patch: Partial<UI> = { state }
  if (prev.state.rolls !== state.rolls) {
    patch.assets = new Map()
    patch.rollFor = new Map()
    for (const roll of state.rolls)
      for (const asset of roll.assets) {
        patch.assets.set(asset.id, asset)
        patch.rollFor.set(asset.id, roll)
      }
  }
  if (prev.state.selectedAssetID !== state.selectedAssetID)
    Object.assign(patch, { compare: false, tool: 'none', overlay: false, mask: undefined, spot: undefined })
  if (state.protection === 'damaged' && prev.state.protection !== 'damaged') patch.sheet = 'recover'
  ui(patch)
}
export let client: Client
export function connect(c: Client) {
  client = c
  c.on('studio.state', receive)
  c.on('studio.progress', (batch) => receive({ ...get().state, batch }))
  c.on('studio.notice', (e) => notice(e.message))
}
export function fail(e: Error) {
  ui({ error: e.message })
}
let timer = 0
export function notice(toast: string) {
  ui({ toast })
  clearTimeout(timer)
  timer = window.setTimeout(() => ui({ toast: undefined }), 3200)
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
  if (params.type === 'adjust' && params.group) {
    if (queued && queued.group !== params.group) flush()
    if (!queued) animation = requestAnimationFrame(flush)
    queued = params
    return Promise.resolve()
  }
  flush()
  return client.invoke('studio.command', params).catch(fail)
}
export function sheet(sheet?: Sheet) {
  ui({ sheet })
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
  ui({ tool: active, compare: false, ...(tab && active !== 'none' ? { tab, inspector: true } : {}) })
}
export function adjust(values: Partial<FilmAsset['adjustments']>, group?: string) {
  const id = get().state.selectedAssetID
  if (id)
    void command({
      type: 'adjust',
      id,
      values,
      clear: (Object.keys(values) as (keyof typeof values)[]).filter((key) => values[key] === undefined),
      group,
    })
}
