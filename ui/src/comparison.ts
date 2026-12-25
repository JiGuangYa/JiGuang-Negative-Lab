import { get, ui, command, current, type UI } from './store'
import { presetText, t } from './i18n'
import type { FilmAsset, FilmRoll } from './bridge/generated/studio'

// The view state of a comparison. What a reference looks like is decided by
// the shared store; this only names it in the pixel requests.
export type Layout = 'flip' | 'wipe' | 'sideBySide'
export interface Comparison {
  layout: Layout
  reference: string
  linked: boolean
  swapped: boolean
}
const parts = (reference: string) => {
  const [kind, id = ''] = reference.split(':')
  return { kind, id }
}
/** Tools and the frame guides suspend a comparison; it returns afterwards. */
export const comparing = (s: UI) =>
  !!s.comparison && s.tool === 'none' && !s.overlay && !!current(s) && s.state.selectedSection !== 'trash' &&
  !s.state.missingOriginals.includes(s.state.selectedAssetID!)

/** The selected photo and its virtual copies. */
export function versions(a: FilmAsset, roll?: FilmRoll): FilmAsset[] {
  if (!roll?.assets.some((x) => x.copyOf)) return [a]
  return roll.assets
    .filter((x) => !x.trashedAt && (x.copyOf ?? x.id) === (a.copyOf ?? a.id))
    .sort((x, y) => (x.copyIndex ?? 0) - (y.copyIndex ?? 0))
}
export const versionTitle = (a: FilmAsset) => (a.copyIndex ? t('version.copy', a.copyIndex) : t('version.master'))
export function photos(s: UI): FilmAsset[] {
  const id = s.state.selectedAssetID!,
    ids = s.state.filteredAssets,
    index = ids.indexOf(id)
  const pinned = s.comparison && parts(s.comparison.reference)
  const list = [
    ...s.state.selectedAssetIDs,
    ...versions(current(s)!, s.rollFor.get(id)).map((a) => a.id),
    ...(index < 0 ? [] : [ids[index + 1], ids[index - 1]]),
    ...(pinned?.kind === 'photo' ? [pinned.id] : []),
  ]
  return [...new Set(list)]
    .filter((key) => key && key !== id && !s.state.missingOriginals.includes(key))
    .flatMap((key) => s.assets.get(key) ?? [])
    .filter((a) => !a.trashedAt)
}
/** The stored reference if it still exists for the selected photo. */
export function reference(s: UI): string {
  const stored = s.comparison?.reference ?? 'original',
    { kind, id } = parts(stored)
  if (kind === 'snapshot') return current(s)?.snapshots?.some((x) => x.id === id) ? stored : 'original'
  if (kind === 'preset') return s.state.developmentPresets.some((p) => p.id === id) ? stored : 'original'
  if (kind !== 'photo') return 'original'
  const list = photos(s)
  return id !== s.state.selectedAssetID && list.some((a) => a.id === id) ? stored
    : list[0] ? 'photo:' + list[0].id : 'original'
}
/** A wipe only makes sense for pictures of the same frame. */
export function overlays(s: UI, token = reference(s)) {
  const { kind, id } = parts(token)
  if (kind !== 'photo') return true
  const a = current(s),
    b = s.assets.get(id)
  return a?.url === b?.url && JSON.stringify(a?.sourceCrop) === JSON.stringify(b?.sourceCrop)
}
export const layout = (s: UI): Layout =>
  s.comparison!.layout === 'wipe' && !overlays(s) ? 'sideBySide' : s.comparison!.layout
/** Before and after read left to right; a second photo sits on the right. */
export const referenceFirst = (s: UI) => reference(s).startsWith('photo:') === s.comparison!.swapped
export function title(s: UI, token: string) {
  const { kind, id } = parts(token)
  if (kind === 'snapshot') return current(s)?.snapshots?.find((x) => x.id === id)?.name ?? ''
  if (kind === 'preset') {
    const preset = s.state.developmentPresets.find((p) => p.id === id)
    return preset ? presetText(preset) : ''
  }
  return kind === 'photo' ? (s.assets.get(id)?.filename ?? '') : t('compare.original')
}
export function compare(next: Layout, token?: string) {
  const s = get(),
    old = s.comparison,
    pair = photos(s)[0]
  // Two different photos have nothing to wipe between, so asking for a wipe
  // goes back to before and after.
  const kept = old && (next !== 'wipe' || overlays(s, old.reference)) ? old.reference : undefined
  const target = token ?? kept ?? (next === 'sideBySide' && !old && pair ? 'photo:' + pair.id : 'original')
  ui({
    compare: false,
    tool: 'none',
    overlay: false,
    comparison: {
      layout: next === 'wipe' && !overlays(s, target) ? 'sideBySide' : next,
      reference: target,
      linked: old?.linked ?? true,
      swapped: false,
    },
  })
}
export function toggle(next: Layout) {
  const s = get()
  if (comparing(s) && layout(s) === next) ui({ comparison: undefined })
  else compare(next)
}
/** Edit the other photo; both pictures stay where they are. */
export function activate() {
  const s = get(),
    { kind, id } = parts(reference(s))
  if (kind !== 'photo' || !s.state.filteredAssets.includes(id)) return
  ui({ comparison: { ...s.comparison!, reference: 'photo:' + s.state.selectedAssetID, swapped: !s.comparison!.swapped } })
  void command({ type: 'select', id })
}
/** Everything that can change the pixels of the reference. */
export function inputs(s: UI) {
  const token = reference(s),
    { kind, id } = parts(token),
    a = current(s)!,
    d = a.adjustments,
    flat = s.rollFor.get(a.id)?.flatFieldProfile
  if (kind === 'photo') return JSON.stringify([token, s.state.renderRevisions[id]])
  return JSON.stringify([
    token,
    a.id,
    a.isConverted,
    a.isSlide,
    a.filmAnalysis,
    [d.rotationQuarterTurns, d.isHorizontallyFlipped, d.straightenDegrees, d.keystoneVertical, d.keystoneHorizontal],
    [d.crop, d.healSpots, d.preserveSprockets],
    flat?.isEnabled && flat.renderRevision,
    kind === 'snapshot' && a.snapshots?.find((x) => x.id === id),
    kind === 'preset' && [
      s.state.developmentPresets.find((p) => p.id === id)?.updatedAt,
      d.neutralWhiteBalance, d.localAdjustments, d.skinProtection, d.negativeConversionMethod, d.densityCalibration,
    ],
  ])
}
